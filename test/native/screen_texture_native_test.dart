import 'dart:ffi';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:zest_native/screen.dart';

/// What the engine is lent (rust/src/screen/texture.rs PixelBuffer, Windows'
/// FlutterDesktopPixelBuffer).
final class _PixelBuffer extends Struct {
  external Pointer<Uint8> buffer;
  @Size()
  external int width;
  @Size()
  external int height;
  external Pointer<NativeFunction<Void Function(Pointer<Void>)>> release;
  external Pointer<Void> context;
}

/// What Android's runner calls when its engine is destroyed and the process stays: every
/// session the library runs is ended (rust/src/lib.rs zest_screen_close_all).
@Native<Uint32 Function()>(symbol: 'zest_screen_close_all', assetId: 'package:zest_native/src/bindings.dart')
external int _closeAll();

typedef _LendC = Pointer<_PixelBuffer> Function(Size, Size, Pointer<Void>);
typedef _Lend = Pointer<_PixelBuffer> Function(int, int, Pointer<Void>);

/// A remote screen's picture as one texture (4.3): Dart puts a frame's tiles into the library's
/// picture, and the engine is lent it through the function the runner registers (called here
/// by its address, as the engine calls it). With the library the build hook made for this
/// machine.
void main() {
  final lend = Pointer<NativeFunction<_LendC>>.fromAddress(ScreenTexturePixels.pixelBufferCallback)
      .asFunction<_Lend>();

  /// What the engine would copy: the pixels, and its size; released at once.
  (Uint8List, int, int)? lent(ScreenTexturePixels pixels) {
    final p = lend(0, 0, Pointer.fromAddress(pixels.id));
    if (p == nullptr) return null;
    final b = p.ref;
    final out = (Uint8List.fromList(b.buffer.asTypedList(b.width * b.height * 4)), b.width, b.height);
    b.release.asFunction<void Function(Pointer<Void>)>()(b.context);
    return out;
  }

  Uint8List solid(int w, int h, int v) => Uint8List.fromList([for (var i = 0; i < w * h; i++) ...[v, v, v, 255]]);

  test("a frame's tiles go where they go, and the engine is lent the whole picture", () {
    final pixels = ScreenTexturePixels.open()!;
    addTearDown(pixels.dispose);
    expect(lent(pixels), isNull, reason: 'no picture before a frame');

    expect(
      pixels.put(ScreenFrame(seq: 1, width: 4, height: 2, updates: 1, tiles: [ScreenTile(0, 0, 4, 2, solid(4, 2, 10))])),
      isTrue,
    );
    expect(
      pixels.put(ScreenFrame(seq: 2, width: 4, height: 2, updates: 1, tiles: [ScreenTile(2, 1, 1, 1, solid(1, 1, 200))])),
      isTrue,
    );
    final (px, w, h) = lent(pixels)!;
    expect((w, h), (4, 2));
    int at(int x, int y) => px[(y * 4 + x) * 4];
    expect([at(0, 0), at(2, 1), at(3, 1)], [10, 200, 10]);
  });

  test('a session\'s views: a window that left its view open is cleaned up by its number, however many windows there were',
      () async {
    final session = ScreenSession.open(const ScreenConnectOptions.vnc());
    addTearDown(session.close);
    expect(session.openViews, 0);
    // Twenty windows one after the other, each ending without closing its view: a session has
    // sixteen places for views.
    for (var window = 1; window <= 20; window++) {
      final reader = ScreenSession.reader(session.handle, protocol: ScreenProtocol.vnc, viewOwner: window);
      expect(reader.isClosed, isFalse, reason: 'window $window got no view');
      expect(session.openViews, 1);
      expect(session.closeViewsOf(window), 1);
      expect(session.openViews, 0);
      // What is left of it: its own close comes late and closes nothing of anybody's.
      final other = session.openView(x: 0, y: 0, width: 8, height: 8)!;
      reader.close();
      expect(other.alive, isTrue);
      other.close();
    }
    expect(session.closeViewsOf(99), 0);
    // Without the cleanup the seventeenth has none.
    final left = [
      for (var window = 1; window <= 17; window++)
        ScreenSession.reader(session.handle, protocol: ScreenProtocol.vnc, viewOwner: 100 + window),
    ];
    expect(left.take(16).every((r) => !r.isClosed), isTrue);
    expect(left.last.isClosed, isTrue, reason: 'sixteen places');
    for (final r in left) {
      r.close();
    }
    expect(session.openViews, 0);
  });

  test('every session is ended at once for a runner whose engine went, with its views', () async {
    final sessions = [for (var i = 0; i < 3; i++) ScreenSession.open(const ScreenConnectOptions.vnc())];
    for (final s in sessions) {
      addTearDown(s.close);
    }
    final view = sessions.first.openView(x: 0, y: 0, width: 8, height: 8)!;
    expect(view.alive, isTrue);
    expect(_closeAll(), 3);
    // Each one hears its end from its own thread.
    for (var i = 0; i < 200 && !sessions.every((s) => s.isClosed); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect([for (final s in sessions) s.isClosed], [true, true, true]);
    expect(view.alive, isFalse);
    expect(_closeAll(), 0, reason: 'nothing left to end');
  });

  test('a tile outside its frame is not taken; a cleared or freed picture is lent nothing', () {
    final pixels = ScreenTexturePixels.open()!;
    expect(
      pixels.put(ScreenFrame(seq: 1, width: 4, height: 4, updates: 1, tiles: [ScreenTile(3, 3, 2, 2, solid(2, 2, 1))])),
      isFalse,
    );
    expect(pixels.put(ScreenFrame(seq: 2, width: 2, height: 2, updates: 1, tiles: [ScreenTile(0, 0, 2, 2, solid(2, 2, 1))])), isTrue);
    pixels.clear();
    expect(lent(pixels), isNull);
    pixels.dispose();
    expect(pixels.put(ScreenFrame(seq: 3, width: 2, height: 2, updates: 1, tiles: [ScreenTile(0, 0, 2, 2, solid(2, 2, 1))])), isFalse);
    expect(lent(pixels), isNull);
  });

  test('a frame that was freed is not read: nothing of it goes into the picture', () {
    final pixels = ScreenTexturePixels.open()!;
    addTearDown(pixels.dispose);
    var freed = 0;
    // Its pixels are the library's until it is freed; after that they are memory read by no one.
    final frame = ScreenFrame(
      seq: 1,
      width: 2,
      height: 2,
      updates: 1,
      tiles: [ScreenTile(0, 0, 2, 2, solid(2, 2, 7))],
      onFree: () => freed++,
    )..free();
    expect(freed, 1);
    expect(pixels.put(frame), isFalse);
    expect(lent(pixels), isNull, reason: 'a freed frame made a picture');
  });
}
