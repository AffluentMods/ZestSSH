// What drawing a remote screen costs on a device (5.0): the tiles' images against the one
// texture the engine keeps (lib/features/screens/view/screen_texture.dart), each on its own
// session, the app's own path (ScreenShellService over an SshService, the Rust engine built for
// the device, ScreenController and ScreenView) against the WSL test servers
// (tool/remote_screens_test_servers.sh) through the test sshd to the VNC socket.
//
// While each runs, an xterm on the VNC display scrolls text as fast as it can (most of the
// screen changes every update), started over the same SSH connection. The engine's frame
// timings (the UI thread's build and the raster thread's time, a frame each), the pictures shown
// a second and the bytes in are measured, and printed as one `ZSFRAMES {json}` line.
//
//   flutter test integration_test/screen_frame_time_test.dart -d <device> \
//     --dart-define-from-file=<settings.json>
//
// The settings file (ZS_HOST, ZS_SSH_PORT, ZS_USER, ZS_PASSWORD, ZS_VNC_PASSWORD, ZS_SOCKET)
// holds the test account's passwords: made by the runner from the server's root-only file,
// never printed, and deleted after the run. With no ZS_HOST the test does nothing. ZS_PATHS
// says which ways are run, in order (default "tiles,texture").
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/features/screens/session/screen_shell_service.dart';
import 'package:zestssh/features/screens/session/screen_target.dart';
import 'package:zestssh/features/screens/view/screen_controller.dart';
import 'package:zestssh/features/screens/view/screen_texture.dart';
import 'package:zestssh/features/screens/view/screen_view.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/services/ssh_service.dart';
import 'package:zest_native/screen.dart';

const _host = String.fromEnvironment('ZS_HOST');
const _sshPort = int.fromEnvironment('ZS_SSH_PORT', defaultValue: 2240);
const _user = String.fromEnvironment('ZS_USER', defaultValue: 'alex');
const _password = String.fromEnvironment('ZS_PASSWORD');
const _vncPassword = String.fromEnvironment('ZS_VNC_PASSWORD');
const _socket = String.fromEnvironment('ZS_SOCKET', defaultValue: '/run/zestscreens/vnc.sock');
const _paths = String.fromEnvironment('ZS_PATHS', defaultValue: 'tiles,texture');

/// Refuses every certificate: a screen through SSH on the VNC socket has none.
class _NoCertificates implements ScreenTrust {
  @override
  Future<String?> pinned() async => null;
  @override
  Future<bool> ask(ScreenCertificate presented, {String? previous}) async => false;
  @override
  Future<void> remember(ScreenCertificate cert) async {}
}

/// The xterm that scrolls on the VNC display for [seconds], away from the SSH session that
/// starts it.
String _scroller(int seconds) =>
    'DISPLAY=:31 nohup setsid xterm -geometry 200x58+0+0 -e sh -c '
    '\'end=\$((\$(date +%s)+$seconds)); while [ \$(date +%s) -lt \$end ]; do ls -la /usr/lib /usr/bin; done\' '
    '> /dev/null 2>&1 < /dev/null &';

/// A texture whose put and frameReady are timed: the Dart thread's part of a frame.
class _TimedTexture implements ScreenTextureTarget {
  _TimedTexture(this._t, this.took);
  final ScreenTextureTarget _t;
  final List<double> took;
  @override
  int get textureId => _t.textureId;
  @override
  void put(ScreenFrame frame) {
    final sw = Stopwatch()..start();
    _t.put(frame);
    took.add(sw.elapsedMicroseconds / 1000);
  }

  @override
  void frameReady() => _t.frameReady();
  @override
  void clear() => _t.clear();
  @override
  set onFailed(void Function(String reason)? then) => _t.onFailed = then;
  @override
  void dispose() => _t.dispose();
}

double _ms(Duration d) => d.inMicroseconds / 1000;

Map<String, Object?> _spread(List<double> values) {
  if (values.isEmpty) return {'n': 0};
  final sorted = [...values]..sort();
  double at(double q) => sorted[((sorted.length - 1) * q).round()];
  double round(double v) => double.parse(v.toStringAsFixed(2));
  return {
    'n': sorted.length,
    'mean': round(sorted.reduce((a, b) => a + b) / sorted.length),
    'p50': round(at(0.5)),
    'p90': round(at(0.9)),
    'p99': round(at(0.99)),
    'max': round(sorted.last),
  };
}

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;

  testWidgets('a scrolling remote screen drawn as tiles\' images and as one texture: frame times', (tester) async {
    if (_host.isEmpty) {
      debugPrint('ZS_HOST is not set: nothing to run');
      return;
    }
    SharedPreferences.setMockInitialValues({});
    final out = <String, Object?>{
      'when': DateTime.now().toUtc().toIso8601String(),
      'os': Platform.operatingSystem,
      'os_version': Platform.operatingSystemVersion,
      'device_pixel_ratio': tester.view.devicePixelRatio,
      'physical_size': '${tester.view.physicalSize.width.round()}x${tester.view.physicalSize.height.round()}',
    };
    final log = <String>[];

    for (final (run, path) in _paths.split(',').indexed) {
      EngineScreenTexture.debugOff = path != 'texture';
      // The Dart thread's part of each frame: a tile made an image (from the call to the image,
      // the engine's IO thread included), or the frame put into the texture.
      final work = <double>[];
      var tilesTaken = 0;
      Future<ui.Image> timedDecode(ScreenTile t) async {
        tilesTaken++;
        final sw = Stopwatch()..start();
        final image = await decodeScreenTile(t);
        work.add(sw.elapsedMicroseconds / 1000);
        return image;
      }

      Future<ScreenTextureTarget?>? timedTexture() =>
          EngineScreenTexture.open()?.then((t) => t == null ? null : _TimedTexture(t, work));
      final carrier = SshService(
        host: _host,
        port: _sshPort,
        username: _user,
        password: _password,
        onHostKeyVerify: (_, _, _) async => true,
        onLog: log.add,
      );
      final shell = ScreenShellService(
        target: const UnixSocketTarget(_socket),
        trust: _NoCertificates(),
        carrier: carrier,
        carrierLabel: 'wsl-test',
        password: _vncPassword,
        onLog: log.add,
      );
      await shell.connect();
      final s = shell.session!;
      final controller = ScreenController(s, decodeTile: timedDecode, texture: timedTexture);
      await tester.pumpWidget(MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(body: ScreenView(controller: controller)),
      ));
      final waited = Stopwatch()..start();
      while (controller.framesShown == 0) {
        if (waited.elapsed > const Duration(seconds: 15)) fail('no picture on the $path path');
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      // Settled: the first picture's work is not counted.
      await Future<void>.delayed(const Duration(seconds: 1));

      const seconds = 8;
      await carrier.runOnce(_scroller(seconds + 2));
      await Future<void>.delayed(const Duration(milliseconds: 500));
      final timings = <ui.FrameTiming>[];
      void take(List<ui.FrameTiming> t) => timings.addAll(t);
      SchedulerBinding.instance.addTimingsCallback(take);
      final frames = controller.framesShown, inBytes = s.bytesIn;
      work.clear();
      tilesTaken = 0;
      await Future<void>.delayed(const Duration(seconds: seconds));
      SchedulerBinding.instance.removeTimingsCallback(take);
      final shown = controller.framesShown - frames;
      final bytes = s.bytesIn - inBytes;

      out['$run:$path'] = {
        'texture': controller.pictureTexture != null,
        'tiles_made_images_per_s': double.parse((tilesTaken / seconds).toStringAsFixed(1)),
        'dart_ms_per_tile_image_or_texture_put': _spread(work),
        'screen': '${controller.width}x${controller.height}',
        'pictures_shown_per_s': double.parse((shown / seconds).toStringAsFixed(1)),
        'kbps_in': (bytes * 8 / 1000 / seconds).round(),
        'engine_frames_per_s': double.parse((timings.length / seconds).toStringAsFixed(1)),
        'build_ms': _spread([for (final t in timings) _ms(t.buildDuration)]),
        'raster_ms': _spread([for (final t in timings) _ms(t.rasterDuration)]),
        'total_span_ms': _spread([for (final t in timings) _ms(t.totalSpan)]),
        'over_16ms': timings.where((t) => t.totalSpan > const Duration(milliseconds: 16, microseconds: 700)).length,
      };
      await tester.pumpWidget(const SizedBox());
      controller.dispose();
      await shell.disconnect();
      // The scroller ends by itself; the next path starts on a quiet screen.
      await Future<void>.delayed(const Duration(seconds: 3));
    }
    EngineScreenTexture.debugOff = false;
    for (final line in log) {
      expect(line.contains(_vncPassword) || line.contains(_password), isFalse, reason: 'a password in the log');
    }
    // ignore: avoid_print
    print('ZSFRAMES ${jsonEncode(out)}');
  }, timeout: const Timeout(Duration(minutes: 3)));
}
