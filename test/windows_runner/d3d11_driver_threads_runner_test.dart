// The Windows runner's d3d11_driver_threads.cpp (Direct3D 11 devices of the
// engine on AMD and Intel cards made without the driver's worker threads, plus
// opt-in WARP software graphics fallback and actual created-device diagnostics), built
// with the C++ compiler of the PC's Visual Studio beside a harness of its own
// (d3d11_driver_threads_harness.cpp) and a stand-in engine DLL
// (d3d11_driver_threads_engine.cpp) that finds D3D11CreateDevice as ANGLE
// does, and run. The wiring in main.cpp is read too.
// Skipped where no Visual Studio with the C++ tools is installed.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

const _vswhere = r'C:\Program Files (x86)\Microsoft Visual Studio\Installer\vswhere.exe';

void main() {
  test('main.cpp resolves startup graphics mode and installs the hook before the first engine', () {
    final main = File('windows/runner/main.cpp').readAsStringSync();
    expect(main, contains('d3d11_driver_threads::ResolveStartupMode(command_line_arguments)'));
    expect(main, contains('d3d11_driver_threads::Install(L"flutter_windows.dll",'));
    expect(main, contains('d3d11_driver_threads::Cards::amdAndIntel,'));
    expect(main, contains('graphics_mode)'));
    expect(
      main.indexOf('d3d11_driver_threads::Install'),
      lessThan(main.indexOf('FlutterWindow window(project);')),
    );
    expect(File('windows/runner/CMakeLists.txt').readAsStringSync(), contains('"d3d11_driver_threads.cpp"'));
  });

  test(
    'D3D11 hook applies AMD/Intel flag, WARP rewrite, startup recovery, and actual device diagnostics',
    () async {
      if (!Platform.isWindows) {
        markTestSkipped('Windows only');
        return;
      }
      final found = await Process.run(_vswhere, [
        '-latest',
        '-products',
        '*',
        '-requires',
        'Microsoft.VisualStudio.Component.VC.Tools.x86.x64',
        '-property',
        'installationPath',
      ]);
      final install = '${found.stdout}'.trim();
      final vcvars = p.join(install, 'VC', 'Auxiliary', 'Build', 'vcvars64.bat');
      if (install.isEmpty || !File(vcvars).existsSync()) {
        markTestSkipped('No Visual Studio with the C++ tools on this PC');
        return;
      }
      final dir = await Directory.systemTemp.createTemp('zest_d3d11_threads_');
      addTearDown(() => dir.delete(recursive: true));
      final runner = p.absolute('windows', 'runner');
      final tests = p.absolute('test', 'windows_runner');
      final build = File(p.join(dir.path, 'build.cmd'))
        ..writeAsStringSync(
          [
            '@echo off',
            'call "$vcvars" >nul',
            'cd /d "${dir.path}"',
            'cl /nologo /EHsc /std:c++17 /W4 /WX /DNOMINMAX /DUNICODE /D_UNICODE /LD '
                '"${p.join(tests, 'd3d11_driver_threads_engine.cpp')}" /Fe:engine.dll || exit /b 1',
            'cl /nologo /EHsc /std:c++17 /W4 /WX /DNOMINMAX /DUNICODE /D_UNICODE /I "$runner" '
                '"${p.join(tests, 'd3d11_driver_threads_harness.cpp')}" '
                '"${p.join(runner, 'd3d11_driver_threads.cpp')}" /Fe:harness.exe',
          ].join('\r\n'),
        );
      final built = await Process.run('cmd.exe', ['/d', '/c', build.path]);
      expect(built.exitCode, 0, reason: '${built.stdout}${built.stderr}');

      final run = await Process.run(p.join(dir.path, 'harness.exe'), const [], workingDirectory: dir.path)
          .timeout(const Duration(minutes: 2));
      final said = '${run.stdout}';
      expect(run.exitCode, 0, reason: said);
      expect(said, isNot(contains('FAILED')));
      for (final line in const [
        'ok: an AMD card: the flag added, the rest kept',
        'ok: an Intel card: the flag added, the rest kept',
        'ok: an NVIDIA card: as asked',
        'ok: startup mode: default is hardware',
        'ok: startup mode: --software-graphics enables WARP without writing marker',
        'ok: startup mode: marker file selects software',
        'ok: startup mode: --hardware-graphics forces hardware and removes marker',
        'ok: a module not loaded: not installed',
        'ok: before: a WARP device as asked',
        'ok: installed in the engine',
        'ok: Cards::amdAndIntel: a WARP device as asked',
        'ok: failed device creation is not counted',
        'ok: Cards::amdAndIntel: a hardware device on an NVIDIA card as asked',
        'ok: Cards::amdAndIntel: devices made through the wrapper, none changed',
        'ok: Cards::all: the WARP device made without driver threads',
        'ok: Cards::all: one device changed',
        'ok: diagnostics record actual vendor and GetCreationFlags() on succeeded WARP device',
        'ok: Mode::software rewrites explicit adapter to D3D_DRIVER_TYPE_WARP with null adapter',
        'ok: switching back to Mode::hardware restores non-WARP device creation',
        'ok: any other name: what kernel32 has',
        'ok: a name not there: none',
        'all held',
      ]) {
        expect(said, contains(line));
      }
    },
    timeout: const Timeout(Duration(minutes: 4)),
  );
}
