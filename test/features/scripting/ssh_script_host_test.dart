import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:zest_ssh_core/dartssh2.dart';
import 'package:zestssh/features/scripting/script_api.dart';
import 'package:zestssh/features/scripting/script_host.dart';
import 'package:zestssh/features/scripting/script_runner.dart';
import 'package:zestssh/features/scripting/ssh_script_host.dart';
import 'package:zestssh/services/ssh_service.dart';

/// A shell the test writes into: what it "prints" is pushed by the test; what the host types is
/// kept. [onLine] answers a line typed (a POSIX shell's echo, output and the run marker).
class _FakeShell implements ShellService {
  final _out = StreamController<Uint8List>();
  final _state = StreamController<bool>.broadcast();
  final typed = <String>[];
  void Function(_FakeShell shell, String line)? onLine;
  var disconnected = false;

  void print(String text) => _out.add(Uint8List.fromList(utf8.encode(text)));
  void printBytes(List<int> bytes) => _out.add(Uint8List.fromList(bytes));
  void hangUp() {
    _state.add(false);
    unawaited(_out.close());
  }

  @override
  Future<void> connect() async {}
  @override
  Future<void> disconnect() async {
    disconnected = true;
    if (!_out.isClosed) await _out.close();
  }

  @override
  Stream<Uint8List> get stdout => _out.stream;
  @override
  Stream<Uint8List> get stderr => const Stream.empty();
  @override
  void write(Uint8List data) {
    final text = utf8.decode(data);
    typed.add(text);
    // Enter, as the host types it (CommandText: a carriage return).
    if (text.endsWith('\r')) onLine?.call(this, text.substring(0, text.length - 1));
  }

  @override
  void resize(int width, int height) {}
  @override
  bool get isConnected => !disconnected;
  @override
  Stream<bool> get connectionState => _state.stream;
  @override
  bool get exitedCleanly => false;
  @override
  bool get isEncryptedSsh => true;
}

/// A POSIX shell, as far as run needs one: echoes the line, prints the command's output, then
/// what the printf the run added prints.
void _posix(_FakeShell shell, String line, {String output = '', int code = 0}) {
  final nonce = RegExp(r"' ([a-z0-9]+) ").firstMatch(line)!.group(1);
  shell.print('$line\r\n');
  shell.print(output);
  shell.print('\r\n#$nonce $code\r\n\u001b[32mdeploy@web-01\u001b[0m:~\$ ');
}

class _Connector implements ScriptConnector {
  _Connector(this.make);
  final Future<ShellService> Function(ScriptHostInfo host, void Function(ShellService shell)? listen) make;
  final shells = <ShellService>[];

  @override
  Future<ShellService> connect(ScriptHostInfo host, {bool Function()? ended, void Function(ShellService shell)? listen}) async {
    final s = await make(host, listen);
    shells.add(s);
    return s;
  }
}

class _Hosts implements ScriptHostDirectory {
  _Hosts(this.hosts);
  final List<ScriptHostInfo> hosts;
  @override
  Future<List<ScriptHostInfo>> list() async => hosts;
}

const _web = ScriptHostInfo(id: 'h1', name: 'web-01', address: '10.50.0.11', port: 22, protocol: 'ssh', user: 'deploy');

/// SshScriptHost (5.0, step 1): real SSH sessions for scripts, headless.
void main() {
  ScriptCall c(String name) => kScriptApiByName[name]!;

  group('on a shell the test drives', () {
    late _FakeShell shell;
    late SshScriptHost host;
    late String session;

    setUp(() async {
      shell = _FakeShell();
      host = SshScriptHost(hosts: _Hosts([_web]), connector: _Connector((_, _) async => shell));
      final opened = await host.call(c('session.open'), {'hostId': 'h1'}) as Map;
      session = opened['session'] as String;
      expect(opened['host'], {'id': 'h1', 'name': 'web-01'});
    });

    tearDown(() => host.runEnded());

    Future<Object?> waitFor(Object pattern, {int timeoutMs = 2000}) => host.call(c('session.waitFor'), {
          'session': session,
          'pattern': pattern is RegExp
              ? ScriptPattern.regex(pattern.pattern, pattern.isMultiLine ? 'm' : '')
              : ScriptPattern.text(pattern as String),
          'timeoutMs': timeoutMs,
        });

    // A security review: each answer copied all that was kept (up to a megabyte and more).
    test("a regular expression's wait gets what follows in pieces of 64 KB, and finds its text past the first; "
        'read gives its last lines from the end', () async {
      final line = '${'x' * 99}\n';
      shell.print(line * 3000);
      shell.print('the end MARK here\nlast line');
      await Future<void>.delayed(const Duration(milliseconds: 50));
      final first = await host.call(c('session.next'), {'session': session}) as Map;
      expect((first['text'] as String).length, kScriptWaitTextMax);
      final second = await host.call(c('session.next'), {
        'session': session,
        'after': (first['at'] as int) + (first['text'] as String).length,
        'timeoutMs': 0,
      }) as Map;
      expect(second['at'], (first['at'] as int) + kScriptWaitTextMax, reason: 'what follows, where the first ended');
      final found = await waitFor(RegExp('MARK')) as Map;
      expect(found['text'], isNotNull);
      final read = await host.call(c('session.read'), {'session': session, 'lines': 2}) as String;
      expect(read, 'the end MARK here\nlast line');
      // More lines than the first look from the end holds.
      final sixty = await host.call(c('session.read'), {'session': session, 'lines': 60}) as String;
      expect(sixty.split('\n'), hasLength(60));
      expect(sixty, endsWith('the end MARK here\nlast line'));
    });

    test('text is found across chunk borders, escapes and UTF-8 split too', () async {
      final pending = waitFor('Grüße fertig');
      final bytes = utf8.encode('\u001b[1;31mGrü\u001b]0;a title\u0007ße fer\u001b[0mtig\r\n');
      // One byte at a time: an escape sequence and a two-byte letter are each cut.
      for (final b in bytes) {
        shell.printBytes([b]);
        await Future<void>.delayed(Duration.zero);
      }
      final found = await pending as Map;
      expect(found['match'], 'Grüße fertig');
      expect(found['text'], 'Grüße fertig');

      final prompt = waitFor(r'~$ ');
      shell.print('\r\nlast login\r\ndeploy@web');
      await Future<void>.delayed(const Duration(milliseconds: 10));
      shell.print(r'-01:~$ ');
      final p = await prompt as Map;
      expect(p['match'], r'~$ ');
      expect(p['text'], '\n\nlast login\ndeploy@web-01:~\$ ');
    });

    test('a wait that times out leaves the session usable and takes nothing of what it printed', () async {
      shell.print('half a li');
      await expectLater(waitFor('never printed', timeoutMs: 150),
          throwsA(isA<ScriptCallError>().having((e) => e.code, 'code', 'timeout')));
      shell.print('ne\r\n');
      final found = await waitFor('half a line') as Map;
      expect(found['text'], 'half a line');
      await host.call(c('session.send'), {'session': session, 'text': 'ok\n'});
      expect(shell.typed, ['ok\r'], reason: 'a line end is typed as Enter, as a keyboard types it');
    });

    test('read gives the last lines without moving where waits look from', () async {
      shell.print('one\r\ntwo\r\nthree\r\nfour');
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(await host.call(c('session.read'), {'session': session, 'lines': 2}), 'three\nfour');
      expect((await waitFor('two') as Map)['text'], 'one\ntwo');
    });

    test('run types the command with its marker and gives what it printed and its exit status', () async {
      shell.onLine = (s, line) => _posix(s, line, output: 'Filesystem  Size\r\n/dev/sda1   20G\r\n', code: 3);
      final r = await host.call(c('session.run'), {'session': session, 'command': 'df -h /', 'timeoutMs': 2000}) as Map;
      expect(r['exitCode'], 3);
      expect(r['output'], 'Filesystem  Size\n/dev/sda1   20G');
      // Run by eval, in single quotes, so nothing in the command can reach the marker's printf.
      // A space first (a shell whose history ignores such lines keeps it out), and the short marker.
      expect(shell.typed.single, matches(RegExp(r"^ eval 'df -h /'; printf '\\n#%s %s\\n' [a-z0-9]{8} \x22\$\?\x22\r$")));
      // The prompt after it is still there for the next wait.
      expect((await waitFor(r'$ ') as Map)['match'], r'$ ');
    });

    test('run refuses more than one line, and a command that never ends times out', () async {
      await expectLater(host.call(c('session.run'), {'session': session, 'command': 'a\nb'}),
          throwsA(isA<ScriptCallError>().having((e) => e.code, 'code', 'bad_argument')));
      await expectLater(host.call(c('session.run'), {'session': session, 'command': 'sleep 99', 'timeoutMs': 100}),
          throwsA(isA<ScriptCallError>().having((e) => e.code, 'code', 'timeout')));
    });

    test('a session the host closes says so to a wait; close and the end of the run close it', () async {
      final pending = waitFor('never');
      shell.hangUp();
      await expectLater(pending, throwsA(isA<ScriptCallError>().having((e) => e.code, 'code', 'closed')));
      await host.call(c('session.close'), {'session': session});
      expect(shell.disconnected, isTrue);
      await expectLater(host.call(c('session.send'), {'session': session, 'text': 'x'}),
          throwsA(isA<ScriptCallError>().having((e) => e.code, 'code', 'unknown_session')));
    });

    test('only SSH hosts, only known ids, and a failed connection says its kind, not its text', () async {
      final h = SshScriptHost(
        hosts: _Hosts([_web, const ScriptHostInfo(id: 'h3', name: 'old-switch', address: '10.50.0.99', port: 23, protocol: 'telnet')]),
        connector: _Connector((_, _) async => throw const SocketException('password hunter2 refused by 10.50.0.11')),
      );
      Future<String> code(String id) async {
        try {
          await h.call(c('session.open'), {'hostId': id});
          return 'opened';
        } on ScriptCallError catch (e) {
          expect(e.message, isNot(contains('hunter2')));
          return e.code;
        }
      }

      expect(await code('nope'), 'unknown_host');
      expect(await code('h3'), 'not_supported');
      expect(await code('h1'), 'connect_failed');
    });
  });

  // A security review: a regular expression's wait now gets what follows in pieces; it
  // still finds its text far past the first.
  test("a script's regular expression wait finds its text 300 KB on, through the pieces", () async {
    final shell = _FakeShell();
    final host = SshScriptHost(hosts: _Hosts([_web]), connector: _Connector((_, _) async => shell));
    final run = ScriptRunner().start(
        "const s = await zest.session.open('h1');\nconst m = await s.waitFor(/MARK-(\\d+)/);\nm.groups[0]", host,
        timeout: const Duration(seconds: 30));
    while (host.openSessions == 0) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    shell.print('${'${'x' * 99}\n' * 3000}MARK-42 the end\n');
    final r = await run.done;
    expect(r.status, ScriptRunStatus.ok, reason: '${r.error}');
    expect(r.value, '42');
  });

  test('Stop in the middle of a wait closes what the script opened', () async {
    final shell = _FakeShell();
    final host = SshScriptHost(hosts: _Hosts([_web]), connector: _Connector((_, _) async => shell));
    final run = ScriptRunner().start("const s = await zest.session.open('h1');\nawait s.waitFor('never');", host,
        timeout: const Duration(minutes: 1));
    while (host.openSessions == 0) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    run.stop();
    final r = await run.done;
    expect(r.status, ScriptRunStatus.stopped);
    expect(host.openSessions, 0);
    expect(shell.disconnected, isTrue);
  });

  // ── Against the WSL test server ──────────────────────────────────────────────────────────

  group('on the WSL test server', () {
    final env = Platform.environment;
    final address = env['ZESTSSH_TEST_SSHD_HOST'] ?? '127.0.0.1';
    final port = int.tryParse(env['ZESTSSH_TEST_SSHD_PORT'] ?? '') ?? 2299;
    final user = env['ZESTSSH_TEST_SSHD_USER'] ?? env['USERNAME'] ?? env['USER'] ?? '';
    final dir = env['ZESTSSH_TEST_SSHD_DIR'] ?? '//wsl.localhost/Ubuntu/home/$user/zestssh-sshd-test';
    var up = false;
    SSHKeyPair? key;
    final server = ScriptHostInfo(id: 'wsl', name: 'test server', address: address, port: port, protocol: 'ssh', user: user);

    setUpAll(() async {
      try {
        final s = await Socket.connect(address, port, timeout: const Duration(seconds: 2));
        s.destroy();
        final file = File('$dir/client_ed25519');
        up = file.existsSync();
        if (up) key = SSHKeyPair.fromPem(file.readAsStringSync()).single;
      } catch (_) {
        up = false;
      }
    });

    /// Signs in as the existing real-host tests do: the test server's own client key.
    _Connector connector() => _Connector((h, listen) async {
          final ssh = SshService(
            host: h.address,
            port: h.port,
            username: h.user!,
            keyPairs: [key!],
            onHostKeyVerify: (_, _, _) async => true,
          );
          // Listened to before it connects: its first prompt is not missed.
          listen?.call(ssh);
          await ssh.connect();
          return ssh;
        });

    test('open, wait for the prompt, run, send and wait across chunks, a timeout, read, close', () async {
      if (!up) {
        markTestSkipped('the WSL test sshd is not running');
        return;
      }
      final connect = connector();
      final host = SshScriptHost(hosts: _Hosts([server]), connector: connect);
      final r = await ScriptRunner().start(r'''
const [srv] = await zest.hosts.list({ query: 'test' });
const s = await zest.session.open(srv.id);
await s.send("exec bash --norc --noprofile -i\nPS1='READY> '\n");
await s.waitFor(/^READY> $/m, { timeoutMs: 15000 });
const first = await s.run("printf 'a\\nb\\n'; (exit 3)", { timeoutMs: 15000 });
await s.send("for i in 1 2 3; do printf 'pi'; sleep 0.2; printf \"ece-$i \"; done; echo\n");
const pieces = await s.waitFor(/piece-(\d) $/m, { timeoutMs: 15000 });
let timedOut = '';
try { await s.waitFor('never printed here', { timeoutMs: 300 }); } catch (e) { timedOut = e.code; }
const after = await s.run('echo still-here', { timeoutMs: 15000 });
const shown = await s.read({ lines: 5 });
await s.close();
[first.output, first.exitCode, pieces.groups[0], timedOut, after.output, shown.includes('still-here')]
''', host, timeout: const Duration(seconds: 60)).done;
      expect(r.status, ScriptRunStatus.ok, reason: '${r.error}');
      expect(r.value, ['a\nb', 3, '3', 'timeout', 'still-here', true]);
      expect(host.openSessions, 0);
      expect((connect.shells.single as SshService).isConnected, isFalse);
    }, timeout: const Timeout(Duration(seconds: 90)));

    test('Stop in the middle of a wait on a real session closes it', () async {
      if (!up) {
        markTestSkipped('the WSL test sshd is not running');
        return;
      }
      final connect = connector();
      final host = SshScriptHost(hosts: _Hosts([server]), connector: connect);
      final run = ScriptRunner().start("const s = await zest.session.open('wsl');\nawait s.waitFor('never printed');", host,
          timeout: const Duration(minutes: 1));
      final t = DateTime.now();
      while (host.openSessions == 0) {
        expect(DateTime.now().difference(t), lessThan(const Duration(seconds: 20)));
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      run.stop();
      final r = await run.done;
      expect(r.status, ScriptRunStatus.stopped);
      expect(host.openSessions, 0);
      expect((connect.shells.single as SshService).isConnected, isFalse);
    }, timeout: const Timeout(Duration(seconds: 60)));

    test('two runs at once, each on its own session', () async {
      if (!up) {
        markTestSkipped('the WSL test sshd is not running');
        return;
      }
      Future<ScriptRunResult> one(String word) => ScriptRunner().start('''
const s = await zest.session.open('wsl');
await s.send("exec bash --norc --noprofile -i\\nPS1='READY> '\\n");
await s.waitFor(/^READY> \$/m, { timeoutMs: 15000 });
const r = await s.run('echo $word', { timeoutMs: 15000 });
r.output
''', SshScriptHost(hosts: _Hosts([server]), connector: connector()), timeout: const Duration(seconds: 60)).done;
      final both = await Future.wait([one('run-a'), one('run-b')]);
      expect([for (final r in both) r.value], ['run-a', 'run-b'], reason: '${both.map((r) => r.error)}');
    }, timeout: const Timeout(Duration(seconds: 90)));
  });
}
