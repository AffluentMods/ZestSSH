// Remote screens (4.3): the picture drawn as one texture the engine keeps and
// updates in place, where this device's engine takes one (Windows, Linux).
//
// The picture was an image per changed tile per frame: a texture made on the
// GPU, drawn, and thrown away a frame or two later. A screen that changes
// fast made hundreds a second, and a graphics driver that fell over under
// that took the app with it (NVIDIA's, soaked against QEMU's VNC server, with
// Impeller and with Skia). Here each frame's tiles are copied into a picture
// the Rust library keeps whole (ScreenTexturePixels), the engine is told a
// frame is ready, and it copies what changed into the one texture it keeps.
//
// Elsewhere (no such engine, a test) there is none, and the picture is the
// tiles' images as before.
import 'dart:async';
import 'dart:ffi';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:zest_native/screen.dart';

/// Where a screen's picture goes when the engine draws it as one texture.
abstract interface class ScreenTextureTarget {
  /// The engine's number for it (a `Texture` widget's).
  int get textureId;

  /// The frame's tiles, into the picture (a frame of another size makes it that size first).
  void put(ScreenFrame frame);

  /// No picture until the next frame.
  void clear();

  /// Tells the engine a frame is ready to draw.
  void frameReady();

  /// Lets it go. Twice is once.
  void dispose();
}

/// Opens a texture for a screen view: null at once where there is none to have (it is then
/// never asked again for that view), or a future of one, null where it could not be made.
typedef ScreenTextureOpener = Future<ScreenTextureTarget?>? Function();

typedef _MarkC = Bool Function(Pointer<Void> registrar, Int64 texture);
typedef _Mark = bool Function(Pointer<Void> registrar, int texture);

/// An engine's pixel buffer texture over the Rust library's picture: the runner registers it
/// (windows/runner/screen_texture.cpp, one channel per engine; linux/runner/screen_texture.cc),
/// with the library's callback (ScreenTexturePixels.pixelBufferCallback, which the Linux runner
/// calls as well).
class EngineScreenTexture implements ScreenTextureTarget {
  EngineScreenTexture._(this._pixels, this.textureId, this._registrar, this._mark);

  static const _channel = MethodChannel('zestssh/screen_texture');

  /// Set once an engine had no such channel (an older runner): not asked again.
  static bool _unavailable = false;

  /// Off in tests that want the tiles' images on a Windows target.
  @visibleForTesting
  static bool debugOff = false;

  /// [ScreenTextureOpener] of the app: one on Windows and Linux, none elsewhere.
  static Future<ScreenTextureTarget?>? open() {
    final here = defaultTargetPlatform == TargetPlatform.windows || defaultTargetPlatform == TargetPlatform.linux;
    if (kIsWeb || !here || _unavailable || debugOff) return null;
    return _open();
  }

  static Future<ScreenTextureTarget?> _open() async {
    final pixels = ScreenTexturePixels.open();
    if (pixels == null) return null;
    try {
      final answer = await _channel.invokeMapMethod<String, Object?>('register', {
        'callback': ScreenTexturePixels.pixelBufferCallback,
        'data': pixels.id,
      });
      final texture = answer?['texture'];
      final registrar = answer?['registrar'];
      final mark = answer?['mark'];
      if (texture is! int || registrar is! int || mark is! int || registrar == 0 || mark == 0) {
        pixels.dispose();
        return null;
      }
      return EngineScreenTexture._(
        pixels,
        texture,
        Pointer<Void>.fromAddress(registrar),
        Pointer<NativeFunction<_MarkC>>.fromAddress(mark).asFunction<_Mark>(isLeaf: true),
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

  final ScreenTexturePixels _pixels;
  final Pointer<Void> _registrar;
  final _Mark _mark;
  bool _disposed = false;

  @override
  final int textureId;

  @override
  void put(ScreenFrame frame) {
    if (!_disposed) _pixels.put(frame);
  }

  @override
  void clear() => _pixels.clear();

  @override
  void frameReady() {
    if (!_disposed) _mark(_registrar, textureId);
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    // The engine stops drawing it; what it reads meanwhile the library keeps until it is done.
    unawaited(_channel.invokeMethod<void>('unregister', {'texture': textureId}).catchError((Object _) {}));
    _pixels.dispose();
  }
}
