// Remote screens (5.0): which texture a screen's picture goes into is the platform's to say
// (ScreenTextureKind.of), and the runner's answer on zestssh/screen_texture decides whether
// there is one: Android's runner answers with a surface the library posts to, iOS's and macOS's
// with buffers the library writes, and a runner that cannot make one (or has no such channel)
// leaves the picture to the tiles' images. With the library the build hook made for this
// machine, and the runner played on the channel.
//
// A texture that was made and then shows nothing is given up (the second half of this file):
// a surface whose size the runner refuses, a runner that asks for the picture and can make no
// buffer for it, an engine that does not know the texture, a picture longer than a texture may
// be. The view then draws the tiles' images and says so once in the session's log; a texture
// nothing draws (a hidden view) is left alone however long.
import 'dart:ffi' hide Size;
import 'dart:ffi' as ffi show Size;

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zest_native/screen.dart';
import 'package:zest_native/screen_testing.dart';
import 'package:zestssh/features/screens/view/screen_controller.dart';
import 'package:zestssh/features/screens/view/screen_texture.dart';

import 'screen_view_fixture.dart';

const _channel = MethodChannel('zestssh/screen_texture');

// The library's functions an iOS or macOS runner calls on the engine's raster thread
// (rust/src/lib.rs zest_texture_size and zest_texture_write), called here by the addresses the
// runner is given.
typedef _SizeC = Int32 Function(Uint64, Pointer<Uint32>, Pointer<Uint32>);
typedef _Size = int Function(int, Pointer<Uint32>, Pointer<Uint32>);
typedef _WriteC = Int32 Function(Uint64, Uint32, Pointer<Uint8>, ffi.Size, Uint32, Uint32, Uint8);
typedef _Write = int Function(int, int, Pointer<Uint8>, int, int, int, int);

/// The runner asks for the picture's size, as its copyPixelBuffer starts with: the size, or
/// null where there is no picture.
(int, int)? _runnerAsks(EngineScreenTexture texture) {
  final sizeOf = Pointer<NativeFunction<_SizeC>>.fromAddress(ScreenTexturePixels.sizeCallback).asFunction<_Size>();
  final out = calloc<Uint32>(2);
  try {
    return sizeOf(texture.debugPicture, out, out + 1) == 1 ? (out[0], out[1]) : null;
  } finally {
    calloc.free(out);
  }
}

/// The runner writes its buffer [slot], of [width] by [height]: what the library answered.
int _runnerWrites(EngineScreenTexture texture, int width, int height, {int slot = 0}) {
  final write = Pointer<NativeFunction<_WriteC>>.fromAddress(ScreenTexturePixels.writeCallback).asFunction<_Write>();
  final buffer = calloc<Uint8>(width * height * 4);
  try {
    return write(texture.debugPicture, slot, buffer, width * 4, width, height, 1);
  } finally {
    calloc.free(buffer);
  }
}

ScreenFrame _frame(int seq, int width, int height) =>
    ScreenFrame(seq: seq, width: width, height: height, updates: 1, tiles: [tile(0, 0, width, height, Colors.red)]);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late List<MethodCall> calls;

  void runner(Object? Function(MethodCall call) answer) {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(_channel, (call) async {
      calls.add(call);
      final a = answer(call);
      if (a is Exception) throw a;
      return a;
    });
  }

  setUp(() {
    calls = [];
    EngineScreenTexture.debugOff = false;
    EngineScreenTexture.debugForget();
  });

  tearDown(() {
    EngineScreenTexture.debugOff = true;
    EngineScreenTexture.userOff = false;
    EngineScreenTexture.debugForget();
    debugDefaultTargetPlatformOverride = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(_channel, null);
  });

  test('each platform names its kind of texture in one place, and one has none', () {
    expect(ScreenTextureKind.of(TargetPlatform.android), ScreenTextureKind.surface);
    expect(ScreenTextureKind.of(TargetPlatform.iOS), ScreenTextureKind.writtenBuffers);
    expect(ScreenTextureKind.of(TargetPlatform.macOS), ScreenTextureKind.writtenBuffers);
    expect(ScreenTextureKind.of(TargetPlatform.windows), ScreenTextureKind.pixelBuffer);
    expect(ScreenTextureKind.of(TargetPlatform.linux), ScreenTextureKind.pixelBuffer);
    expect(ScreenTextureKind.of(TargetPlatform.fuchsia), isNull);
    debugDefaultTargetPlatformOverride = TargetPlatform.fuchsia;
    expect(EngineScreenTexture.open(), isNull, reason: 'nothing asked where there is none');
  });

  testWidgets('on Android the picture goes into the surface the runner made: frames are put, posted, and its size told',
      (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    runner((call) => call.method == 'register' ? {'texture': 41, 'posts': true} : null);
    final native = FakeScreenNative();
    final session = ScreenSession.open(const ScreenConnectOptions.vnc(), native: native);
    final engine = native.sessions.single..connect(width: 64, height: 32);
    await tester.pump();
    var decoded = 0;
    final c = ScreenController(session, decodeTile: (t) {
      decoded++;
      return syncDecode(t);
    });
    addTearDown(() {
      c.dispose();
      session.close();
    });
    await tester.pump();
    expect(calls.single.method, 'register');
    final args = calls.single.arguments as Map;
    expect(args['data'], isA<int>().having((id) => id, 'the library\'s texture', greaterThan(0)));
    expect(args.containsKey('callback'), isFalse, reason: 'a surface is posted to, not called back');

    engine.frames.add(ScreenFrame(seq: 1, width: 64, height: 32, updates: 1, tiles: [tile(0, 0, 64, 32, Colors.red)]));
    engine.emit(ScreenEventKind.frame, a: 1);
    await settleFrames(tester);
    expect(c.pictureTexture, 41);
    expect(c.tiles, isEmpty);
    expect(decoded, 0, reason: 'no image is made of a tile');
    final size = calls.where((m) => m.method == 'size').single.arguments as Map;
    expect((size['texture'], size['width'], size['height']), (41, 64, 32));

    // The same size again is not told again; another is.
    engine.frames.add(ScreenFrame(seq: 2, width: 64, height: 32, updates: 1, tiles: [tile(1, 1, 2, 2, Colors.green)]));
    engine.emit(ScreenEventKind.frame, a: 2);
    await settleFrames(tester);
    engine.frames.add(ScreenFrame(seq: 3, width: 20, height: 10, updates: 1, tiles: [tile(0, 0, 20, 10, Colors.blue)]));
    engine.emit(ScreenEventKind.frame, a: 3);
    await settleFrames(tester);
    expect(calls.where((m) => m.method == 'size').map((m) => ((m.arguments as Map)['width'], (m.arguments as Map)['height'])),
        [(64, 32), (20, 10)]);
    expect(c.framesShown, 3);

    c.dispose();
    await tester.pump();
    expect(calls.last.method, 'unregister');
    expect((calls.last.arguments as Map)['texture'], 41);
    debugDefaultTargetPlatformOverride = null;
  });

  test('on iOS and macOS the runner is given the functions that write its buffers, and answers how it is told a frame',
      () async {
    for (final platform in [TargetPlatform.iOS, TargetPlatform.macOS]) {
      calls.clear();
      debugDefaultTargetPlatformOverride = platform;
      runner((call) => call.method == 'register' ? {'texture': 5, 'registrar': 0x1000, 'mark': 0x2000} : null);
      final opened = await EngineScreenTexture.open()!;
      expect(opened, isA<EngineScreenTexture>().having((t) => t.kind, 'kind', ScreenTextureKind.writtenBuffers));
      expect(opened!.textureId, 5);
      final args = calls.single.arguments as Map;
      expect(args['size'], ScreenTexturePixels.sizeCallback);
      expect(args['write'], ScreenTexturePixels.writeCallback);
      expect(args['size'], isNot(0));
      opened.dispose();
    }
  });

  test('where the runner cannot make one, or has no such channel, there is none: the tiles\' images', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    for (final answer in <Object?>[
      null,
      {'texture': 3},
      {'texture': 'x', 'posts': true},
    ]) {
      runner((call) => call.method == 'register' ? answer : null);
      expect(await EngineScreenTexture.open(), isNull, reason: '$answer');
    }
    // An answer it cannot use with a texture in it: the texture it made is let go again.
    expect(calls.map((c) => c.method), ['register', 'register', 'unregister', 'register']);

    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    runner((call) => call.method == 'register' ? {'texture': 5, 'registrar': 0, 'mark': 0x2000} : null);
    expect(await EngineScreenTexture.open(), isNull, reason: 'no registrar to tell');

    runner((call) => PlatformException(code: 'unavailable'));
    expect(await EngineScreenTexture.open(), isNull);
  });

  testWidgets('a runner with no such channel leaves every view after it to the tiles\' images', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    runner((call) => MissingPluginException());
    final native = FakeScreenNative();
    final session = ScreenSession.open(const ScreenConnectOptions.vnc(), native: native);
    final engine = native.sessions.single..connect(width: 8, height: 8);
    await tester.pump();
    final c = ScreenController(session, decodeTile: syncDecode);
    addTearDown(() {
      c.dispose();
      session.close();
    });
    await tester.pump();
    engine.frames.add(ScreenFrame(seq: 1, width: 8, height: 8, updates: 1, tiles: [tile(0, 0, 8, 8, Colors.red)]));
    engine.emit(ScreenEventKind.frame, a: 1);
    await settleFrames(tester);
    expect(c.pictureTexture, isNull);
    expect(c.tiles, hasLength(1));
    expect(calls.single.method, 'register');
    // Not asked again: null at once.
    expect(EngineScreenTexture.open(), isNull);
    debugDefaultTargetPlatformOverride = null;
  });

  test('turned off in Settings, no texture is asked for: every screen is the tiles\' images', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    runner((call) => call.method == 'register' ? {'texture': 5, 'registrar': 0x1000, 'mark': 0x2000} : null);
    EngineScreenTexture.userOff = true;
    expect(EngineScreenTexture.open(), isNull);
    expect(calls, isEmpty);
    EngineScreenTexture.userOff = false;
    final opened = await EngineScreenTexture.open()!;
    expect(opened, isNotNull);
    opened!.dispose();
  });

  testWidgets(
      'on Android a surface that cannot be made at the picture\'s size is asked for three times, then the view draws '
      'the tiles\' images, says so in the session\'s log, and no other texture is asked for', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    runner((call) => switch (call.method) {
          'register' => {'texture': 41, 'posts': true},
          'size' => false,
          _ => null,
        });
    final native = FakeScreenNative();
    final session = ScreenSession.open(const ScreenConnectOptions.vnc(), native: native);
    final log = <String>[];
    session.onLog = log.add;
    final engine = native.sessions.single..connect(width: 64, height: 32);
    await tester.pump();
    var decoded = 0;
    final c = ScreenController(session, decodeTile: (t) {
      decoded++;
      return syncDecode(t);
    });
    await tester.pump();
    engine.frames.add(_frame(1, 64, 32));
    engine.emit(ScreenEventKind.frame, a: 1);
    await settleFrames(tester);
    expect(c.pictureTexture, 41, reason: 'the texture is tried first');
    expect(calls.where((m) => m.method == 'size'), hasLength(1));
    expect(log, isEmpty);

    // Refused: asked again by itself (a screen that stands still sends no frame to ask with).
    await tester.pump(const Duration(milliseconds: 300));
    expect(calls.where((m) => m.method == 'size'), hasLength(2));
    expect(c.pictureTexture, 41);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump();
    expect(calls.where((m) => m.method == 'size'), hasLength(3));
    expect(c.pictureTexture, isNull);
    expect(log, ['screen: drawing fell back to images: no surface of 64 by 32 could be made']);
    expect(calls.last.method, 'unregister');
    expect(engine.shown, [(0, 0, 0, 0)], reason: 'all of the picture again, from the engine');

    engine.frames.add(_frame(2, 64, 32));
    engine.emit(ScreenEventKind.frame, a: 2);
    await settleFrames(tester);
    expect(c.tiles, hasLength(1));
    expect(decoded, 1);
    await tester.pump(const Duration(seconds: 5));
    expect(calls.where((m) => m.method == 'size'), hasLength(3), reason: 'nothing more is asked of the runner');
    expect(log, hasLength(1));

    // The next view of this run asks for none: it would wait on a black picture again.
    expect(EngineScreenTexture.open(), isNull);
    c.dispose();
    session.close();
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('a size call that fails once is sent again, and a size is only counted as told once the runner took it',
      (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    var sizes = 0;
    runner((call) => switch (call.method) {
          'register' => {'texture': 41, 'posts': true},
          // The first call fails (the channel's error); later ones are taken, as an older runner
          // takes them: with no word.
          'size' => ++sizes == 1 ? PlatformException(code: 'error') : null,
          _ => null,
        });
    final texture = (await EngineScreenTexture.open())! as EngineScreenTexture;
    final failed = <String>[];
    texture.onFailed = failed.add;
    texture
      ..put(_frame(1, 64, 32))
      ..frameReady();
    await tester.pump();
    expect(sizes, 1);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump();
    expect(sizes, 2, reason: 'sent again');
    // Taken now: the same size is not told again, with a frame or without.
    texture
      ..put(_frame(2, 64, 32))
      ..frameReady();
    await tester.pump(const Duration(seconds: 3));
    expect(sizes, 2);
    expect(failed, isEmpty);
    expect(texture.failure, isNull);
    texture.dispose();
    await tester.pump();
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets(
      'on Android a surface made again that the library did not take is said by the runner: the size is told again, '
      'and refused a few times the view draws the tiles\' images', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    var refuse = false;
    runner((call) => switch (call.method) {
          'register' => {'texture': 41, 'posts': true},
          'size' => !refuse,
          _ => null,
        });
    Future<void> runnerSays(String method, Object? arguments) =>
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.handlePlatformMessage(
            _channel.name, _channel.codec.encodeMethodCall(MethodCall(method, arguments)), (_) {});
    final native = FakeScreenNative();
    final session = ScreenSession.open(const ScreenConnectOptions.vnc(), native: native);
    final log = <String>[];
    session.onLog = log.add;
    final engine = native.sessions.single..connect(width: 64, height: 32);
    await tester.pump();
    final c = ScreenController(session, decodeTile: syncDecode);
    addTearDown(() {
      c.dispose();
      session.close();
    });
    await tester.pump();
    engine.frames.add(_frame(1, 64, 32));
    engine.emit(ScreenEventKind.frame, a: 1);
    await settleFrames(tester);
    expect(c.pictureTexture, 41);
    expect(calls.where((m) => m.method == 'size'), hasLength(1));

    // The app comes back and the new surface is not taken: the size is told again, which hands
    // it over again, and taken this time the texture stays.
    await runnerSays('attachFailed', {'texture': 41});
    await tester.pump();
    expect(calls.where((m) => m.method == 'size'), hasLength(2));
    expect(c.pictureTexture, 41);
    expect(log, isEmpty);

    // A texture of another number is none of this one's.
    await runnerSays('attachFailed', {'texture': 7});
    await tester.pump();
    expect(calls.where((m) => m.method == 'size'), hasLength(2));

    // Not taken again, and the size refused too: given up, the tiles' images.
    refuse = true;
    await runnerSays('attachFailed', {'texture': 41});
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump();
    expect(c.pictureTexture, isNull);
    expect(log.single, startsWith('screen: drawing fell back to images: '));
    expect(calls.last.method, 'unregister');
    engine.frames.add(_frame(2, 64, 32));
    engine.emit(ScreenEventKind.frame, a: 2);
    await settleFrames(tester);
    expect(c.tiles, hasLength(1));
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets(
      'on iOS and macOS a runner that asks for the picture and can make no buffer for it is given up after two '
      'seconds; a texture nothing draws is left alone', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    var marked = 0;
    final texture = EngineScreenTexture.debugOver(ScreenTextureKind.writtenBuffers, textureId: 9, mark: () {
      marked++;
      return true;
    })!;
    final failed = <String>[];
    texture.onFailed = failed.add;

    // Its view is hidden: the engine is told of each frame and asks for none.
    texture
      ..put(_frame(1, 8, 4))
      ..frameReady();
    expect(marked, 1);
    await tester.pump(const Duration(seconds: 10));
    expect(failed, isEmpty, reason: 'nothing was tried, so nothing is owed');

    // Drawn, and the runner works: it asks and writes.
    texture
      ..put(_frame(2, 8, 4))
      ..frameReady();
    expect(_runnerAsks(texture), (8, 4));
    expect(_runnerWrites(texture, 8, 4), 1);
    await tester.pump(const Duration(seconds: 10));
    expect(failed, isEmpty);

    // A larger picture, for which the runner can make no buffer: it asks, and writes none.
    texture
      ..put(_frame(3, 16, 8))
      ..frameReady();
    expect(_runnerAsks(texture), (16, 8));
    await tester.pump(const Duration(milliseconds: 1600));
    expect(failed, isEmpty, reason: 'three looks are not yet four');
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump();
    expect(failed, hasLength(1));
    expect(texture.failure, isNotNull);
    // Given up: nothing more goes into it or is said to the engine.
    texture
      ..put(_frame(4, 16, 8))
      ..frameReady();
    expect(marked, 3);
    await tester.pump(const Duration(seconds: 5));
    expect(failed, hasLength(1), reason: 'said once');
    expect(EngineScreenTexture.open(), isNull, reason: 'no other texture in this run of the app');
    texture.dispose();
    await tester.pump();
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('a runner that is slow for a moment and then writes is not given up', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    final texture = EngineScreenTexture.debugOver(ScreenTextureKind.writtenBuffers, textureId: 9, mark: () => true)!;
    final failed = <String>[];
    texture.onFailed = failed.add;
    texture
      ..put(_frame(1, 8, 4))
      ..frameReady();
    expect(_runnerAsks(texture), (8, 4));
    // Owed for a second and a half, then written.
    await tester.pump(const Duration(milliseconds: 1500));
    expect(_runnerWrites(texture, 8, 4), 1);
    await tester.pump(const Duration(seconds: 5));
    expect(failed, isEmpty);
    expect(texture.failure, isNull);
    texture.dispose();
    await tester.pump();
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('an engine that does not know the texture when told of a frame is given up after two seconds',
      (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    var known = true;
    final texture = EngineScreenTexture.debugOver(ScreenTextureKind.pixelBuffer, textureId: 9, mark: () => known)!;
    final failed = <String>[];
    texture.onFailed = failed.add;
    texture
      ..put(_frame(1, 8, 4))
      ..frameReady();
    await tester.pump(const Duration(seconds: 5));
    expect(failed, isEmpty);
    known = false;
    texture
      ..put(_frame(2, 8, 4))
      ..frameReady();
    await tester.pump(const Duration(milliseconds: 2100));
    await tester.pump();
    expect(failed, ['the engine does not know the texture']);
    texture.dispose();
    await tester.pump();
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('a picture longer than a texture of the platform may be is never given to the engine', (tester) async {
    for (final (platform, kind, width) in [
      (TargetPlatform.android, ScreenTextureKind.surface, 4097),
      (TargetPlatform.windows, ScreenTextureKind.pixelBuffer, 16385),
      (TargetPlatform.macOS, ScreenTextureKind.writtenBuffers, 16385),
    ]) {
      debugDefaultTargetPlatformOverride = platform;
      expect(EngineScreenTexture.longestSide(kind), width - 1);
      var marked = 0;
      final texture = EngineScreenTexture.debugOver(kind, textureId: 9, mark: kind == ScreenTextureKind.surface ? null : () {
        marked++;
        return true;
      })!;
      final failed = <String>[];
      texture.onFailed = failed.add;
      // One row of it: a wide picture of few pixels.
      final wide = ScreenFrame(seq: 1, width: width, height: 2, updates: 1, tiles: [tile(0, 0, 2, 2, Colors.red)]);
      texture
        ..put(wide)
        ..frameReady();
      expect(failed, isEmpty, reason: 'told on a turn of its own, never from inside put');
      await tester.pump();
      expect(failed, hasLength(1), reason: '$platform');
      expect(failed.single, contains('$width by 2'));
      expect(marked, 0, reason: 'the engine is told of no frame');
      expect(_runnerAsks(texture), isNull, reason: 'the library was given none of it');
      texture.dispose();
      await tester.pump();
      // This picture cannot be a texture; another screen's can.
      runner((call) => call.method == 'register' ? {'texture': 5, 'posts': true, 'registrar': 0x1000, 'mark': 0x2000} : null);
      final next = await EngineScreenTexture.open();
      expect(next, isNotNull, reason: '$platform: the next view asks again');
      next!.dispose();
      await tester.pump();
    }
    debugDefaultTargetPlatformOverride = null;
  });

  // Each time the engine is told, a pixel buffer texture copies the whole picture to the graphics
  // card (Windows: glTexImage2D of all of it), however little changed.
  testWidgets('the engine is told of a frame at most once a frame of its own, and never while nothing is new',
      (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    var marks = 0;
    final texture = EngineScreenTexture.debugOver(ScreenTextureKind.pixelBuffer, textureId: 9, mark: () {
      marks++;
      return true;
    })!;
    ScreenFrame small(int i) =>
        ScreenFrame(seq: i + 1, width: 64, height: 32, updates: 1, tiles: [tile(i % 16 * 4, i ~/ 16 % 8 * 4, 4, 4, Colors.red)]);

    // 200 small changes within one frame's time, each put and said to be ready as it comes.
    for (var i = 0; i < 200; i++) {
      texture
        ..put(small(i))
        ..frameReady();
    }
    expect(marks, 1, reason: 'the engine is told once in this frame');
    await tester.pump(const Duration(milliseconds: 16));
    expect(marks, 2, reason: 'what came after it is told once, on the next frame');

    // Nothing new: frames go by, a frame is said to be ready, and the engine is told nothing.
    for (var i = 0; i < 5; i++) {
      texture.frameReady();
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(marks, 2);

    // One change a frame: told once a frame.
    for (var i = 0; i < 3; i++) {
      texture
        ..put(small(i))
        ..frameReady();
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(marks, 5);
    texture.dispose();
    await tester.pump();
    debugDefaultTargetPlatformOverride = null;
  });
}
