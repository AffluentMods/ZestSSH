// Remote screens: the picture drawn as one texture the engine keeps and updates in place, where
// this device's engine takes one (Windows and Linux since 4.3; Android, iOS and macOS since 5.0).
//
// The picture was an image per changed tile per frame: a texture made on the GPU, drawn, and
// thrown away a frame or two later, and every tile kept drawn again each paint. A screen that
// changes fast made hundreds a second; a graphics driver that fell over under that took the app
// with it (NVIDIA's, soaked against QEMU's VNC server, with Impeller and with Skia), and a phone
// spent its frames uploading them (test/native/screen_frame_cost_test.dart measures both ways).
// Here each frame's tiles are copied into a picture the Rust library keeps whole
// (ScreenTexturePixels), and only what changed is copied again into what the engine draws:
//
//  * Windows and Linux: a pixel buffer texture the engine copies from the library on its raster
//    thread once told a frame is ready (windows/runner/screen_texture.cpp,
//    linux/runner/screen_texture.cc).
//  * Android: a SurfaceProducer's Surface the library posts to from a thread of its own
//    (android/.../screens/ScreenTextureChannel.kt, rust/src/screen/texture_android.rs); the
//    engine draws the buffer posted where it is.
//  * iOS and macOS: pixel buffers the runner keeps, which the library writes on the engine's
//    raster thread, BGRA (ios/Runner and macos/Runner ScreenTextureChannel.swift).
//
// Telling the engine a frame is ready makes a pixel buffer texture (Windows, Linux) copy the whole
// picture to the graphics card on its next frame, however little changed (Windows' engine uploads
// it with glTexImage2D: external_texture_pixelbuffer.cc). So the engine is told at most once a
// frame of its own, and only when something new went into the picture since it was last told:
// what is put meanwhile is told once, on the next frame; a screen that stands still tells nothing.
//
// Which one is [ScreenTextureKind.of], the one place the platform decides it. Where the runner
// has no such channel (an older one, a test), or the texture could not be made, there is none,
// and the picture is the tiles' images as before.
//
// A texture that was made can still show nothing: a surface that takes no buffers of the
// picture's size, a runner that can make no buffer for it, a picture wider than a texture of
// the device may be. The library counts what really went into what the engine draws
// (ScreenTexturePixels.shown) and says while something is owed (waiting). A texture that is
// owed its picture and gets none for a couple of seconds, or whose size was refused a few
// times, says so once ([ScreenTextureTarget.onFailed]); its view then draws the tiles' images
// for the rest of its life, and no other texture is asked for until the app starts again. An
// Android surface made again while the app was away that the library did not take is said by
// the runner ("attachFailed"), and counts as a refused size: the size is told again, which hands
// the surface over again, and a few refusals give the texture up. The device's own switch for
// all of it is Settings, Remote screens ([EngineScreenTexture.userOff]).
import 'dart:async';
import 'dart:ffi';

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:zest_native/screen.dart';
import 'package:zestssh/utils/logger.dart';

/// Where a screen's picture goes when the engine draws it as one texture.
abstract interface class ScreenTextureTarget {
  /// The engine's number for it (a `Texture` widget's).
  int get textureId;

  /// The frame's tiles, into the picture (a frame of another size makes it that size first).
  void put(ScreenFrame frame);

  /// No picture until the next frame.
  void clear();

  /// Tells the engine a frame is ready to draw: at most once a frame of the engine's, and only
  /// where something new was put since (what comes meanwhile is told on the next frame).
  void frameReady();

  /// What to do when the texture shows nothing of the picture it is given, with why in a few
  /// words: its view lets it go and draws the tiles' images. Called once at most, and never
  /// from inside [put] or [frameReady].
  set onFailed(void Function(String reason)? then);

  /// Lets it go. Twice is once.
  void dispose();
}

/// Opens a texture for a screen view: null at once where there is none to have (it is then
/// never asked again for that view), or a future of one, null where it could not be made.
typedef ScreenTextureOpener = Future<ScreenTextureTarget?>? Function();

/// How this device's engine takes a screen's picture as one texture.
enum ScreenTextureKind {
  /// A pixel buffer texture the engine copies from the library on its raster thread, told by
  /// the registrar's function (Windows, Linux).
  pixelBuffer,

  /// A Surface the library posts to; the engine is told by the surface (Android).
  surface,

  /// Pixel buffers the runner keeps and the library writes on the raster thread, told by the
  /// runner's function (iOS, macOS).
  writtenBuffers;

  /// The kind [platform]'s engine takes, or null where it takes none.
  static ScreenTextureKind? of(TargetPlatform platform) => switch (platform) {
        TargetPlatform.windows || TargetPlatform.linux => pixelBuffer,
        TargetPlatform.android => surface,
        TargetPlatform.iOS || TargetPlatform.macOS => writtenBuffers,
        TargetPlatform.fuchsia => null,
      };
}

typedef _MarkC = Bool Function(Pointer<Void> registrar, Int64 texture);
typedef _Mark = bool Function(Pointer<Void> registrar, int texture);

/// An engine's texture over the Rust library's picture, registered by the app's runner on the
/// channel `zestssh/screen_texture` ([ScreenTextureKind] says how).
class EngineScreenTexture implements ScreenTextureTarget {
  EngineScreenTexture._(this._pixels, this.textureId, this.kind, this._registrar, this._mark);

  static const _channel = MethodChannel('zestssh/screen_texture');

  /// Set once an engine had no such channel (an older runner): not asked again.
  static bool _unavailable = false;

  /// Set once a texture of this run of the app showed nothing of a picture the device should
  /// have drawn: none is asked for again until the app starts again (a view would wait on a
  /// black picture each time before its tiles' images came).
  static bool _failedHere = false;

  /// The device's own choice (Settings, Remote screens, "Draw remote screens with the graphics
  /// card" turned off): no texture is asked for, every screen is the tiles' images.
  static bool userOff = false;

  /// Whether a texture of this run showed nothing and none is asked for any more.
  static bool get givenUp => _failedHere;

  /// Forgets what this run learned of the runner (no channel, a texture that showed nothing).
  @visibleForTesting
  static void debugForget() {
    _unavailable = false;
    _failedHere = false;
  }

  /// The surfaces (Android) open now, by the engine's number, for what the runner says of them
  /// ([_fromRunner]).
  static final _surfaces = <int, EngineScreenTexture>{};

  /// Notes [texture] as one the runner may say a word of, and listens to the runner.
  static void _noteSurface(EngineScreenTexture texture) {
    _surfaces[texture.textureId] = texture;
    _channel.setMethodCallHandler(_fromRunner);
  }

  /// What the runner says on the channel: "attachFailed" {texture}, a surface it made again (the
  /// app back from the background) that the library did not take, so nothing reaches the screen.
  static Future<Object?> _fromRunner(MethodCall call) async {
    if (call.method != 'attachFailed') throw MissingPluginException('${call.method} is not known here');
    final texture = (call.arguments as Map?)?['texture'];
    if (texture is int) _surfaces[texture]?._surfaceRefused();
    return null;
  }

  /// The longest side of a picture drawn as one texture. A graphics chip takes no texture
  /// longer than its own limit and says nothing when given one, so the limit here is one that
  /// every chip the platform runs on takes: 16,384 on computers and on iOS (Direct3D 11's,
  /// Metal's and a desktop OpenGL's), 4,096 on Android, the least a phone's chip may have. A
  /// longer picture is the tiles' images, which have no such limit.
  static int longestSide(ScreenTextureKind kind) => switch (kind) {
        ScreenTextureKind.surface => 4096,
        ScreenTextureKind.pixelBuffer || ScreenTextureKind.writtenBuffers => 16384,
      };

  /// The most pixels the library keeps as one picture (rust/src/screen/texture.rs MAX_PIXELS).
  static const _mostPixels = 1 << 26;

  /// How often a texture with a frame out is looked at, and how many looks in a row may find
  /// its picture owed and none shown before it is given up (two seconds).
  @visibleForTesting
  static const lookEvery = Duration(milliseconds: 500);
  static const _looksOwed = 4;

  /// How often a surface's size is told before it is given up, and how long after a refusal.
  static const _sizeTries = 3;
  static const _sizeAgainAfter = Duration(milliseconds: 300);

  /// No texture is asked for (the tiles' images): every test under test/ has it on
  /// (test/flutter_test_config.dart), and a test of the texture turns it off.
  @visibleForTesting
  static bool debugOff = false;

  /// [ScreenTextureOpener] of the app: the runner's texture where this platform's engine takes
  /// one ([ScreenTextureKind.of]), none elsewhere.
  static Future<ScreenTextureTarget?>? open() {
    final kind = kIsWeb ? null : ScreenTextureKind.of(defaultTargetPlatform);
    if (kind == null || _unavailable || _failedHere || userOff || debugOff) return null;
    return _open(kind);
  }

  /// A texture over a picture of the library's with the runner played by a test: [mark] is what
  /// tells the engine a frame is ready (null for a surface, which is posted to).
  @visibleForTesting
  static EngineScreenTexture? debugOver(ScreenTextureKind kind, {required int textureId, bool Function()? mark}) {
    final pixels = ScreenTexturePixels.open();
    if (pixels == null) return null;
    final texture =
        EngineScreenTexture._(pixels, textureId, kind, nullptr, mark == null ? null : (registrar, texture) => mark());
    if (kind == ScreenTextureKind.surface) _noteSurface(texture);
    return texture;
  }

  /// The library's number for the picture behind this texture (what the runner was given).
  @visibleForTesting
  int get debugPicture => _pixels.id;

  static Future<ScreenTextureTarget?> _open(ScreenTextureKind kind) async {
    final pixels = ScreenTexturePixels.open();
    if (pixels == null) return null;
    try {
      final answer = await _channel.invokeMapMethod<String, Object?>('register', {
        'data': pixels.id,
        ...switch (kind) {
          ScreenTextureKind.pixelBuffer => {'callback': ScreenTexturePixels.pixelBufferCallback},
          ScreenTextureKind.surface => const <String, Object?>{},
          ScreenTextureKind.writtenBuffers => {
              'size': ScreenTexturePixels.sizeCallback,
              'write': ScreenTexturePixels.writeCallback,
            },
        },
      });
      final texture = answer?['texture'];
      if (texture is! int) {
        pixels.dispose();
        return null;
      }
      if (kind == ScreenTextureKind.surface) {
        // The library posts and the surface tells the engine: nothing to call per frame.
        if (answer?['posts'] != true) {
          pixels.dispose();
          unawaited(_unregister(texture));
          return null;
        }
        final surface = EngineScreenTexture._(pixels, texture, kind, nullptr, null);
        _noteSurface(surface);
        return surface;
      }
      final registrar = answer?['registrar'];
      final mark = answer?['mark'];
      if (registrar is! int || mark is! int || registrar == 0 || mark == 0) {
        pixels.dispose();
        unawaited(_unregister(texture));
        return null;
      }
      return EngineScreenTexture._(
        pixels,
        texture,
        kind,
        Pointer<Void>.fromAddress(registrar),
        // Not a leaf call: the function is the runner's, which may take a lock of its own.
        Pointer<NativeFunction<_MarkC>>.fromAddress(mark).asFunction<_Mark>(),
      );
    } on MissingPluginException {
      _unavailable = true;
      pixels.dispose();
      return null;
    } catch (_) {
      pixels.dispose();
      return null;
    }
  }

  static Future<void> _unregister(int texture) =>
      _channel.invokeMethod<void>('unregister', {'texture': texture}).catchError((Object _) {});

  final ScreenTexturePixels _pixels;
  final Pointer<Void> _registrar;
  final _Mark? _mark;
  bool _disposed = false;

  /// The size the runner last took (a surface's: Android sizes its buffers by it), the size the
  /// picture has now, whether the runner is being told, and how often in a row it refused.
  int _toldWidth = 0;
  int _toldHeight = 0;
  int _width = 0;
  int _height = 0;
  bool _telling = false;
  int _sizeRefused = 0;
  Timer? _sizeAgain;

  /// The runner's surface was refused while a size was being told: told again once that ends.
  bool _tellAgain = false;

  // What is looked at while a frame is out: the count of what the engine really got at the last
  // look, the looks in a row that found the picture owed and nothing new shown, and whether
  // the engine refused to be told of the last frame.
  Timer? _looking;
  int _shownSeen = 0;
  int _owedLooks = 0;
  bool _markRefused = false;

  // Telling the engine (pixel buffers, written buffers): whether something new went into the
  // picture since it was last told, and the frame callback that lets it be told again (set from
  // a mark until the engine's next frame begins).
  bool _fresh = false;
  int? _nextMark;

  // Why it was given up (null: it was not), and who is told.
  String? _failure;
  void Function(String reason)? _onFailed;

  @override
  set onFailed(void Function(String reason)? then) => _onFailed = then;

  /// Why this texture was given up, or null.
  String? get failure => _failure;

  /// How the engine takes it.
  final ScreenTextureKind kind;

  @override
  final int textureId;

  @override
  void put(ScreenFrame frame) {
    if (_disposed || _failure != null) return;
    final longest = longestSide(kind);
    if (frame.width > longest || frame.height > longest || frame.width * frame.height > _mostPixels) {
      // Never given to the engine: its texture would be black with no word of why.
      _fail('the picture is ${frame.width} by ${frame.height}, more than a texture of this device may be ($longest a side)',
          ofThePicture: true);
      return;
    }
    if (!_pixels.put(frame)) {
      // A tile the library did not take (its texture is gone, or the frame is no picture).
      _fail('the picture was not taken (${frame.width} by ${frame.height})');
      return;
    }
    _width = frame.width;
    _height = frame.height;
    if (frame.tiles.isNotEmpty) _fresh = true;
    // The surface's buffers are made this size; until then the library posts at the picture's
    // own size to the surface it has.
    if (kind == ScreenTextureKind.surface) _tellSize();
  }

  /// Tells the runner the picture's size where it has not taken it yet: one call at a time,
  /// again after a refusal, and given up after a few.
  void _tellSize() {
    if (_disposed || _failure != null || _telling || (_width == _toldWidth && _height == _toldHeight)) return;
    _sizeAgain?.cancel();
    _sizeAgain = null;
    _telling = true;
    final (width, height) = (_width, _height);
    unawaited(_channel
        .invokeMethod<Object?>('size', {'texture': textureId, 'width': width, 'height': height})
        // A runner that says nothing took it; false is no surface of that size.
        .then((answer) => answer != false, onError: (Object _) => false)
        .then((taken) {
      _telling = false;
      if (_disposed || _failure != null) return;
      if (taken && _tellAgain) {
        // Its surface was refused meanwhile: what was taken is told again.
        _tellAgain = false;
        _tellSize();
      } else if (taken) {
        _toldWidth = width;
        _toldHeight = height;
        _sizeRefused = 0;
        // Another size came meanwhile.
        _tellSize();
      } else if (++_sizeRefused >= _sizeTries) {
        _fail('no surface of $width by $height could be made');
      } else {
        // Not with the next frame only: a screen that stands still sends none.
        _sizeAgain = Timer(_sizeAgainAfter, _tellSize);
      }
    }));
  }

  /// The runner made its surface again (the app back from the background) and the library did
  /// not take it: the picture reaches nothing, and the library is waiting for no post, so the
  /// looks after a frame would see nothing owed. Counted as a refused size: the size is told
  /// again, which hands the surface over again, and after a few refusals the texture is given up
  /// and its view draws the tiles' images.
  void _surfaceRefused() {
    if (_disposed || _failure != null) return;
    _toldWidth = 0;
    _toldHeight = 0;
    if (++_sizeRefused >= _sizeTries) {
      _fail('the surface made again could not be attached');
    } else if (_telling) {
      _tellAgain = true;
    } else {
      _tellSize();
    }
  }

  @override
  void clear() => _pixels.clear();

  @override
  void frameReady() {
    if (_disposed || _failure != null) return;
    if (kind == ScreenTextureKind.surface) {
      // The library's poster takes what changed since its last post, one post at a time.
      _pixels.post();
      _looking ??= Timer.periodic(lookEvery, (_) => _look());
      return;
    }
    _markIfDue();
  }

  /// Tells the engine a frame is ready where something new was put since it was last told and it
  /// was not told yet in this frame of its own; else what is new waits for the next frame.
  void _markIfDue() {
    if (_disposed || _failure != null || !_fresh || _nextMark != null) return;
    _fresh = false;
    _markRefused = !(_mark?.call(_registrar, textureId) ?? false);
    _looking ??= Timer.periodic(lookEvery, (_) => _look());
    _nextMark = SchedulerBinding.instance.scheduleFrameCallback((_) {
      _nextMark = null;
      _markIfDue();
    });
  }

  /// Whether the frames given reached what the engine draws. Something owed with nothing new
  /// shown, look after look, is a picture that does not arrive; nothing owed is a texture that
  /// is up to date or that nothing draws (a hidden view), and the looking stops until the next
  /// frame.
  void _look() {
    if (_disposed || _failure != null) return _stopLooking();
    final shown = _pixels.shown;
    final owed = _markRefused || _pixels.waiting;
    if (!owed) {
      _shownSeen = shown;
      _owedLooks = 0;
      return _stopLooking();
    }
    if (shown != _shownSeen) {
      _shownSeen = shown;
      _owedLooks = 0;
      return;
    }
    if (++_owedLooks < _looksOwed) return;
    _fail(_markRefused
        ? 'the engine does not know the texture'
        : (_pixels.fault ?? 'the picture did not reach the texture'));
  }

  void _stopLooking() {
    _looking?.cancel();
    _looking = null;
  }

  /// Gives the texture up: nothing more goes into it, and its view is told, once, on a turn of
  /// its own. [ofThePicture]: this picture cannot be a texture, another may (no other texture
  /// is asked for in this run of the app otherwise).
  void _fail(String reason, {bool ofThePicture = false}) {
    if (_failure != null) return;
    _failure = reason;
    if (!ofThePicture) _failedHere = true;
    AppLogger.warning('screen: drawing fell back to images: $reason');
    _stopLooking();
    _cancelNextMark();
    _sizeAgain?.cancel();
    _sizeAgain = null;
    scheduleMicrotask(() {
      if (!_disposed) _onFailed?.call(reason);
    });
  }

  void _cancelNextMark() {
    final next = _nextMark;
    _nextMark = null;
    if (next != null) SchedulerBinding.instance.cancelFrameCallbackWithId(next);
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    if (identical(_surfaces[textureId], this)) _surfaces.remove(textureId);
    _stopLooking();
    _cancelNextMark();
    _sizeAgain?.cancel();
    _sizeAgain = null;
    // The engine stops drawing it; what it reads meanwhile the library keeps until it is done.
    unawaited(_unregister(textureId));
    _pixels.dispose();
  }
}
