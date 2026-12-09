// The Windows runner's screen_texture_marks.cpp (what Dart tells the engine a
// screen's frame is ready through), built with the C++ compiler of the PC's
// Visual Studio beside a harness of its own (screen_texture_marks_harness.cpp)
// that plays the engine, and run. The runner's texture plugin hands Dart this
// file's token and function, never the engine's registrar: the wiring is read
// too.
// Skipped where no Visual Studio with the C++ tools is installed.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

const _vswhere = r'C:\Program Files (x86)\Microsoft Visual Studio\Installer\vswhere.exe';

void main() {
  test('the texture plugin hands Dart its token and the runner\'s mark, not the engine\'s registrar and function',
      () {
    final plugin = File('windows/runner/screen_texture.cpp').readAsStringSync();
    expect(plugin, contains('{EncodableValue("registrar"), EncodableValue(token_)}'));
    expect(plugin, contains('&screen_texture_marks::Mark'));
    expect(plugin, contains('screen_texture_marks::Close(token_)'));
    expect(plugin, contains('screen_texture_marks::Allow(token_, id, true)'));
    expect(plugin, contains('screen_texture_marks::Allow(token_, *id, false)'));
    // The token goes before the texture is unregistered.
    expect(plugin.indexOf('screen_texture_marks::Allow(token_, *id, false)'),
        lessThan(plugin.indexOf('FlutterDesktopTextureRegistrarUnregisterExternalTexture(')));
    expect(plugin, isNot(contains('reinterpret_cast<intptr_t>(textures_)')));
    expect(plugin, isNot(contains('&FlutterDesktopTextureRegistrarMarkExternalTextureFrameAvailable')));
    expect(File('windows/runner/CMakeLists.txt').readAsStringSync(), contains('"screen_texture_marks.cpp"'));
    // What Dart calls: a bool function of a pointer and a 64-bit number.
    expect(File('lib/features/screens/view/screen_texture.dart').readAsStringSync(),
        contains('typedef _MarkC = Bool Function(Pointer<Void> registrar, Int64 texture);'));
    expect(File('windows/runner/screen_texture_marks.h').readAsStringSync(),
        contains('bool Mark(void* token, int64_t texture);'));
  });

  test(
    'a frame is marked only through an open token, for a texture registered through it; none after its engine went',
    () async {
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
      final dir = await Directory.systemTemp.createTemp('zest_texture_marks_');
      addTearDown(() => dir.delete(recursive: true));
      final runner = p.absolute('windows', 'runner');
      final build = File(p.join(dir.path, 'build.cmd'))
        ..writeAsStringSync(
          [
            '@echo off',
            'call "$vcvars" >nul',
            'cd /d "${dir.path}"',
            'cl /nologo /EHsc /std:c++17 /W4 /WX /DNOMINMAX /DUNICODE /D_UNICODE /I "$runner" '
                '"${p.absolute('test', 'windows_runner', 'screen_texture_marks_harness.cpp')}" '
                '"${p.join(runner, 'screen_texture_marks.cpp')}" /Fe:harness.exe',
          ].join('\r\n'),
        );
      final built = await Process.run('cmd.exe', ['/d', '/c', build.path]);
      expect(built.exitCode, 0, reason: '${built.stdout}${built.stderr}');

      final run = await Process.run(p.join(dir.path, 'harness.exe'), const []).timeout(const Duration(minutes: 2));
      final said = '${run.stdout}';
      expect(run.exitCode, 0, reason: said);
      expect(said, isNot(contains('FAILED')));
      for (final line in const [
        'ok: the token is not the engine\'s registrar',
        'ok: an unregistered texture: not marked',
        'ok: after the engine stopped: not marked',
        'ok: nothing reached the engine that is gone',
        'ok: a token is not reused',
        'ok: marks racing the close: none reached the engine that is gone',
        'all hold',
      ]) {
        expect(said, contains(line));
      }
    },
    skip: !Platform.isWindows,
    timeout: const Timeout(Duration(minutes: 4)),
  );
}
