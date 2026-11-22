// A local host's program on this device (4.2): where it is found, what it is
// given, what is said when it cannot start, and what a device has agreed to
// run.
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
    });

    test('the codes are on the list, and the failure names its kind and nothing of the host', () {
      for (final code in [
        ErrorCodes.localProgramNotFound,
        ErrorCodes.localProgramFolderMissing,
        ErrorCodes.localProgramNotForThisDevice,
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
  });

  test('what a device agreed to run: one fingerprint a host, this device only', () async {
    SharedPreferences.setMockInitialValues(const {});
    final prefs = await SharedPreferences.getInstance();
    final trust = LocalProgramTrust(prefs);
    const tool = LocalProgram(program: 'python', arguments: 'app.py');
    final print = tool.fingerprint('');
    expect(trust.agreed('h1', print), isFalse);
    await trust.agree('h1', print);
    expect(trust.agreed('h1', print), isTrue);
    expect(LocalProgramTrust(prefs).agreed('h1', print), isTrue, reason: 'kept');
    expect(trust.agreed('h2', print), isFalse, reason: 'another host asks for itself');
    expect(trust.agreed('h1', tool.copyWith(arguments: 'other.py').fingerprint('')), isFalse,
        reason: 'changed since: asked again');
    await trust.forget('h1');
    expect(trust.agreed('h1', print), isFalse);
    await prefs.setString(LocalProgramTrust.key, 'not json');
    expect(trust.agreed('h1', print), isFalse, reason: 'a damaged value agrees to nothing');
  });
}
