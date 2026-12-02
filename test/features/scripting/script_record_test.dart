import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zest_ssh_core/dartssh2.dart';
import 'package:zestssh/features/scripting/script_api.dart';
import 'package:zestssh/features/scripting/script_host.dart';
import 'package:zestssh/features/scripting/script_record.dart';
import 'package:zestssh/features/scripting/script_runner.dart';
import 'package:zestssh/features/scripting/ssh_script_host.dart';
import 'package:zestssh/services/ssh_service.dart';

import 'script_test_support.dart';

/// The record of a script run (5.0, step 2): every call in order with its host, its outcome and
/// its answer's size, the zest.log lines, how the run ended; what was typed, but never a password
/// typed at a prompt (kept only where the shell echoed it back, as the command history keeps
/// passwords out) nor what looks like it carries a secret.
void main() {
  Future<(ScriptRunResult, ScriptRunRecord)> run(String source, ScriptConnector connector,
      {List<ScriptHostInfo> hosts = const [kWeb]}) async {
    final record = ScriptRunRecord(source: source);
    final host = SshScriptHost(hosts: TestHosts(hosts), connector: connector);
    final r = await ScriptRunner().start(source, host, timeout: const Duration(seconds: 60), record: record).done;
    return (r, record);
  }

  test('every call in order, with its host, its outcome and its size; zest.log lines; how it ended', () async {
    final shell = ScriptedShell()..onLine = (s, line) => answerRun(s, line, output: ' 10:02  up 3 days\r\n');
    shell.print(kPrompt);
    const source = '''
const [web] = await zest.hosts.list({ query: 'web' });
const s = await zest.session.open(web.id);
const up = await s.run('uptime', { timeoutMs: 5000 });
zest.log('uptime read');
let code = '';
try { await s.waitFor('never', { timeoutMs: 'soon' }); } catch (e) { code = e.code; }
await s.close();
[up.output, code]
''';
    final (r, record) = await run(source, TestConnector((_) async => shell));
    expect(r.status, ScriptRunStatus.ok, reason: '${r.error}');
    expect(r.value, [' 10:02  up 3 days', 'bad_argument']);
    expect([for (final c in record.calls) c.call],
        ['hosts.list', 'session.open', 'session.run', 'log', 'session.waitFor', 'session.close']);
    expect([for (final c in record.calls) c.number], [1, 2, 3, 4, 5, 6]);
    expect([for (final c in record.calls) c.hostName], [null, 'web-01', 'web-01', null, null, 'web-01'],
        reason: 'a call refused before a host saw it has no host');
    expect([for (final c in record.calls) c.outcome], ['ok', 'ok', 'ok', 'ok', 'bad_argument', 'ok']);
    expect(record.calls.every((c) => c.answerBytes! > 0 && c.took != null), isTrue);
    expect(record.calls[2].sent, 'uptime', reason: 'the command as the script gave it, not its marker');
    expect(record.logLines, ['uptime read']);
    expect(record.endedAs, 'ok');
    expect(record.scriptSha256, sha256.convert(utf8.encode(source)).toString());
    expect(record.ended!.isBefore(record.started), isFalse);
    final json = jsonDecode(jsonEncode(record.toJson())) as Map<String, Object?>;
    expect(json['calls'], hasLength(6));
    expect((json['calls'] as List)[1], containsPair('host', {'id': 'h1', 'name': 'web-01'}));
  });

  test('a password typed at a prompt (echo off) is not in the record; the command before it is', () async {
    final shell = ScriptedShell();
    shell.onLine = (s, line) {
      if (line == 'sudo -k systemctl restart nginx') {
        s.print('[sudo] password for deploy: ');
        s.hidden = true;
      } else if (s.hidden) {
        s.hidden = false;
        s.print('restarted\r\n$kPrompt');
      }
    };
    shell.print(kPrompt);
    final (r, record) = await run('''
const s = await zest.session.open('h1');
await s.send('sudo -k systemctl restart nginx\\n');
await s.waitFor(/password for \\S+: \$/);
await s.send('hunter2-secret\\n');
await s.waitFor('restarted');
zest.log('nginx restarted');
'done'
''', TestConnector((_) async => shell));
    expect(r.status, ScriptRunStatus.ok, reason: '${r.error}');
    final sends = record.calls.where((c) => c.call == 'session.send').toList();
    expect(sends[0].sent, 'sudo -k systemctl restart nginx\n');
    expect(sends[1].sent, isNull);
    expect(sends[1].notKept, ScriptNotKept.notEchoed);
    expect(record.toPrettyJson(), isNot(contains('hunter2')));
    expect(shell.typed, contains('hunter2-secret\r'), reason: 'it was typed all the same');
  });

  test('what looks like it carries a secret is not kept, echoed or not', () async {
    final shell = ScriptedShell()..onLine = (s, line) => s.print(kPrompt);
    shell.print(kPrompt);
    final (r, record) = await run('''
const s = await zest.session.open('h1');
await s.send('export API_TOKEN=abc123xyz\\n');
await s.run('mysql -pS3cretPass -e "select 1"', { timeoutMs: 300 }).catch(() => null);
'done'
''', TestConnector((_) async => shell));
    expect(r.status, ScriptRunStatus.ok, reason: '${r.error}');
    expect(record.calls.where((c) => c.notKept == ScriptNotKept.looksSecret), hasLength(2));
    final json = record.toPrettyJson();
    expect(json, isNot(contains('abc123xyz')));
    expect(json, isNot(contains('S3cretPass')));
  });

  test('a session that ends before the echo of what was typed keeps nothing of it', () async {
    final shell = ScriptedShell(echo: false);
    shell.print(kPrompt);
    final (r, record) = await run('''
const s = await zest.session.open('h1');
await s.send('correct horse battery\\n');
await s.close();
'done'
''', TestConnector((_) async => shell));
    expect(r.status, ScriptRunStatus.ok, reason: '${r.error}');
    expect(record.calls[1].notKept, ScriptNotKept.notEchoed);
    expect(record.toPrettyJson(), isNot(contains('battery')));
  });

  test("a regular expression's wait is the script's waitFor in the record, not the layer's own calls", () async {
    final shell = ScriptedShell();
    shell.print(kPrompt);
    final record = ScriptRunRecord(source: 'x');
    final going = ScriptRunner().start('''
const s = await zest.session.open('h1');
const m = await s.waitFor(/ready-(\\d)/, { timeoutMs: 5000 });
m.groups[0]
''', SshScriptHost(hosts: TestHosts([kWeb]), connector: TestConnector((_) async => shell)),
        timeout: const Duration(seconds: 20), record: record);
    await Future<void>.delayed(const Duration(milliseconds: 200));
    shell.print('not yet ');
    await Future<void>.delayed(const Duration(milliseconds: 50));
    shell.print('ready-4');
    final r = await going.done;
    expect(r.value, '4', reason: '${r.error}');
    expect([for (final c in record.calls) c.call], ['session.open', 'session.waitFor']);
    expect(record.calls[1].hostName, 'web-01');
  });

  test('a record lists 10,000 calls and counts the rest (a script looping on a call for its whole time)', () async {
    final record = ScriptRunRecord(source: 'loop');
    final r = await ScriptRunner()
        .start('for (let i = 0; i < 10005; i++) await zest.sleep(0);\n1', FakeScriptHost({'sleep': (a) => null}),
            timeout: const Duration(seconds: 60), record: record)
        .done;
    expect(r.status, ScriptRunStatus.ok, reason: '${r.error}');
    expect(record.calls, hasLength(kScriptRecordCalls));
    expect(record.unlisted, 5);
    expect(record.toJson()['calls_not_listed'], 5);
  });

  // The second review's 5: the record was capped by its count of calls, not by its size.
  group('what the record keeps of what was typed is capped by size', () {
    test('each call keeps 4,096 characters at most, and says it was cut', () {
      final record = ScriptRunRecord(source: 'x');
      final note = record.begin('session.send')..keepSent('y' * 10000);
      expect(note.sent, '${'y' * kScriptSentKept} [cut]');
      final short = record.begin('session.send')..keepSent('ls\n');
      expect(short.sent, 'ls\n');
    });

    test('past 4 MB in all the record is full, and a send or run is refused with code limit, nothing typed',
        () async {
      final record = ScriptRunRecord(source: 'x');
      // 4 MB of 4,096 at a time (and no further, were the record never full).
      for (var i = 0; i < 2000 && !record.begin('session.send').recordFull; i++) {
        record.calls.last.keepSent('z' * kScriptSentKept);
      }
      final shell = ScriptedShell()..onLine = answerRun;
      shell.print(kPrompt);
      final host = SshScriptHost(hosts: TestHosts([kWeb]), connector: TestConnector((_) async => shell));
      final open = await host.call(kScriptApiByName['session.open']!, {'hostId': kWeb.id}) as Map;
      for (final (call, args) in [
        ('session.send', {'text': 'ls\n'}),
        ('session.run', {'command': 'uptime'}),
      ]) {
        await expectLater(
          host.call(kScriptApiByName[call]!, {'session': open['session'], ...args}, record.begin(call)),
          throwsA(isA<ScriptCallError>().having((e) => e.code, 'code', 'limit')),
        );
      }
      expect(shell.typed, isEmpty);
      await host.runEnded();
    });
  });

  group('on the WSL test server', () {
    final env = Platform.environment;
    final address = env['ZESTSSH_TEST_SSHD_HOST'] ?? '127.0.0.1';
    final port = int.tryParse(env['ZESTSSH_TEST_SSHD_PORT'] ?? '') ?? 2299;
    final user = env['ZESTSSH_TEST_SSHD_USER'] ?? env['USERNAME'] ?? env['USER'] ?? '';
    final dir = env['ZESTSSH_TEST_SSHD_DIR'] ?? '//wsl.localhost/Ubuntu/home/$user/zestssh-sshd-test';
    SSHKeyPair? key;

    setUpAll(() async {
      try {
        final s = await Socket.connect(address, port, timeout: const Duration(seconds: 2));
        s.destroy();
        final file = File('$dir/client_ed25519');
        if (file.existsSync()) key = SSHKeyPair.fromPem(file.readAsStringSync()).single;
      } catch (_) {
        key = null;
      }
    });

    test('a password answered at a `read -s` prompt is not in the record; the commands around it are', () async {
      if (key == null) return markTestSkipped('the WSL test sshd is not running');
      final server = ScriptHostInfo(id: 'wsl', name: 'test server', address: address, port: port, protocol: 'ssh', user: user);
      final connector = TestConnector((h) async {
        final ssh = SshService(host: h.address, port: h.port, username: user, keyPairs: [key!], onHostKeyVerify: (_, _, _) async => true);
        await ssh.connect();
        return ssh;
      });
      final (r, record) = await run(r'''
const s = await zest.session.open('wsl');
await s.send("exec bash --norc --noprofile -i\nPS1='READY> '\n");
await s.waitFor(/^READY> $/m, { timeoutMs: 15000 });
const first = await s.run('echo before', { timeoutMs: 15000 });
await s.send("read -r -s -p 'Password: ' pw; echo; echo got-${#pw}\n");
await s.waitFor('Password: ', { timeoutMs: 15000 });
await s.send('hunter2-secret-9\n');
const got = await s.waitFor(/got-(\d+)/, { timeoutMs: 15000 });
const after = await s.run('echo after', { timeoutMs: 15000 });
[first.output, got.groups[0], after.output]
''', connector, hosts: [server]);
      expect(r.status, ScriptRunStatus.ok, reason: '${r.error}');
      expect(r.value, ['before', '16', 'after']);
      final sent = [for (final c in record.calls) if (c.call == 'session.send' || c.call == 'session.run') (c.sent, c.notKept)];
      expect(sent, [
        ("exec bash --norc --noprofile -i\nPS1='READY> '\n", null),
        ('echo before', null),
        // The line that asks is echoed, and not kept all the same: it says "Password: '", and the
        // history's rule for what looks like it carries a secret is cautious.
        (null, ScriptNotKept.looksSecret),
        (null, ScriptNotKept.notEchoed),
        ('echo after', null),
      ]);
      expect(record.toPrettyJson(), isNot(contains('hunter2')));
    }, timeout: const Timeout(Duration(seconds: 90)));
  });
}
