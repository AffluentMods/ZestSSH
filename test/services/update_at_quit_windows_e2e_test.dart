@Tags(['e2e'])
library;

import 'dart:convert';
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

/// Updates installed as the app quits, for real on Windows: three setups of a
/// stand-in built from installer/zestssh_setup.iss itself (its [Code] as it
/// is: /FROMAPP, /ONQUIT, /RELAUNCH), with another name, AppId, program
/// (zsstandin.exe) and folder, and no [Icons] or [Registry] (no link, no
/// shortcut, nothing of ZestSSH's own). It installs into a folder of its own
/// in the temporary folder, is uninstalled at the end, and never touches an
/// installed ZestSSH. Runs only with ZEST_UPDATER_E2E=1 (Inno Setup 6 and
/// the Dart SDK on the PATH or where they install by default).
///
/// 1. 1.0.0 to 2.0.0 at quit: the stand-in runs, the background update gets
///    2.0.0 ready, the app "quits" (the setup started with /ONQUIT waits for
///    it), 2.0.0 is installed and nothing is opened.
/// 2. 2.0.0 to 3.0.0 put off: two stand-ins run, the first quits; the setup
///    finds the second and installs nothing, leaving setup.log.skipped; the
///    next start has it ready again.
/// 3. Restart to update with that prepared file: /RELAUNCH, the setup waits
///    for the stand-in to quit, installs 3.0.0 and opens it again.
void main() {
  final on = Platform.isWindows && Platform.environment['ZEST_UPDATER_E2E'] == '1';

  late Directory t;
  late Directory inst;
  late String iscc;
  final setups = <String, File>{};

  String standInSource() => r'''
import 'dart:ffi';
import 'dart:io';

// Holds the stand-in's mutex for as long as it runs, as every ZestSSH holds
// Local\ZestSSH.SingleInstance (windows/runner/single_instance.cpp); stays
// until "quit-<its pid>" is beside its folder (two minutes at most), and
// notes each start in starts.log there, with the version installed.
Future<void> main() async {
  final k32 = DynamicLibrary.open('kernel32.dll');
  final localAlloc = k32.lookupFunction<Pointer<Uint16> Function(Uint32, IntPtr), Pointer<Uint16> Function(int, int)>('LocalAlloc');
  final createMutex = k32.lookupFunction<IntPtr Function(Pointer<Void>, Int32, Pointer<Uint16>),
      int Function(Pointer<Void>, int, Pointer<Uint16>)>('CreateMutexW');
  const name = 'Local\\ZestUpdaterStandIn.SingleInstance';
  final wide = localAlloc(0x40, (name.length + 1) * 2);
  for (var i = 0; i < name.length; i++) {
    wide[i] = name.codeUnitAt(i);
  }
  if (createMutex(nullptr, 0, wide) == 0) exit(3);
  final dir = File(Platform.resolvedExecutable).parent;
  final up = dir.parent.path;
  final version = File('${dir.path}\\data\\version.txt').readAsStringSync().trim();
  File('$up\\starts.log').writeAsStringSync('$pid $version\n', mode: FileMode.append, flush: true);
  final quit = File('$up\\quit-$pid');
  for (var i = 0; i < 1200 && !quit.existsSync(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
}
''';

  /// installer/zestssh_setup.iss for the stand-in [version], built from [build].
  String standInScript(String version, String build) {
    final src = File('installer/zestssh_setup.iss').readAsStringSync().replaceAll('\r\n', '\n');
    final installer = p.absolute('installer');
    var s = src;
    void swap(Pattern from, String to) {
      final n = from.allMatches(s).length;
      expect(n, 1, reason: 'one "$from" in the script');
      s = s.replaceFirst(from, to);
    }

    swap('#define MyAppName "ZestSSH"', '#define MyAppName "ZestUpdaterStandIn"');
    swap(RegExp(r'#define MyAppVersion "[^"]+"'), '#define MyAppVersion "$version"');
    swap('#define MyAppExeName "zestssh.exe"', '#define MyAppExeName "zsstandin.exe"');
    // The stand-in's own mutex: an installed ZestSSH that runs is never taken for it.
    swap('#define AppMutex "Local\\ZestSSH.SingleInstance"', '#define AppMutex "Local\\ZestUpdaterStandIn.SingleInstance"');
    // And its own name for the mutex held while files are replaced: a ZestSSH started meanwhile is not turned away.
    swap('#define SetupInstallingMutex "Local\\ZestSSH.Setup.Installing"',
        '#define SetupInstallingMutex "Local\\ZestUpdaterStandIn.Setup.Installing"');
    swap(RegExp(r'#define BuildDir "[^"]+"'), '#define BuildDir "$build"');
    swap('#define RuntimeDir AddBackslash(SourcePath) + BuildDir + "\\"', '#define RuntimeDir BuildDir + "\\"');
    swap('AppId={{F47AC10B-58CC-4372-A567-0E02B2C3D479}', 'AppId={{0E2E5A1D-7C1B-4B8E-9C3A-5E2D1F0A9B11}');
    swap('OutputDir=..\\dist', 'OutputDir=${p.join(t.path, 'out')}');
    swap('SetupIconFile=..\\assets\\app_icon.ico', 'SetupIconFile=${p.normalize(p.join(installer, '..', 'assets', 'app_icon.ico'))}');
    swap('WizardImageFile=images\\wizard_image.bmp', 'WizardImageFile=${p.join(installer, 'images', 'wizard_image.bmp')}');
    swap('WizardSmallImageFile=images\\wizard_small_image.bmp', 'WizardSmallImageFile=${p.join(installer, 'images', 'wizard_small_image.bmp')}');
    swap('LicenseFile=eula.txt', 'LicenseFile=${p.join(installer, 'eula.txt')}');
    // No shortcut and no registry entry of the app's: [Icons] and [Registry] go.
    final icons = s.indexOf('[Icons]\n');
    final run = s.indexOf('[Run]\n');
    expect(icons, greaterThan(0));
    expect(run, greaterThan(icons));
    s = s.substring(0, icons) + s.substring(run);
    expect(s, isNot(contains('Root: HKCU')));
    expect(s, contains('function InstallAtQuitMayGoOn(): Boolean;'), reason: 'the [Code] under test is there as it is');
    return s;
  }

  Future<ProcessResult> run(String exe, List<String> args) => Process.run(exe, args, runInShell: false);

  Future<String> version() async => File(p.join(inst.path, 'data', 'version.txt')).readAsStringSync().trim();

  List<(int, String)> starts() {
    final f = File(p.join(t.path, 'starts.log'));
    if (!f.existsSync()) return const [];
    return [
      for (final l in f.readAsLinesSync().where((l) => l.trim().isNotEmpty))
        (int.parse(l.split(' ').first), l.split(' ').last),
    ];
  }

  Future<int> startStandIn() async {
    final before = starts().length;
    await Process.start(p.join(inst.path, 'zsstandin.exe'), const [], mode: ProcessStartMode.detached);
    for (var i = 0; i < 100 && starts().length == before; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    return starts().last.$1;
  }

  void quit(int pid) => File(p.join(t.path, 'quit-$pid')).writeAsStringSync('quit');

  Future<bool> running(int pid) async {
    final r = await run('tasklist', ['/FI', 'PID eq $pid', '/NH']);
    return '${r.stdout}'.toLowerCase().contains('zsstandin.exe');
  }

  Future<List<int>> standInsRunning() async {
    final r = await run('tasklist', ['/FI', 'IMAGENAME eq zsstandin.exe', '/NH', '/FO', 'CSV']);
    return [
      for (final l in LineSplitter.split('${r.stdout}'))
        if (l.toLowerCase().contains('zsstandin.exe')) int.parse(l.split(',')[1].replaceAll('"', '')),
    ];
  }

  Future<void> waitFor(Future<bool> Function() done, {Duration limit = const Duration(seconds: 120), String? what}) async {
    final until = DateTime.now().add(limit);
    while (DateTime.now().isBefore(until)) {
      if (await done()) return;
      await Future<void>.delayed(const Duration(milliseconds: 250));
    }
    fail('waited ${limit.inSeconds} s for ${what ?? 'it'}');
  }

  UpdateInfo release(String v) {
    final bytes = setups[v]!.readAsBytesSync();
    return UpdateInfo(
      version: v,
      downloadUrl: 'https://zestssh.com/download',
      package: UpdatePackage(
        url: Uri.parse('https://zestssh.com/downloads/ZestSSH-$v-Setup.exe'),
        sha256: crypto.sha256.convert(bytes).toString(),
        size: bytes.length,
      ),
    );
  }

  /// The site: the stand-in's setup for each version.
  http.Client site() => MockClient((r) async {
        final v = RegExp(r'ZestSSH-(.+)-Setup\.exe').firstMatch(r.url.path)?.group(1);
        final f = setups[v];
        if (f == null) return http.Response('', 404);
        return http.Response.bytes(f.readAsBytesSync(), 200);
      });

  BackgroundUpdater background(String running, int pid) => BackgroundUpdater(
        root: () async => Directory(p.join(t.path, 'updates')),
        makeUpdater: (root) => AppUpdater(
          tempRoot: root,
          clientFactory: site,
          platform: UpdatePlatform.windows,
          executable: p.join(inst.path, 'zsstandin.exe'),
          pid: pid,
        ),
        running: () async => (version: running, build: null),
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
    t = await Directory.systemTemp.createTemp('zest-update-at-quit-e2e-');
    inst = Directory(p.join(t.path, 'inst'));
    final local = Platform.environment['LOCALAPPDATA'] ?? '';
    iscc = [
      Platform.environment['ISCC'] ?? '',
      p.join(local, 'Programs', 'Inno Setup 6', 'ISCC.exe'),
      r'C:\Program Files (x86)\Inno Setup 6\ISCC.exe',
      r'C:\Program Files\Inno Setup 6\ISCC.exe',
    ].firstWhere((c) => c.isNotEmpty && File(c).existsSync(), orElse: () => fail('Inno Setup 6 (ISCC.exe) is not installed'));

    // The stand-in program, once.
    final src = Directory(p.join(t.path, 'src'))..createSync();
    File(p.join(src.path, 'standin.dart')).writeAsStringSync(standInSource());
    final exe = p.join(t.path, 'zsstandin.exe');
    final dart = p.join(Platform.environment['FLUTTER_ROOT'] ?? '', 'bin', 'cache', 'dart-sdk', 'bin', 'dart.exe');
    final compiled = await Process.run(File(dart).existsSync() ? dart : 'dart', ['compile', 'exe', p.join(src.path, 'standin.dart'), '-o', exe],
        runInShell: !File(dart).existsSync());
    expect(compiled.exitCode, 0, reason: '${compiled.stdout}${compiled.stderr}');

    for (final v in ['1.0.0', '2.0.0', '3.0.0']) {
      final build = Directory(p.join(t.path, 'build', v))..createSync(recursive: true);
      File(exe).copySync(p.join(build.path, 'zsstandin.exe'));
      // The script refuses a build without the Visual C++ runtime beside it:
      // the stand-in needs none, so these are placeholders.
      for (final dll in ['msvcp140.dll', 'vcruntime140.dll', 'vcruntime140_1.dll']) {
        File(p.join(build.path, dll)).writeAsStringSync('placeholder');
      }
      Directory(p.join(build.path, 'data')).createSync();
      File(p.join(build.path, 'data', 'version.txt')).writeAsStringSync(v);
      final script = File(p.join(t.path, 'standin-$v.iss'))..writeAsStringSync(standInScript(v, build.path));
      final r = await run(iscc, ['/Q', '/F' 'ZestSSH-$v-Setup', script.path]);
      expect(r.exitCode, 0, reason: '${r.stdout}${r.stderr}');
      setups[v] = File(p.join(t.path, 'out', 'ZestSSH-$v-Setup.exe'));
    }

    // 1.0.0, into a folder of its own, for this account only.
    final r = await run(setups['1.0.0']!.path,
        ['/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART', '/CURRENTUSER', '/DIR=${inst.path}', '/LOG=${p.join(t.path, 'install-1.log')}']);
    expect(r.exitCode, 0);
    expect(await version(), '1.0.0');
    expect(File(p.join(inst.path, 'unins000.exe')).existsSync(), isTrue);
  });

  tearDownAll(() async {
    if (!on) return;
    for (final pid in await standInsRunning()) {
      quit(pid);
    }
    await Future<void>.delayed(const Duration(seconds: 2));
    await run('taskkill', ['/F', '/IM', 'zsstandin.exe']);
    final uninstaller = File(p.join(inst.path, 'unins000.exe'));
    if (uninstaller.existsSync()) {
      await run(uninstaller.path, ['/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART']);
    }
    await Future<void>.delayed(const Duration(seconds: 2));
    if (Platform.environment['ZEST_UPDATER_E2E_KEEP'] == '1') return;
    try {
      await t.delete(recursive: true);
    } catch (_) {}
  });

  test('1. installed as the app quits: the setup waits for it, installs, and opens nothing', () async {
    final pid = await startStandIn();
    final bg = background('1.0.0', pid);
    addTearDown(bg.dispose);
    await bg.start();
    await bg.found(release('2.0.0'));
    final ready = await until(bg, (s) => s is BackgroundReady || s is BackgroundFailed);
    expect(ready, isA<BackgroundReady>(), reason: '$ready');
    expect((ready as BackgroundReady).atQuit, isTrue, reason: 'a copy for this account: no question from Windows');

    PreparedUpdate? noted;
    expect(await bg.applyAtQuit(note: (prepared) async => noted = prepared), isTrue);
    expect(noted!.arguments, contains('/ONQUIT=$pid'));
    expect(noted!.arguments, isNot(contains('/RELAUNCH')));
    // The setup waits while the app is still there.
    await Future<void>.delayed(const Duration(seconds: 3));
    expect(await version(), '1.0.0');
    expect(await running(pid), isTrue);

    final quitAt = DateTime.now();
    quit(pid);
    await waitFor(() async => await version() == '2.0.0', what: '2.0.0 to be installed');
    final took = DateTime.now().difference(quitAt);
    await waitFor(() async => File(noted!.logPath).readAsStringSync().contains('Log closed.'), what: 'the setup to end');
    await Future<void>.delayed(const Duration(seconds: 3));
    expect(starts().where((s) => s.$2 == '2.0.0'), isEmpty, reason: 'nothing opened after the install');
    expect(await standInsRunning(), isEmpty);
    expect(File(updateSkippedMarkerFor(noted!.logPath)).existsSync(), isFalse);
    expect(File(noted!.logPath).readAsStringSync(), contains('ZestSSH quit: the update is installed, and nothing is opened afterwards.'));
    // ignore: avoid_print
    print('Installed at quit in ${took.inMilliseconds} ms after the stand-in was told to quit.');

    // The next start: it went in, and everything of it is cleared away.
    final next = background('2.0.0', 1);
    addTearDown(next.dispose);
    await next.start();
    expect(next.state.value, isA<BackgroundIdle>());
    expect(File(p.join(t.path, 'updates', 'state.json')).existsSync(), isFalse);
  }, skip: !on, timeout: const Timeout(Duration(minutes: 5)));

  test('2. put off where ZestSSH is open again by then: nothing installed, nothing killed, ready again next start',
      () async {
    final first = await startStandIn();
    final second = await startStandIn();
    final bg = background('2.0.0', first);
    addTearDown(bg.dispose);
    await bg.start();
    await bg.found(release('3.0.0'));
    expect(await until(bg, (s) => s is BackgroundReady || s is BackgroundFailed), isA<BackgroundReady>());
    PreparedUpdate? noted;
    expect(await bg.applyAtQuit(note: (prepared) async => noted = prepared), isTrue);
    // ignore: avoid_print
    print('Running before the quit: ${await standInsRunning()} (first $first, second $second)');
    quit(first);
    for (var i = 0; i < 8; i++) {
      await Future<void>.delayed(const Duration(seconds: 1));
      // ignore: avoid_print
      print('  ${i + 1} s after: ${await standInsRunning()}');
    }
    try {
      await waitFor(() async => File(updateSkippedMarkerFor(noted!.logPath)).existsSync(), what: 'the setup to put it off');
    } on TestFailure {
      final log = File(noted!.logPath);
      fail('not put off. Version ${await version()}, stand-ins ${await standInsRunning()}, first $first, second $second. '
          'The setup log:\n${log.existsSync() ? log.readAsStringSync() : 'none'}');
    }
    await waitFor(() async => File(noted!.logPath).readAsStringSync().contains('Log closed.'), what: 'the setup to end');
    expect(await version(), '2.0.0');
    expect(await running(second), isTrue, reason: 'the one open again is never ended');
    expect(File(noted!.logPath).readAsStringSync(), contains('ZestSSH is open again: nothing is installed now.'));
    quit(second);
    await waitFor(() async => !await running(second), what: 'the second stand-in to quit');

    final next = background('2.0.0', 1);
    addTearDown(next.dispose);
    await next.start();
    final again = await until(next, (s) => s is BackgroundReady || s is BackgroundFailed);
    expect(again, isA<BackgroundReady>(), reason: 'put off, not failed');
  }, skip: !on, timeout: const Timeout(Duration(minutes: 5)));

  test('3. Restart to update with the prepared file: the setup installs it and opens the new version', () async {
    final pid = await startStandIn();
    final bg = background('2.0.0', pid);
    addTearDown(bg.dispose);
    await bg.start();
    final ready = await until(bg, (s) => s is BackgroundReady || s is BackgroundFailed);
    expect(ready, isA<BackgroundReady>());
    final prepared = bg.preparedFor(release('3.0.0'), UpdateThen.reopen)!;
    expect(prepared.arguments, contains('/RELAUNCH'));
    // As the dialog does: it returns once the setup is installing; then the app quits.
    await bg.updater!.launch(prepared);
    quit(pid);
    await waitFor(() async => await version() == '3.0.0', what: '3.0.0 to be installed');
    await waitFor(() async => starts().any((s) => s.$2 == '3.0.0'), what: 'the new version to be opened again');
    final reopened = starts().lastWhere((s) => s.$2 == '3.0.0').$1;
    expect(await running(reopened), isTrue);
    quit(reopened);
  }, skip: !on, timeout: const Timeout(Duration(minutes: 5)));
}
