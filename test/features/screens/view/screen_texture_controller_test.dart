// Remote screens (4.3): where the engine takes a texture of its own (Windows),
// the picture goes into one texture updated in place, and no image is made per
// tile: a screen that changes fast made hundreds of GPU textures a second, and
// a graphics driver that fell over under that took the app with it (NVIDIA's,
// soaked against QEMU's VNC server). The controller and the view on the fake
// engine, with a texture played in Dart.
import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zest_native/screen.dart';
import 'package:zest_native/screen_testing.dart';
import 'package:zestssh/features/screens/view/screen_controller.dart';
import 'package:zestssh/features/screens/view/screen_texture.dart';

import 'screen_view_fixture.dart';

/// A texture played: the picture it holds, and what it was told.
class _Texture implements ScreenTextureTarget {
  _Texture(this.textureId);

  @override
  final int textureId;
  int width = 0;
  int height = 0;
  Uint8List rgba = Uint8List(0);
  int ready = 0;
  int clears = 0;
  bool disposed = false;

  @override
  void put(ScreenFrame frame) {
    if (frame.width != width || frame.height != height) {
      width = frame.width;
      height = frame.height;
      rgba = Uint8List(width * height * 4);
    }
    for (final t in frame.tiles) {
      for (var row = 0; row < t.height; row++) {
        final at = ((t.y + row) * width + t.x) * 4;
        rgba.setRange(at, at + t.width * 4, t.pixels, row * t.width * 4);
      }
    }
  }

  Color at(int x, int y) {
    final i = (y * width + x) * 4;
    return Color.fromARGB(rgba[i + 3], rgba[i], rgba[i + 1], rgba[i + 2]);
  }

  @override
  void clear() {
    clears++;
    width = 0;
    height = 0;
    rgba = Uint8List(0);
  }

  @override
  void frameReady() => ready++;

  /// What the view asked to be told with when the texture shows nothing.
  void Function(String reason)? failed;

  @override
  set onFailed(void Function(String reason)? then) => failed = then;

  @override
  void dispose() => disposed = true;
}

const _red = Color(0xFFFF0000);
const _green = Color(0xFF00FF00);

void main() {
  late FakeScreenNative native;
  late ScreenSession session;
  late FakeScreenSession engine;
  var decoded = 0;
  var seq = 0;

  Future<ui.Image> counting(ScreenTile t) {
    decoded++;
    return syncDecode(t);
  }

  Future<ScreenController> connect(WidgetTester tester, ScreenTextureOpener texture, {int width = 64, int height = 32}) async {
    decoded = 0;
    native = FakeScreenNative();
    session = ScreenSession.open(const ScreenConnectOptions.vnc(), native: native);
    engine = native.sessions.single;
    engine.connect(width: width, height: height);
    await tester.pump();
    final c = ScreenController(session, decodeTile: counting, texture: texture);
    addTearDown(() {
      c.dispose();
      session.close();
    });
    await tester.pump();
    return c;
  }

  void frame(ScreenController c, List<ScreenTile> tiles, {int? width, int? height}) {
    seq++;
    engine.frames.add(ScreenFrame(seq: seq, width: width ?? c.width, height: height ?? c.height, updates: 1, tiles: tiles));
    engine.emit(ScreenEventKind.frame, a: seq);
  }

  testWidgets('frames go into the texture, no image is made of a tile, and the engine is told each one', (tester) async {
    final texture = _Texture(7);
    final c = await connect(tester, () => Future.value(texture));
    await tester.pump();
    frame(c, [tile(0, 0, 64, 32, _red)]);
    await settleFrames(tester);
    frame(c, [tile(8, 8, 4, 4, _green)]);
    await settleFrames(tester);

    expect(decoded, 0, reason: 'an image was made of a tile');
    expect(c.tiles, isEmpty);
    expect(c.hasPicture, isTrue);
    expect(c.pictureTexture, 7);
    expect(texture.ready, 2);
    expect(c.framesShown, 2);
    expect((texture.width, texture.height), (64, 32));
    expect(texture.at(9, 9), isColor(_green));
    expect(texture.at(0, 0), isColor(_red), reason: 'what did not change stays');
    expect(engine.frames, isEmpty, reason: 'every frame was taken');
  });

  testWidgets('the view draws the texture where the picture goes, sized as it is', (tester) async {
    final c = await connect(tester, () => Future.value(_Texture(3)), width: 400, height: 250);
    await pumpView(tester, c, size: const Size(400, 250));
    expect(find.byKey(const ValueKey('screen-texture')), findsNothing, reason: 'no picture yet');
    frame(c, [tile(0, 0, 400, 250, _red)]);
    await settleFrames(tester);

    final shown = find.byKey(const ValueKey('screen-texture'));
    expect(shown, findsOneWidget);
    expect(tester.widget<Texture>(shown).textureId, 3);
    expect(tester.getRect(shown), const Rect.fromLTWH(0, 0, 400, 250));
    expect(find.byKey(const ValueKey('screen-waiting')), findsNothing);
  });

  testWidgets('no frame is taken until it is known whether there is a texture', (tester) async {
    final answer = Completer<ScreenTextureTarget?>();
    final c = await connect(tester, () => answer.future);
    frame(c, [tile(0, 0, 64, 32, _red)]);
    await settleFrames(tester);
    expect(c.framesShown, 0);
    expect(engine.frames, hasLength(1), reason: 'the frame waits in the engine');

    final texture = _Texture(1);
    answer.complete(texture);
    await settleFrames(tester);
    expect(c.framesShown, 1);
    expect(texture.at(0, 0), isColor(_red));
    expect(decoded, 0);
  });

  testWidgets('where none could be made, or there is none to have, the picture is the tiles as before', (tester) async {
    for (final opener in <ScreenTextureOpener>[() => Future.value(null), () => null]) {
      final c = await connect(tester, opener);
      frame(c, [tile(0, 0, 64, 32, _red)]);
      await settleFrames(tester);
      expect(c.pictureTexture, isNull);
      expect(c.tiles, hasLength(1));
      expect(decoded, 1);
    }
  });

  testWidgets('another size starts the texture over at that size', (tester) async {
    final texture = _Texture(1);
    final c = await connect(tester, () => Future.value(texture));
    frame(c, [tile(0, 0, 64, 32, _red)]);
    await settleFrames(tester);
    frame(c, [tile(0, 0, 20, 10, _green)], width: 20, height: 10);
    await settleFrames(tester);
    expect((texture.width, texture.height), (20, 10));
    expect((c.width, c.height), (20, 10));
    expect(texture.at(19, 9), isColor(_green));
  });

  testWidgets('a texture that shows nothing goes, and the picture is the tiles\' images from all of it, said in the log',
      (tester) async {
    final texture = _Texture(7);
    final c = await connect(tester, () => Future.value(texture));
    final log = <String>[];
    session.onLog = log.add;
    await pumpView(tester, c, size: const Size(64, 32));
    frame(c, [tile(0, 0, 64, 32, _red)]);
    await settleFrames(tester);
    frame(c, [tile(8, 8, 4, 4, _green)]);
    await settleFrames(tester);
    expect(c.pictureTexture, 7);
    expect(find.byKey(const ValueKey('screen-texture')), findsOneWidget);
    expect(engine.shown, isEmpty);

    // Nothing of it reached the screen: the texture says so.
    expect(texture.failed, isNotNull, reason: 'the view listens');
    texture.failed!('no buffer could be made for the picture');
    expect(texture.disposed, isTrue);
    expect(c.pictureTexture, isNull);
    expect(c.hasPicture, isFalse, reason: 'no picture until the tiles come');
    expect(log, ['screen: drawing fell back to images: no buffer could be made for the picture']);
    // The engine is asked for the part shown again, which starts with all of it: the server is not.
    expect(engine.shown, [(0, 0, 0, 0)]);
    expect(engine.fullRefreshes, 0);

    // All of it comes, and is drawn as images; later frames too, and the texture is asked nothing more.
    final readyBefore = texture.ready;
    seq++;
    engine.frames.add(ScreenFrame(seq: seq, width: 64, height: 32, updates: 1, tiles: [tile(0, 0, 64, 32, _red)]));
    await settleFrames(tester);
    expect(c.tiles, hasLength(1));
    expect(decoded, 1);
    expect(find.byKey(const ValueKey('screen-texture')), findsNothing);
    frame(c, [tile(8, 8, 4, 4, _green)]);
    await settleFrames(tester);
    expect(c.tiles, hasLength(2));
    expect(texture.ready, readyBefore);
    expect((c.width, c.height), (64, 32));

    // Said twice by a texture: once is all it does.
    texture.failed!('again');
    expect(log, hasLength(1));
    expect(engine.shown, hasLength(1));
  });

  testWidgets('with one display shown, the tiles\' images start from that display again', (tester) async {
    final texture = _Texture(7);
    final c = await connect(tester, () => Future.value(texture), width: 128, height: 32);
    engine.displays([
      [0, 0, 64, 32],
      [64, 0, 64, 32],
    ]);
    await tester.pump();
    c.showDisplay(1);
    await settleFrames(tester);
    expect(engine.shown.last, (64, 0, 64, 32));
    engine.frames.add(ScreenFrame(seq: ++seq, width: 64, height: 32, updates: 1, tiles: [tile(0, 0, 64, 32, _green)]));
    engine.emit(ScreenEventKind.frame, a: seq);
    await settleFrames(tester);
    expect(c.pictureTexture, 7);
    final shownBefore = engine.shown.length;

    texture.failed!('nothing reached the surface');
    expect(engine.shown.length, shownBefore + 1);
    expect(engine.shown.last, (64, 0, 64, 32), reason: 'the same display, from all of it');
    engine.frames.add(ScreenFrame(seq: ++seq, width: 64, height: 32, updates: 1, tiles: [tile(0, 0, 64, 32, _green)]));
    await settleFrames(tester);
    expect(c.tiles, hasLength(1));
    expect(c.displays.value.shown, 1);
  });

  testWidgets('the texture goes with the view, and one that comes after the view went goes at once', (tester) async {
    final texture = _Texture(1);
    final c = await connect(tester, () => Future.value(texture));
    c.dispose();
    expect(texture.disposed, isTrue);

    final late = Completer<ScreenTextureTarget?>();
    final c2 = await connect(tester, () => late.future);
    c2.dispose();
    final lateOne = _Texture(2);
    late.complete(lateOne);
    await tester.pump();
    expect(lateOne.disposed, isTrue);
  });

  // Each image made of a cursor's shape is an upload to the graphics card on the engine's IO
  // thread, while its raster thread draws the picture.
  testWidgets('a cursor shape that comes again is not made again, and new shapes are made one a frame at most',
      (tester) async {
    final c = await connect(tester, () => null);
    Uint8List shape(Color color, {int hot = 1}) => (BytesBuilder()
          ..add([4, 0, 4, 0, hot, 0, hot, 0])
          ..add(solid(color, 16)))
        .toBytes();

    // The same arrow at each of 50 moves.
    for (var i = 0; i < 50; i++) {
      engine.emit(ScreenEventKind.cursor, data: shape(_green));
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(decoded, 1, reason: 'one shape, made once');
    final arrow = c.remoteCursor!.image;
    expect(arrow, isNotNull);

    // Back and forth between two shapes: each made once, and each shown as it comes.
    for (var i = 0; i < 10; i++) {
      engine.emit(ScreenEventKind.cursor, data: shape(_red));
      await tester.pump(const Duration(milliseconds: 16));
      expect(c.remoteCursor!.image, isNot(same(arrow)));
      engine.emit(ScreenEventKind.cursor, data: shape(_green));
      await tester.pump(const Duration(milliseconds: 16));
      expect(c.remoteCursor!.image, same(arrow));
    }
    expect(decoded, 2);

    // A hundred new shapes within one frame: the newest is shown, and the ones before it are
    // never made.
    for (var i = 0; i < 100; i++) {
      engine.emit(ScreenEventKind.cursor, data: shape(Color.fromARGB(255, i, 0, 200), hot: i % 4));
    }
    await settleFrames(tester);
    expect(decoded, 3);
    expect(c.remoteCursor!.hotX, 99 % 4);
    expect(c.remoteCursor!.image, isNot(same(arrow)));

    // Hidden, then the arrow again: nothing new is made.
    engine.emit(ScreenEventKind.cursor, data: Uint8List(8));
    await tester.pump();
    expect(c.remoteCursor!.hidden, isTrue);
    engine.emit(ScreenEventKind.cursor, data: shape(_green));
    await tester.pump();
    expect(c.remoteCursor!.image, same(arrow));
    expect(decoded, 3);
  });
}
