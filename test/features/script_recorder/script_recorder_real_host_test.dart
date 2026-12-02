import 'dart:io';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/widgets.dart' show Locale;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xterm/xterm.dart' show Terminal;
import 'package:zest_ssh_core/dartssh2.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/networks/engine/connection_resolver.dart';
import 'package:zestssh/features/script_recorder/script_recordings.dart';
import 'package:zestssh/features/scripting/saved_scripts.dart' show kRecordedDraftBy;
import 'package:zestssh/features/scripting/script_host.dart';
import 'package:zestssh/features/scripting/script_record.dart';
import 'package:zestssh/features/scripting/script_runner.dart';
import 'package:zestssh/features/scripting/ssh_script_host.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/l10n/l10n_global.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/network_providers.dart';
import 'package:zestssh/providers/purchase_providers.dart';
import 'package:zestssh/providers/security_providers.dart';
import 'package:zestssh/providers/terminal_providers.dart';
import 'package:zestssh/services/ssh_service.dart';

import '../scripting/script_test_support.dart' show TestConnector, TestHosts;

/// Record as script (5.0) against a REAL OpenSSH server, through the app's own session: a person
/// types into the terminal of a session to a saved host, key by key; the recording follows it, a
/// real sudo password prompt and a real ssh passphrase prompt among the lines. The draft it lands
/// as holds neither secret, names a saved password at each, and, run by the script engine against
/// the same server with the two passwords named, gets to the same end.
///
/// The server is the WSL test sshd on 127.0.0.1:2299 (tool/test_sshd.sh); the two secrets are test
/// values made for this test in its folder (recorder_sudo_password, the password of a user
/// zestrec that `sudo -u zestrec` asks for, and recorder_key_passphrase, of recorder_key), never
/// printed. Skips itself where any of it is missing. ZESTSSH_TEST_SSHD_HOST / _PORT / _USER / _DIR
/// say where it is.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final env = Platform.environment;
  final sshHost = env['ZESTSSH_TEST_SSHD_HOST'] ?? '127.0.0.1';
  final sshPort = int.tryParse(env['ZESTSSH_TEST_SSHD_PORT'] ?? '') ?? 2299;
  final user = env['ZESTSSH_TEST_SSHD_USER'] ?? env['USERNAME'] ?? env['USER'] ?? '';
  final dir = env['ZESTSSH_TEST_SSHD_DIR'] ?? '//wsl.localhost/Ubuntu/home/$user/zestssh-sshd-test';
  final en = lookupAppLocalizations(const Locale('en'));
  SSHKeyPair? key;
  String? sudoPassword;
  String? passphrase;
  late AppDatabase tree;
  late ProviderContainer container;
  final notices = <ScriptRecordingEnd>[];

  setUpAll(() async {
    try {
      final s = await Socket.connect(sshHost, sshPort, timeout: const Duration(seconds: 2));
      s.destroy();
      final keyFile = File('$dir/client_ed25519');
      final sudoFile = File('$dir/recorder_sudo_password');
      final phraseFile = File('$dir/recorder_key_passphrase');
      if (keyFile.existsSync() && sudoFile.existsSync() && phraseFile.existsSync()) {
        key = SSHKeyPair.fromPem(keyFile.readAsStringSync()).single;
        sudoPassword = sudoFile.readAsStringSync().trim();
        passphrase = phraseFile.readAsStringSync().trim();
      }
    } catch (_) {
      key = null;
    }
  });

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues(const {});
    final prefs = await SharedPreferences.getInstance();
    L10nGlobal.update(en);
    notices.clear();
    tree = AppDatabase.forTesting(NativeDatabase.memory());
    container = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      isProProvider.overrideWith((ref) => _Pro()),
      isAppLockedProvider.overrideWith((ref) => _Lock()),
      connectionResolverProvider.overrideWithValue(_AsSaved()),
      scriptRecordingNoticeProvider.overrideWithValue(notices.add),
    ]);
    container.read(databaseSessionProvider.notifier).seed(tree);
  });

  tearDown(() async {
    container.dispose();
    await tree.close();
  });

  ActiveSessionsNotifier sessions() => container.read(activeSessionsProvider.notifier);
  SessionState? stateOf(String id) => container.read(activeSessionsProvider)[id];

  Future<void> until(bool Function() check, String what, {Duration within = const Duration(seconds: 20)}) async {
    final clock = Stopwatch()..start();
    while (!check()) {
      if (clock.elapsed > within) fail('waited for $what');
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
  }

  String screen(Terminal t) {
    final b = t.buffer;
    return [for (var y = 0; y < b.lines.length; y++) b.lines[y].toString()].join('\n');
  }

  String cursorLine(Terminal t) => TerminalRecorderScreen(t).cursorLine;

  /// Types [text] key by key as a person does, waits for its echo where the terminal shows it,
  /// then Enter.
  Future<void> typeLine(Terminal t, String text, {required String what, bool shown = true}) async {
    for (final c in text.split('')) {
      t.textInput(c);
      await Future<void>.delayed(const Duration(milliseconds: 8));
    }
    // (What the screen shows is said where a line that shows never did: a secret is not looked for.)
    if (shown) await until(() => cursorLine(t).contains(text), 'the echo of $what, the screen ending: ${_tail(screen(t))}');
    await Future<void>.delayed(const Duration(milliseconds: 150));
    t.textInput('\r');
  }

  Future<String> wsl(String command) async {
    final r = await Process.run('wsl', ['-u', user, '--', 'bash', '-c', command]);
    return '${r.stdout}'.trim();
  }

  test('a sudo password and an ssh passphrase are typed at real prompts: the draft holds neither, and runs to the '
      'same end', () async {
    if (key == null || sudoPassword == null || passphrase == null) {
      markTestSkipped('no test sshd at $sshHost:$sshPort, or no recorder fixtures in $dir');
      return;
    }
    const marker = '/tmp/zest-recorder-check';
    await wsl('rm -f $marker');
    final at = DateTime(2026, 11, 24);
    await tree.into(tree.connections).insert(ConnectionsCompanion.insert(
          id: 'h-web',
          label: 'web-01',
          host: sshHost,
          port: Value(sshPort),
          createdAt: at,
          updatedAt: at,
        ));
    SshService shell(String _) =>
        SshService(host: sshHost, port: sshPort, username: user, keyPairs: [key!], onHostKeyVerify: (_, _, _) async => true);
    sessions().debugShellFor = (connection) => shell(connection.id);
    final id = sessions().startSession((await tree.connectionsDao.getById('h-web'))!)!;
    await until(() => stateOf(id)?.status == SessionStatus.connected, 'connected');
    final t = stateOf(id)!.session!.terminal;
    // The shell's prompt, as its person sees it.
    await until(() => RegExp(r'[$#] ?$').hasMatch(cursorLine(t).trimRight()), 'the prompt');

    final recordings = container.read(scriptRecordingsProvider.notifier);
    expect(await recordings.refusal(id), isNull);
    expect(await recordings.start(id), isTrue);

    await typeLine(t, 'whoami', what: 'whoami');
    await until(() => RegExp(r'[$#] ?$').hasMatch(cursorLine(t).trimRight()), 'the prompt after whoami');

    await typeLine(t, 'sudo -k; sudo -u zestrec true && echo sudo-ok', what: 'the sudo line');
    await until(() => cursorLine(t).toLowerCase().contains('password'), 'the sudo password prompt');
    await typeLine(t, sudoPassword!, what: 'the password', shown: false);
    await until(() => screen(t).contains('\nsudo-ok'), 'sudo to take the password');
    expect(recordings.recorderOf(id)!.holdsText, isFalse, reason: 'nothing typed at a password prompt is held');
    await until(() => RegExp(r'[$#] ?$').hasMatch(cursorLine(t).trimRight()), 'the prompt after sudo');

    await typeLine(t, 'ssh-keygen -y -f ~/zestssh-sshd-test/recorder_key >/dev/null && echo key-ok',
        what: 'the ssh-keygen line');
    await until(() => cursorLine(t).toLowerCase().contains('passphrase'), 'the passphrase prompt');
    await typeLine(t, passphrase!, what: 'the passphrase', shown: false);
    await until(() => screen(t).contains('\nkey-ok'), 'ssh-keygen to take the passphrase');
    await until(() => RegExp(r'[$#] ?$').hasMatch(cursorLine(t).trimRight()), 'the prompt after ssh-keygen');

    // A prompt that does echo: what is typed there is kept.
    await typeLine(t, "read -r -p 'Name: ' n; echo \"hello \$n\"", what: 'the read line');
    // (Its own line: the line typed holds the word too.)
    await until(() => cursorLine(t).trim() == 'Name:', 'the Name prompt');
    await typeLine(t, 'zest', what: 'the name');
    await until(() => screen(t).contains('hello zest'), 'the greeting');
    await until(() => RegExp(r'[$#] ?$').hasMatch(cursorLine(t).trimRight()), 'the prompt after read');

    await typeLine(t, 'echo done-\$((6*7)) > $marker', what: 'the marker line');
    await until(() => RegExp(r'[$#] ?$').hasMatch(cursorLine(t).trimRight()) && cursorLine(t).trim().isNotEmpty,
        'the prompt after the marker');
    await Future<void>.delayed(const Duration(milliseconds: 300));

    final end = (await recordings.stop(id))!;
    final source = end.source!;
    expect(source, isNot(contains(sudoPassword!)), reason: 'the sudo password is not in the draft');
    expect(source, isNot(contains(passphrase!)), reason: 'the passphrase is not in the draft');
    expect(end.secrets, 2);
    // The draft, to read, where ZEST_RECORDER_DRAFT_OUT names a file (it holds no secret: above).
    final out = env['ZEST_RECORDER_DRAFT_OUT'];
    if (out != null && out.isNotEmpty) File(out).writeAsStringSync(source);
    expect(source, contains('await s.send("whoami\\n");'));
    expect(source, contains('await s.send("sudo -k; sudo -u zestrec true && echo sudo-ok\\n");'));
    expect(source, contains('await s.send(zest.secret("saved password 1"));'));
    expect(source, contains('await s.send(zest.secret("saved password 2"));'));
    expect(source, contains('await s.waitFor("Name:");\nawait s.send("zest\\n");'));
    expect(source, contains('const s = await zest.session.open("h-web"); // web-01'));
    // Kept as a draft in Scripts, marked as recorded, never as a script.
    final drafts = await tree.scriptsDao.getDrafts();
    expect(drafts, hasLength(1));
    expect(drafts.single.id, end.draftId);
    expect(drafts.single.source, source);
    expect(drafts.single.proposedBy, kRecordedDraftBy);
    expect(drafts.single.name, 'Recorded on web-01');
    expect(await tree.scriptsDao.watchAll().first, isEmpty);
    await sessions().endSession(id);

    // The person names the two saved passwords, as the draft asks, and the draft runs on the same host.
    await wsl('rm -f $marker');
    final named = source.replaceAll('saved password 1', 'zestrec sudo').replaceAll('saved password 2', 'recorder key');
    final record = ScriptRunRecord(source: named);
    final host = SshScriptHost(
      hosts: TestHosts([ScriptHostInfo(id: 'h-web', name: 'web-01', address: sshHost, port: sshPort, protocol: 'ssh', user: user)]),
      connector: TestConnector((h) async {
        final ssh = shell(h.id);
        await ssh.connect();
        return ssh;
      }),
      secrets: (name) async => switch (name) {
        'zestrec sudo' => sudoPassword,
        'recorder key' => passphrase,
        _ => null,
      },
    );
    final r = await ScriptRunner().start(named, host, timeout: const Duration(seconds: 90), record: record).done;
    expect(r.status, ScriptRunStatus.ok, reason: 'the run ended ${r.status.name}');
    expect(await wsl('cat $marker'), 'done-42', reason: 'the run got to the same end');
    final kept = record.toPrettyJson();
    expect(kept, isNot(contains(sudoPassword!)));
    expect(kept, isNot(contains(passphrase!)));
    await wsl('rm -f $marker');
  }, timeout: const Timeout(Duration(minutes: 3)));
}

String _tail(String screen) {
  final lines = screen.split('\n').map((l) => l.trimRight()).where((l) => l.isNotEmpty).toList();
  return lines.skip(lines.length > 6 ? lines.length - 6 : 0).join(' | ');
}

class _Pro extends StateNotifier<bool> implements ProStatusNotifier {
  _Pro() : super(true);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Lock extends StateNotifier<bool> implements AppLockNotifier {
  _Lock() : super(false);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// No networks are set up here: a host is reached as it is saved.
class _AsSaved implements ConnectionResolver {
  @override
  Future<ResolvedConnection> resolve(String hostId) async => throw StateError('no networks here');

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
