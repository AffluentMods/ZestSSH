// Remote screens: what one frame costs on the two ways the picture is drawn, with the library
// the build hook made for this machine.
//
// The tiles' images (Android, iOS and macOS until 5.0): each changed tile is copied into an
// ImmutableBuffer, made an image by the engine's decoder (raw RGBA, so a second copy), and on a
// device uploaded to the GPU as a texture of its own, drawn, and thrown away a frame or two later.
// Every paint draws every tile kept. The texture (Windows and Linux since 4.3, the phones and
// Macs since 5.0): each changed tile is copied once into the picture the Rust library keeps, and
// only the rectangle that changed is copied again into the buffer the engine draws (lent, as on
// Windows; written, as on iOS and macOS, BGRA; posted, as on Android, the same copy as lent).
//
// Three loads at 1920x1080 in the engine's tiles (256 pixels a side, one tile of all of it where
// most changed, as rust/src/screen/framebuffer.rs packs them): typing (one tile), a window
// dragged (twelve tiles), scrolling (all of it). Prints one `ZSCOST {json}` line a load.
import 'dart:convert';
import 'dart:ffi';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:zest_native/screen.dart';
import 'package:zestssh/features/screens/view/screen_controller.dart';

final class _PixelBuffer extends Struct {
  external Pointer<Uint8> buffer;
  @Size()
  external int width;
  @Size()
  external int height;
  external Pointer<NativeFunction<Void Function(Pointer<Void>)>> release;
  external Pointer<Void> context;
}

typedef _LendC = Pointer<_PixelBuffer> Function(Size, Size, Pointer<Void>);
typedef _Lend = Pointer<_PixelBuffer> Function(int, int, Pointer<Void>);

const _w = 1920;
const _h = 1080;
const _side = 256;
const _frames = 60;

/// [w] by [h] pixels that are not all one colour (nothing is cheaper for being uniform).
Uint8List _pixels(int w, int h, int seed) {
  final out = Uint8List(w * h * 4);
  for (var i = 0; i < out.length; i += 4) {
    out[i] = (i ~/ 4 * 7 + seed) & 0xff;
    out[i + 1] = (i ~/ 4 * 13 + seed * 3) & 0xff;
    out[i + 2] = (i ~/ 4 * 29 + seed * 5) & 0xff;
    out[i + 3] = 255;
  }
  return out;
}

/// The engine's tile at column [col], row [row], cut to the screen.
ScreenTile _tile(int col, int row, Uint8List full) {
  final x = col * _side, y = row * _side;
  final w = (x + _side > _w ? _w - x : _side), h = (y + _side > _h ? _h - y : _side);
  return ScreenTile(x, y, w, h, Uint8List.sublistView(full, 0, w * h * 4));
}

typedef _Load = ({String name, List<ScreenTile> Function(int frame) tiles});

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final lend = Pointer<NativeFunction<_LendC>>.fromAddress(ScreenTexturePixels.pixelBufferCallback).asFunction<_Lend>();
  final tileBytes = [for (var s = 0; s < 4; s++) _pixels(_side, _side, s)];
  final whole = [for (var s = 0; s < 2; s++) _pixels(_w, _h, s)];
  final cols = (_w + _side - 1) ~/ _side, rows = (_h + _side - 1) ~/ _side;

  final loads = <_Load>[
    (name: 'typing, one tile', tiles: (i) => [_tile(2, 1, tileBytes[i % 4])]),
    (
      name: 'a window dragged, 12 tiles',
      tiles: (i) => [
            for (var k = 0; k < 12; k++) _tile((i + k) % cols, (k ~/ 4 + i ~/ 7) % rows, tileBytes[(i + k) % 4]),
          ],
    ),
    (name: 'scrolling, all of it', tiles: (i) => [ScreenTile(0, 0, _w, _h, whole[i % 2])]),
  ];

  test('per frame: the images made, the bytes copied and the time, the tiles against the texture', () async {
    for (final load in loads) {
      // The tiles' images, as ScreenController takes a frame and ScreenPainter draws it.
      final kept = <int, ui.Image>{};
      var made = 0, imageBytes = 0, drawn = 0;
      final decode = Stopwatch();
      for (var i = 0; i < _frames; i++) {
        final tiles = load.tiles(i);
        decode.start();
        final images = await Future.wait(tiles.map(decodeScreenTile));
        decode.stop();
        for (var k = 0; k < tiles.length; k++) {
          final t = tiles[k];
          made++;
          imageBytes += t.pixels.length;
          final all = t.width == _w && t.height == _h;
          if (all) {
            for (final old in kept.values) {
              old.dispose();
            }
            kept.clear();
          }
          kept.remove(all ? -1 : t.y << 16 | t.x)?.dispose();
          kept[all ? -1 : t.y << 16 | t.x] = images[k];
        }
        drawn += kept.length;
      }
      for (final i in kept.values) {
        i.dispose();
      }

      // The texture: put, then the engine's copy of what changed (lent; written or posted alike).
      final pixels = ScreenTexturePixels.open()!;
      // Its first frame is all of it, as a session's is; not counted.
      pixels.put(ScreenFrame(seq: 0, width: _w, height: _h, updates: 1, tiles: [ScreenTile(0, 0, _w, _h, whole[0])]));
      final first = lend(0, 0, Pointer.fromAddress(pixels.id));
      first.ref.release.asFunction<void Function(Pointer<Void>)>()(first.ref.context);
      var putBytes = 0;
      final put = Stopwatch(), copy = Stopwatch();
      for (var i = 0; i < _frames; i++) {
        final tiles = load.tiles(i);
        final frame = ScreenFrame(seq: i + 1, width: _w, height: _h, updates: 1, tiles: tiles);
        put.start();
        expect(pixels.put(frame), isTrue);
        put.stop();
        putBytes += frame.bytes;
        copy.start();
        final p = lend(0, 0, Pointer.fromAddress(pixels.id));
        copy.stop();
        p.ref.release.asFunction<void Function(Pointer<Void>)>()(p.ref.context);
      }
      pixels.dispose();

      final m = {
        'load': load.name,
        'frames': _frames,
        'image_path': {
          'images_made_per_frame': made / _frames,
          'bytes_into_images_per_frame': imageBytes ~/ _frames,
          'cpu_copies_of_them': 2,
          'gpu_textures_made_per_frame': made / _frames,
          'images_drawn_per_paint': drawn / _frames,
          'ms_per_frame_to_make_images': double.parse((decode.elapsedMicroseconds / _frames / 1000).toStringAsFixed(3)),
        },
        'texture_path': {
          'images_made_per_frame': 0,
          'bytes_put_per_frame': putBytes ~/ _frames,
          'ms_per_frame_put': double.parse((put.elapsedMicroseconds / _frames / 1000).toStringAsFixed(3)),
          'ms_per_frame_engine_copy': double.parse((copy.elapsedMicroseconds / _frames / 1000).toStringAsFixed(3)),
          'gpu_textures_made_per_frame': 0,
          'images_drawn_per_paint': 1,
        },
      };
      // ignore: avoid_print
      print('ZSCOST ${jsonEncode(m)}');
      expect(made, greaterThan(0));
    }
  }, timeout: const Timeout(Duration(minutes: 3)));

}
