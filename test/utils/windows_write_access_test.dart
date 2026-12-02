import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/utils/windows_programs.dart';
import 'package:zestssh/utils/windows_write_access.dart';

/// Who may change a file or folder on Windows: read before a program found by
/// itself is run for the person. A folder any account can write to (one made
/// under ProgramData by whoever came first) is not a place to run a program
/// from.
void main() {
  const admins = 'S-1-5-32-544';
  const system = 'S-1-5-18';
  const users = 'S-1-5-32-545';
  const me = 'S-1-5-21-1000-1000-1000-1001';
  const other = 'S-1-5-21-1000-1000-1000-1002';
  const readExecute = 0x1200A9;
  const modify = 0x1301BF;
  const full = 0x1F01FF;

  WindowsAccessRule allow(String sid, int rights, {bool inheritOnly = false}) =>
      WindowsAccessRule(sid: sid, rights: rights, allows: true, inheritOnly: inheritOnly);

  group('the rules', () {
    test('Program Files: administrators and SYSTEM change it, everyone else reads', () {
      expect(
          othersMayWrite(owner: system, me: me, rules: [allow(system, full), allow(admins, full), allow(users, readExecute)]),
          isFalse);
    });

    test("the person's own folder is theirs", () {
      expect(othersMayWrite(owner: me, me: me, rules: [allow(system, full), allow(admins, full), allow(me, full)]), isFalse);
    });

    test('ProgramData: every account may make a file or a folder in it', () {
      // BUILTIN\Users:(CI)(WD,AD,WEA,WA)
      expect(
          othersMayWrite(
              owner: system,
              me: me,
              rules: [allow(system, full), allow(admins, full), allow(users, readExecute), allow(users, 0x2 | 0x4 | 0x10 | 0x100)]),
          isTrue);
    });

    test('a folder another account made is that account\'s, whatever its rules say', () {
      expect(othersMayWrite(owner: other, me: me, rules: [allow(system, full), allow(admins, full)]), isTrue);
      expect(othersMayWrite(owner: admins, me: me, rules: [allow(admins, full), allow(other, modify)]), isTrue);
    });

    test('a rule only for what is made inside says nothing of the folder; a deny rule gives nothing', () {
      expect(
          othersMayWrite(owner: admins, me: me, rules: [allow(admins, full), allow('S-1-3-0', full, inheritOnly: true)]),
          isFalse);
      expect(
          othersMayWrite(
              owner: admins,
              me: me,
              rules: [allow(admins, full), const WindowsAccessRule(sid: users, rights: full, allows: false)]),
          isFalse);
    });

    test('where the account the app runs as cannot be read, only administrators and SYSTEM count', () {
      expect(othersMayWrite(owner: me, me: null, rules: [allow(me, full)]), isTrue);
    });

    test('an account that is an administrator of the PC may change anything on it as it is: it is no stranger', () {
      final rules = [allow(system, full), allow(admins, full), allow(me, full), allow(other, full)];
      expect(othersMayWrite(owner: me, me: me, rules: rules), isTrue);
      expect(othersMayWrite(owner: me, me: me, rules: rules, administrators: {other}), isFalse);
      expect(othersMayWrite(owner: other, me: me, rules: rules, administrators: {other}), isFalse);
    });

    test('a rule for a sandboxed app (a package or a capability) lets no other account in by itself', () {
      expect(
          othersMayWrite(owner: me, me: me, rules: [
            allow(me, full),
            allow('S-1-15-3-2968813833-811790644-2202111208-3784096404', full),
            allow('S-1-15-2-1', modify),
          ]),
          isFalse);
    });
  });

  group('this PC\'s own word', () {
    late Directory dir;
    setUp(() => dir = Directory.systemTemp.createTempSync('zest_write_access_'));
    tearDown(() {
      try {
        dir.deleteSync(recursive: true);
      } catch (_) {}
    });

    test('Windows\' own folder is administrators\' and SYSTEM\'s; a folder this account made is its own', () {
      final access = WindowsWriteAccess.instance;
      expect(access.me, startsWith('S-1-5-'));
      expect(access.administrators, isNotEmpty, reason: 'every PC has an administrator');
      expect(access.othersMayChange(windowsSystemProgram('cmd.exe')), isFalse);
      expect(access.othersMayChange('$windowsRoot\\System32'), isFalse);
      expect(access.othersMayChange(dir.path), isFalse);
      final tool = File('${dir.path}\\bw.exe')..writeAsStringSync('not a program');
      expect(windowsProgramPlaceTrusted(tool.path), isTrue);
    });

    test('a folder every account of the PC may write to is said so, and a program in it is not run from there', () {
      final tool = File('${dir.path}\\bw.exe')..writeAsStringSync('not a program');
      // BUILTIN\Users, by its SID (its name differs with Windows' language).
      final r = Process.runSync(windowsSystemProgram('icacls.exe'), [dir.path, '/grant', '*S-1-5-32-545:(OI)(CI)M']);
      expect(r.exitCode, 0, reason: '${r.stdout}${r.stderr}');
      expect(WindowsWriteAccess.instance.othersMayChange(dir.path), isTrue);
      expect(windowsProgramPlaceTrusted(tool.path), isFalse);
    });

    test('a file every account may change is said so though its folder is the person\'s', () {
      final tool = File('${dir.path}\\op.exe')..writeAsStringSync('not a program');
      final r = Process.runSync(windowsSystemProgram('icacls.exe'), [tool.path, '/grant', '*S-1-5-32-545:M']);
      expect(r.exitCode, 0, reason: '${r.stdout}${r.stderr}');
      expect(WindowsWriteAccess.instance.othersMayChange(dir.path), isFalse);
      expect(windowsProgramPlaceTrusted(tool.path), isFalse);
    });

    test('ProgramData itself is a place every account may make a folder in; what is not there cannot be checked', () {
      final programData = Platform.environment['ProgramData'];
      if (programData != null && Directory(programData).existsSync()) {
        expect(WindowsWriteAccess.instance.othersMayChange(programData), isTrue);
      }
      expect(WindowsWriteAccess.instance.othersMayChange('${dir.path}\\not-there'), isTrue);
      expect(windowsProgramPlaceTrusted('${dir.path}\\not-there\\bw.exe'), isFalse);
    });
  }, skip: Platform.isWindows ? false : 'Windows only');
}
