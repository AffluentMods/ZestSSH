@Tags(['e2e'])
library;

import 'dart:io';

import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:zestssh/services/app_updater.dart';
import 'package:zestssh/services/background_update.dart';
import 'package:zestssh/services/update_check_service.dart';
import 'package:zestssh/services/update_manifest.dart';

/// Updates installed as the app quits, for real on Linux: a stand-in program
/// (compiled, so that /proc names it as the folder's program) in a folder of
/// its own in the temporary folder, releases as the website's archives are
/// (the bundle's contents at the top), and the real helper (kLinuxSwapScript)
/// run by /bin/sh. Runs only with ZEST_UPDATER_E2E=1.
///
/// 1. 1.0.0 to 2.0.0 at quit: unpacked beside the folder in the background,
///    swapped in once the stand-in has gone, nothing opened.
/// 2. 2.0.0 to 3.0.0 put off: a second stand-in runs from the folder; the
///    helper changes nothing and leaves swap.log.skipped; ready again at the
///    next start.
void main() {
  final on = Platform.isLinux && Platform.environment['ZEST_UPDATER_E2E'] == '1';

  late Directory t;
  late Directory inst;
  final archives = <String, File>{};

  String standInSource() => r'''
import 'dart:io';

Future<void> main() async {
  final dir = File(Platform.resolvedExecutable).parent;
  final up = dir.parent.parent.path;
  final version = File('${dir.path}/version.txt').readAsStringSync().trim();
  File('$up/starts.log').writeAsStringSync('$pid $version\n', mode: FileMode.append, flush: true);
  final quit = File('$up/quit-$pid');
  for (var i = 0; i < 1200 && !quit.existsSync(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
}
''';

  String version() => File(p.join(inst.path, 'version.txt')).readAsStringSync().trim();

  List<(int, String)> starts() {
    final f = File(p.join(t.path, 'starts.log'));
    if (!f.existsSync()) return const [];
    return [
      for (final l in f.readAsLinesSync().where((l) => l.trim().isNotEmpty)) (int.parse(l.split(' ').first), l.split(' ').last),
    ];
  }

  Future<int> startStandIn() async {
    final before = starts().length;
    await Process.start(p.join(inst.path, 'zestssh'), const [], mode: ProcessStartMode.detached);
    for (var i = 0; i < 100 && starts().length == before; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    return starts().last.$1;
  }

  void quit(int pid) => File(p.join(t.path, 'quit-$pid')).writeAsStringSync('quit');
  bool running(int pid) => Directory('/proc/$pid').existsSync() && !File('/proc/$pid/stat').readAsStringSync().contains(') Z ');

  Future<void> waitFor(bool Function() done, {String? what}) async {
    for (var i = 0; i < 400; i++) {
      if (done()) return;
      await Future<void>.delayed(const Duration(milliseconds: 250));
    }
    fail('waited for ${what ?? 'it'}');
  }

  UpdateInfo release(String v) {
    final bytes = archives[v]!.readAsBytesSync();
    return UpdateInfo(
      version: v,
      downloadUrl: 'https://zestssh.com/download',
      package: UpdatePackage(
        url: Uri.parse('https://zestssh.com/downloads/ZestSSH-$v-linux-x64.tar.gz'),
        sha256: crypto.sha256.convert(bytes).toString(),
        size: bytes.length,
      ),
    );
  }

  http.Client site() => MockClient((r) async {
        final v = RegExp(r'ZestSSH-(.+)-linux-x64\.tar\.gz').firstMatch(r.url.path)?.group(1);
        final f = archives[v];
        return f == null ? http.Response('', 404) : http.Response.bytes(f.readAsBytesSync(), 200);
      });

  BackgroundUpdater background(String runningVersion, int pid) => BackgroundUpdater(
        root: () async => Directory(p.join(t.path, 'home', '.local', 'share', 'zestssh', 'updates')),
        makeUpdater: (root) => AppUpdater(
          tempRoot: root,
          clientFactory: site,
          platform: UpdatePlatform.linux,
          executable: p.join(inst.path, 'zestssh'),
          pid: pid,
          environment: const {},
          systemRoot: t.path,
        ),
        running: () async => (version: runningVersion, build: null),
        bytesPerSecond: null,
      );

  Future<BackgroundUpdateState> until(BackgroundUpdater bg, bool Function(BackgroundUpdateState s) done) async {
    for (var i = 0; i < 1200; i++) {
      if (done(bg.state.value)) return bg.state.value;
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    fail('stayed at ${bg.state.value}');
  }

  setUpAll(() async {
    if (!on) return;
    t = await Directory.systemTemp.createTemp('zest-update-at-quit-linux-');
    final src = Directory(p.join(t.path, 'src'))..createSync();
    File(p.join(src.path, 'standin.dart')).writeAsStringSync(standInSource());
    final exe = p.join(t.path, 'standin');
    final dart = p.join(Platform.environment['FLUTTER_ROOT'] ?? '', 'bin', 'cache', 'dart-sdk', 'bin', 'dart');
    final compiled = await Process.run(dart, ['compile', 'exe', p.join(src.path, 'standin.dart'), '-o', exe]);
    expect(compiled.exitCode, 0, reason: '${compiled.stdout}${compiled.stderr}');
    for (final v in ['1.0.0', '2.0.0', '3.0.0']) {
      final bundle = Directory(p.join(t.path, 'bundle', v))..createSync(recursive: true);
      File(exe).copySync(p.join(bundle.path, 'zestssh'));
      await Process.run('chmod', ['755', p.join(bundle.path, 'zestssh')]);
      File(p.join(bundle.path, 'version.txt')).writeAsStringSync(v);
      final archive = File(p.join(t.path, 'ZestSSH-$v-linux-x64.tar.gz'));
      final r = await Process.run('tar', ['-czf', archive.path, '-C', bundle.path, '.']);
      expect(r.exitCode, 0);
      archives[v] = archive;
    }
    // 1.0.0 as the archive's own script leaves it: a folder in the person's home.
    inst = Directory(p.join(t.path, 'apps', 'ZestSSH'))..createSync(recursive: true);
    final r = await Process.run('tar', ['-xzf', archives['1.0.0']!.path, '-C', inst.path]);
    expect(r.exitCode, 0);
    expect(version(), '1.0.0');
  });

  tearDownAll(() async {
    if (!on) return;
    for (final s in starts()) {
      quit(s.$1);
    }
    await Future<void>.delayed(const Duration(seconds: 1));
    try {
      await t.delete(recursive: true);
    } catch (_) {}
  });

  test('1. installed as the app quits: swapped in once it has gone, nothing opened', () async {
    final pid = await startStandIn();
    final bg = background('1.0.0', pid);
    addTearDown(bg.dispose);
    await bg.start();
    await bg.found(release('2.0.0'));
    final ready = await until(bg, (s) => s is BackgroundReady || s is BackgroundFailed);
    expect(ready, isA<BackgroundReady>(), reason: '$ready');
    final staged = (ready as BackgroundReady).prepared.staged!;
    expect(Directory(staged).existsSync(), isTrue, reason: 'unpacked beside the folder in the background');
    PreparedUpdate? noted;
    expect(await bg.applyAtQuit(note: (prepared) async => noted = prepared), isTrue);
    expect(noted!.arguments.last, 'quit');
    expect(noted!.arguments[1], '$pid');
    await Future<void>.delayed(const Duration(seconds: 2));
    expect(version(), '1.0.0', reason: 'the helper waits while the app is there');
    quit(pid);
    await waitFor(() => version() == '2.0.0', what: '2.0.0 to be swapped in');
    await Future<void>.delayed(const Duration(seconds: 2));
    expect(Directory(staged).existsSync(), isFalse);
    expect(Directory(p.join(t.path, 'apps')).listSync().map((e) => p.basename(e.path)), ['ZestSSH'], reason: 'no old copy left');
    expect(starts().where((s) => s.$2 == '2.0.0'), isEmpty, reason: 'nothing opened');
    expect(File(noted!.logPath).readAsStringSync(), contains('Updated: ZestSSH stays closed'));

    final next = background('2.0.0', 1);
    addTearDown(next.dispose);
    await next.start();
    expect(next.state.value, isA<BackgroundIdle>());
  }, skip: !on, timeout: const Timeout(Duration(minutes: 3)));

  test('2. put off where ZestSSH runs from the folder again: nothing changed, ready again next start', () async {
    final first = await startStandIn();
    final second = await startStandIn();
    final bg = background('2.0.0', first);
    addTearDown(bg.dispose);
    await bg.start();
    await bg.found(release('3.0.0'));
    expect(await until(bg, (s) => s is BackgroundReady || s is BackgroundFailed), isA<BackgroundReady>());
    PreparedUpdate? noted;
    expect(await bg.applyAtQuit(note: (prepared) async => noted = prepared), isTrue);
    quit(first);
    await waitFor(() => File(updateSkippedMarkerFor(noted!.logPath)).existsSync(), what: 'the helper to put it off');
    expect(version(), '2.0.0');
    expect(running(second), isTrue);
    expect(File(noted!.logPath).readAsStringSync(), contains('ZestSSH is open again: nothing was changed.'));
    quit(second);
    await waitFor(() => !running(second), what: 'the second stand-in to quit');

    final next = background('2.0.0', 1);
    addTearDown(next.dispose);
    await next.start();
    expect(await until(next, (s) => s is BackgroundReady || s is BackgroundFailed), isA<BackgroundReady>());
  }, skip: !on, timeout: const Timeout(Duration(minutes: 3)));
}
