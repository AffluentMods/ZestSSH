// A local host's program on this device (4.2): where it is found, what it is
// given, what is said when it cannot start, and what a device has agreed to
// run.
import 'dart:convert';
import 'dart:ffi' show DynamicLibrary;
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/core/errors/error_codes.dart';
import 'package:zestssh/features/hosts/local_program.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/services/local_program_failure.dart';
import 'package:zestssh/services/local_shell_service.dart';

void main() {
  final en = lookupAppLocalizations(const Locale('en'));

  group('the shell of a local terminal on macOS and Linux', () {
    final files = {'/bin/sh', '/bin/bash', '/bin/zsh', '/usr/bin/fish'};
    String shell(Map<String, String> env, {bool macos = false, Set<String>? has}) =>
        unixLoginShell(env, macos: macos, exists: (has ?? files).contains);

    test('is the one SHELL names, where that is a file', () {
      expect(shell({'SHELL': '/usr/bin/fish'}), '/usr/bin/fish');
      expect(shell({'SHELL': '/bin/zsh'}, macos: true), '/bin/zsh');
    });

    test('is the usual one of the system where SHELL names a shell that is gone, or nothing', () {
      expect(shell({'SHELL': '/usr/local/bin/xonsh'}), '/bin/bash');
      expect(shell({'SHELL': '/usr/local/bin/xonsh'}, macos: true), '/bin/zsh');
      expect(shell({'SHELL': ''}), '/bin/bash');
      expect(shell(const {}), '/bin/bash');
    });

    test('is /bin/sh where the usual one is not there either', () {
      expect(shell({'SHELL': '/bin/bash'}, has: {'/bin/sh'}), '/bin/sh');
      expect(shell(const {}, has: {'/bin/sh', '/bin/ash'}), '/bin/sh');
    });
  });

  group('where a program is', () {
    const env = {
      'Path': r'C:\Windows\System32;.;;relative\bin;C:\Tools\;D:\Python312',
      'PATHEXT': '.COM;.EXE;.BAT;.CMD',
      'USERPROFILE': r'C:\Users\alex',
    };
    final files = {
      r'C:\Windows\System32\cmd.exe',
      r'C:\Tools\tool.cmd',
      r'D:\Python312\python.exe',
      r'C:\Users\alex\bin\mine.exe',
      r'.\cmd.exe',
      r'cmd.exe',
      r'relative\bin\evil.exe',
    };
    String? find(String name) => resolveLocalProgram(name, env, exists: files.contains, windows: true);

    test('a bare name is found in the folders of the PATH, with the endings Windows tries', () {
      expect(find('cmd'), r'C:\Windows\System32\cmd.exe');
      expect(find('cmd.exe'), r'C:\Windows\System32\cmd.exe');
      expect(find('python'), r'D:\Python312\python.exe');
      expect(find('tool'), r'C:\Tools\tool.cmd', reason: 'a folder of the PATH that ends in a slash');
      expect(find('nothing-such'), isNull);
      expect(find('  '), isNull);
    });

    test('never in the current folder, nor in a folder of the PATH that is no full path', () {
      // cmd.exe stands in the current folder too: the one of System32 is taken.
      expect(find('cmd'), r'C:\Windows\System32\cmd.exe');
      expect(find('evil'), isNull, reason: r'relative\bin is on the PATH, and is not searched');
      expect(resolveLocalProgram('cmd', const {'PATH': '.'}, exists: files.contains, windows: true), isNull);
    });

    test('a full path is that file; a path from the current folder is refused; ~ is the home folder', () {
      expect(find(r'D:\Python312\python.exe'), r'D:\Python312\python.exe');
      expect(find(r'D:\Python312\python'), r'D:\Python312\python.exe');
      expect(find(r'D:\Nowhere\python.exe'), isNull);
      expect(find(r'.\cmd.exe'), isNull);
      expect(find(r'relative\bin\evil.exe'), isNull);
      expect(find(r'~\bin\mine.exe'), r'C:\Users\alex\bin\mine.exe');
    });

    test('a dot in a name is an ending only where PATHEXT has it: python3.12 is python3.12.exe', () {
      final there = {r'D:\Python312\python3.12.exe', r'D:\Python312\python3.12', r'C:\Tools\tool.py'};
      String? at(String name, {String pathExt = '.COM;.EXE;.BAT;.CMD'}) => resolveLocalProgram(
          name, {'PATH': r'D:\Python312;C:\Tools', 'PATHEXT': pathExt},
          exists: there.contains, windows: true);
      expect(at('python3.12'), r'D:\Python312\python3.12.exe',
          reason: 'not the file with no ending, which Windows does not start');
      expect(at('python3.12.exe'), r'D:\Python312\python3.12.exe');
      expect(at('tool.py'), isNull, reason: '.py is not in this PATHEXT');
      expect(at('tool.py', pathExt: '.EXE;.PY'), r'C:\Tools\tool.py');
      expect(at('tool', pathExt: '.EXE;.PY'), r'C:\Tools\tool.py');
      expect(at('python3.12', pathExt: ''), r'D:\Python312\python3.12.exe', reason: 'an empty PATHEXT is the default');
    });

    test('on a Mac and on Linux: the PATH with colons, no endings added', () {
      const posix = {'PATH': '/usr/local/bin:.:/usr/bin', 'HOME': '/home/alex'};
      final there = {'/usr/bin/bash', '/usr/local/bin/python3', '/home/alex/bin/tool', './bash'};
      String? at(String name) => resolveLocalProgram(name, posix, exists: there.contains, windows: false);
      expect(at('bash'), '/usr/bin/bash');
      expect(at('python3'), '/usr/local/bin/python3');
      expect(at('python'), isNull);
      expect(at('~/bin/tool'), '/home/alex/bin/tool');
      expect(at('./bash'), isNull);
      expect(expandLocalHome('~', posix), '/home/alex');
      expect(expandLocalHome('/srv/app', posix), '/srv/app');
      expect(expandLocalHome('~other/x', posix), '~other/x');
    });
  });

  test('the variables a program starts with: valid names, no control character in a value', () {
    expect(localEnvironment(''), isEmpty);
    expect(localEnvironment('not json'), isEmpty);
    expect(localEnvironment('[1]'), isEmpty);
    expect(
      localEnvironment('{"PORT":8080,"NAME":"a b","1BAD":"x","WITH SPACE":"x","EVIL":"a\\nb"}'),
      {'PORT': '8080', 'NAME': 'a b'},
    );
  });

  group('what cannot start says why, with its code', () {
    test('each kind', () {
      addTearDown(() => debugLocalProgramSystem = null);
      debugLocalProgramSystem = 'macos';
      expect(
        localProgramFailureText(en, const LocalProgramFailure(LocalProgramFailureKind.notFound, program: 'pwsh')),
        allOf(contains('pwsh was not found on this device'), endsWith('(ZS-1009)')),
      );
      expect(
        localProgramFailureText(en, const LocalProgramFailure(LocalProgramFailureKind.folderMissing, folder: r'C:\work')),
        allOf(contains(r'C:\work'), endsWith('(ZS-1010)')),
      );
      expect(
        localProgramFailureText(
            en, const LocalProgramFailure(LocalProgramFailureKind.otherSystem, systems: {'linux', 'windows'})),
        allOf(contains('for Windows, Linux'), contains('(macOS)'), endsWith('(ZS-1011)')),
      );
      expect(
        localProgramFailureText(en, const LocalProgramFailure(LocalProgramFailureKind.noneHere)),
        allOf(contains('iPhone or iPad'), endsWith('(ZS-1011)')),
      );
      expect(
        localProgramFailureText(en, const LocalProgramFailure(LocalProgramFailureKind.batchFile, program: 'build')),
        allOf(contains('build is a batch file'), endsWith('(ZS-1012)')),
      );
    });

    test('the codes are on the list, and the failure names its kind and nothing of the host', () {
      for (final code in [
        ErrorCodes.localProgramNotFound,
        ErrorCodes.localProgramFolderMissing,
        ErrorCodes.localProgramNotForThisDevice,
        ErrorCodes.localProgramBatchFile,
      ]) {
        expect(ErrorCodes.all, contains(code));
        expect(code.since, '4.2');
      }
      const failure = LocalProgramFailure(LocalProgramFailureKind.notFound, program: r'C:\secret\tool.exe');
      expect('$failure', 'LocalProgramFailure: notFound');
      expect(failure.typeName, 'LocalProgramFailure');
    });
  });

  group('starting', () {
    test('a host for another system does not start here', () async {
      addTearDown(() => debugLocalProgramSystem = null);
      debugLocalProgramSystem = 'linux';
      final shell = LocalShellService(program: const LocalProgram(program: 'cmd', runsOn: {'windows'}));
      await expectLater(
        shell.connect(),
        throwsA(isA<LocalProgramFailure>()
            .having((e) => e.kind, 'kind', LocalProgramFailureKind.otherSystem)
            .having((e) => e.systems, 'systems', {'windows'})),
      );
    });

    test('a program that is not here, and a folder that is not, are said before anything starts', () async {
      await expectLater(
        LocalShellService(program: const LocalProgram(program: 'zz-no-such-program-zz')).connect(),
        throwsA(isA<LocalProgramFailure>()
            .having((e) => e.kind, 'kind', LocalProgramFailureKind.notFound)
            .having((e) => e.program, 'program', 'zz-no-such-program-zz')),
      );
      final here = Platform.isWindows ? 'cmd' : 'sh';
      final nowhere = '${Directory.systemTemp.path}${Platform.pathSeparator}zz-no-such-folder-zz';
      await expectLater(
        LocalShellService(program: LocalProgram(program: here, startIn: nowhere)).connect(),
        throwsA(isA<LocalProgramFailure>()
            .having((e) => e.kind, 'kind', LocalProgramFailureKind.folderMissing)
            .having((e) => e.folder, 'folder', nowhere)),
      );
    }, skip: !(Platform.isWindows || Platform.isMacOS || Platform.isLinux));

    test('a batch file is not started on Windows: cmd would read its arguments again as commands', () async {
      final dir = await Directory.systemTemp.createTemp('zest-bat-');
      addTearDown(() => dir.delete(recursive: true));
      for (final name in ['run.cmd', 'Build.BAT']) {
        final file = File('${dir.path}\\$name')..writeAsStringSync('@echo %1\r\n');
        await expectLater(
          LocalShellService(program: LocalProgram(program: file.path, arguments: '"a & calc"')).connect(),
          throwsA(isA<LocalProgramFailure>()
              .having((e) => e.kind, 'kind', LocalProgramFailureKind.batchFile)
              .having((e) => e.program, 'program', file.path)),
          reason: name,
        );
      }
      // Named without its ending, it is found by PATHEXT and refused the same.
      await expectLater(
        LocalShellService(program: LocalProgram(program: '${dir.path}\\run')).connect(),
        throwsA(isA<LocalProgramFailure>().having((e) => e.kind, 'kind', LocalProgramFailureKind.batchFile)),
      );
      expect(isWindowsBatchFile(r'C:\x\tool.exe'), isFalse);
      expect(isWindowsBatchFile(r'C:\x\tool.Cmd'), isTrue);
    }, skip: !Platform.isWindows);
  });

  group('on Windows, through the PTY', () {
    // The plugin's native library is built with the app (flutter build
    // windows); a test run has none of its own. Loaded here by its full path,
    // Windows gives the plugin the same module when it asks by name.
    final built = [
      for (final mode in ['Debug', 'Profile', 'Release'])
        File('build${Platform.pathSeparator}windows${Platform.pathSeparator}x64${Platform.pathSeparator}runner'
            '${Platform.pathSeparator}$mode${Platform.pathSeparator}flutter_pty.dll'),
    ].where((f) => Platform.isWindows && f.existsSync()).firstOrNull;
    // A build older than the plugin's own code tests the plugin as it was, not as it is: nothing
    // rebuilds the library when packages/flutter_pty changes, and a test run builds no native code.
    // (A copy built on 20 Nov, before the Windows argument quoting of 22 Nov, failed here for that
    // alone.) Such a build is not used, and the skip says why.
    final pluginChanged = [
      for (final dir in ['src', 'windows'])
        if (Directory('packages${Platform.pathSeparator}flutter_pty${Platform.pathSeparator}$dir').existsSync())
          for (final f in Directory('packages${Platform.pathSeparator}flutter_pty${Platform.pathSeparator}$dir')
              .listSync(recursive: true)
              .whereType<File>())
            f.lastModifiedSync(),
    ].fold<DateTime?>(null, (a, b) => a == null || b.isAfter(a) ? b : a);
    final stale = built != null && pluginChanged != null && built.lastModifiedSync().isBefore(pluginChanged);
    // Dart itself, from the SDK the test runs with: its main reads its
    // arguments as every Windows program does (CommandLineToArgvW). The test
    // runs in bin\cache\artifacts\engine\windows-x64\flutter_tester.exe.
    final cache = File(Platform.resolvedExecutable).parent.parent.parent.parent;
    final sdkDart = File('${cache.path}\\dart-sdk\\bin\\dart.exe');

    test('a program gets its arguments whole and as typed, never its own path again, and a path with spaces and '
        'text beyond ASCII come through', () async {
      DynamicLibrary.open(built!.absolute.path);
      final dir = await Directory.systemTemp.createTemp('zest-pty-');
      addTearDown(() async {
        try {
          await dir.delete(recursive: true);
        } catch (_) {/* The child may hold its folder a moment longer. */}
      });
      // A folder with a space and a letter beyond ASCII, reaching the SDK's
      // own folder (a junction, which needs no administrator), so that the
      // program's path has both.
      final sdk = sdkDart.parent.parent.path;
      final link = '${dir.path}\\My Tools \u00e9';
      final made = await Process.run('cmd', ['/c', 'mklink', '/J', link, sdk]);
      expect(made.exitCode, 0, reason: '${made.stdout}${made.stderr}');
      final script = File('${dir.path}\\args.dart')
        ..writeAsStringSync("import 'dart:convert';\n"
            "void main(List<String> args) => print('ARGS:' + jsonEncode([for (final a in args) a.codeUnits]) + ':END');\n");
      final program = '$link\\bin\\dart.exe';
      // Each as the host form takes it, and what the program must get.
      final cases = <String, List<String>>{
        '"${script.path}" plain "two words" "say \\"hi\\"" "a & calc" \'C:\\dir\\\' "" caf\u00e9 \u65e5\u672c': [
          'plain',
          'two words',
          'say "hi"',
          'a & calc',
          r'C:\dir\',
          '',
          'caf\u00e9',
          '\u65e5\u672c',
        ],
      };
      for (final MapEntry(key: arguments, value: wanted) in cases.entries) {
        final shell = LocalShellService(program: LocalProgram(program: program, arguments: arguments))
          ..resize(1000, 50);
        final out = StringBuffer();
        shell.stdout.listen((data) => out.write(String.fromCharCodes(data)));
        await shell.connect();
        final deadline = DateTime.now().add(const Duration(seconds: 60));
        while (!out.toString().contains(':END') && DateTime.now().isBefore(deadline)) {
          await Future<void>.delayed(const Duration(milliseconds: 100));
        }
        await shell.disconnect();
        final text = out.toString().replaceAll(RegExp(r'\x1b\[[0-9;?]*[A-Za-z]'), '').replaceAll(RegExp(r'[\r\n]'), '');
        final found = RegExp(r'ARGS:(.*?):END').firstMatch(text);
        expect(found, isNotNull, reason: 'what the program printed: $text');
        final got = [for (final a in jsonDecode(found!.group(1)!) as List) String.fromCharCodes((a as List).cast<int>())];
        expect(got, wanted);
      }
    }, skip: built == null
        ? 'no flutter_pty.dll built yet (flutter build windows --debug), or not Windows'
        : stale
            ? '${built.path} is older than packages/flutter_pty: build it again (flutter build windows --debug)'
            : false,
        timeout: const Timeout(Duration(minutes: 3)));
  });

  test('what a device agreed to run: one fingerprint a host, this device only', () async {
    SharedPreferences.setMockInitialValues(const {});
    final prefs = await SharedPreferences.getInstance();
    final trust = LocalProgramTrust(prefs);
    const tool = LocalProgram(program: 'python', arguments: 'app.py');
    final print = const LocalHostRun(program: tool).fingerprint;
    expect(trust.agreed('h1', print), isFalse);
    await trust.agree('h1', print);
    expect(trust.agreed('h1', print), isTrue);
    expect(LocalProgramTrust(prefs).agreed('h1', print), isTrue, reason: 'kept');
    expect(trust.agreed('h2', print), isFalse, reason: 'another host asks for itself');
    expect(trust.agreed('h1', LocalHostRun(program: tool.copyWith(arguments: 'other.py')).fingerprint), isFalse,
        reason: 'changed since: asked again');
    await trust.forget('h1');
    expect(trust.agreed('h1', print), isFalse);
    await prefs.setString(LocalProgramTrust.key, 'not json');
    expect(trust.agreed('h1', print), isFalse, reason: 'a damaged value agrees to nothing');
  });
}
