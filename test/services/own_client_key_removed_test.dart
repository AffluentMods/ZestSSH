import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/services/eternal_terminal_service.dart';
import 'package:zestssh/services/mosh_service.dart';
import 'package:zestssh/services/ssh_service.dart' show ShellService;
import 'package:zestssh/utils/windows_programs.dart';
import 'package:zestssh/utils/wsl_key_file.dart';

/// The key written for the mosh or the et program does not stay on disk
/// when the session never starts.
///
/// The key (in the clear where it has no passphrase) is written into a
/// folder of its own before the program is started, and removed when the
/// session is closed. A session that never started was never closed: where
/// connect() threw (a user name the program is not given, such as one with
/// an @ in it, an address with a zone), the key stayed until a later sweep,
/// which takes folders an hour old. connect() now removes it before it
/// hands the failure on.
///
/// On Windows the key is in WSL, where the programs run: there the test
/// writes one as the app does and looks for it in WSL (skipped without WSL).
void main() {
  final onWindows = Platform.isWindows;
  final hasWsl = onWindows && File(windowsSystemProgram('wsl.exe')).existsSync();

  /// A key file as the app writes one for the session, and whether it is
  /// still there.
  Future<(String path, Future<bool> Function() there)> keyFile() async {
    const made = 'a made-up key of the test, not a key\n';
    if (onWindows) {
      final path = await writeKeyInWsl(made);
      return (
        path,
        () async =>
            (await Process.run(windowsSystemProgram('wsl.exe'), ['--exec', 'test', '-e', path])).exitCode == 0,
      );
    }
    final dir = await Directory.systemTemp.createTemp('zestssh_mosh_');
    final file = File('${dir.path}/id_key');
    await file.writeAsString(made);
    return (file.path, () async => file.existsSync() || dir.existsSync());
  }

  final clients = <String, ShellService Function(String user, String key)>{
    'the mosh program': (user, key) => MoshService(host: '10.50.0.7', username: user, sshIdentityPath: key),
    'the et program': (user, key) => EternalTerminalService(host: '10.50.0.7', username: user, sshIdentityPath: key),
  };

  for (final entry in clients.entries) {
    test('${entry.key}: a session that does not start leaves no key behind', () async {
      if (onWindows && !hasWsl) return markTestSkipped('no WSL on this computer');
      final (path, there) = await keyFile();
      expect(await there(), isTrue);
      // A user name the program is never given: nothing is started.
      final session = entry.value('deploy@ops', path);
      await expectLater(session.connect(), throwsArgumentError);
      expect(await there(), isFalse, reason: 'the key stayed where it was written');
    });
  }
}
