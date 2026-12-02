import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:zest_native/script.dart';
import 'package:zest_ssh_core/dartssh2.dart';
import 'package:zestssh/features/scripting/script_api.dart';
import 'package:zestssh/features/scripting/script_host.dart';
import 'package:zestssh/features/scripting/script_runner.dart';
import 'package:zestssh/features/scripting/ssh_script_host.dart';
import 'package:zestssh/services/ssh_service.dart';

/// The fixes after the security review of step 1 (23 Nov 2026), each held here (the engine's are in
/// packages/zest_native/rust/src/script/tests.rs).

/// A shell the test drives: what it prints is pushed by the test, what is typed is kept. [onLine]
/// answers a line typed (its Enter, a carriage return). [broadcast]: its output goes nowhere while
/// nobody listens, as the app's SSH service's does, and [connect] prints [banner] at once.
class _Shell implements ShellService {
  _Shell({this.broadcast = false, this.banner}) : _out = broadcast ? StreamController.broadcast() : StreamController();

  final bool broadcast;
  final String? banner;
  final StreamController<Uint8List> _out;
  final _state = StreamController<bool>.broadcast();
  final typed = <String>[];
  void Function(_Shell shell, String line)? onLine;
  var disconnected = false;

  void print(String text) {
    if (!_out.isClosed) _out.add(Uint8List.fromList(utf8.encode(text)));
  }

  @override
  Future<void> connect() async {
    if (banner != null) print(banner!);
  }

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

/// A POSIX shell as far as run needs one: the echo, [output], the marker with [code], a prompt.
void _posix(_Shell shell, String line, {String output = '', int code = 0}) {
  final nonce = RegExp(r"' ([a-z0-9]+) ").firstMatch(line)!.group(1);
  shell.print('$line\r\n$output\r\n#$nonce $code\r\ndeploy@web-01:~\$ ');
}

class _Connector implements ScriptConnector {
  _Connector(this.make, {this.connectsItself = false});

  final Future<ShellService> Function(ScriptHostInfo host) make;

  /// The connector connects the shell itself (as the app's does), listening first where asked.
  final bool connectsItself;
  var asked = 0;

  @override
  Future<ShellService> connect(ScriptHostInfo host, {bool Function()? ended, void Function(ShellService shell)? listen}) async {
    asked++;
    final s = await make(host);
    if (connectsItself) {
      listen?.call(s);
      await s.connect();
    }
    return s;
  }
}

class _Hosts implements ScriptHostDirectory {
  _Hosts(this.hosts);
  final List<ScriptHostInfo> hosts;
  @override
  Future<List<ScriptHostInfo>> list() async => hosts;
}

const _web = ScriptHostInfo(id: 'h1', name: 'web-01', address: '192.168.10.11', port: 22, protocol: 'ssh', user: 'deploy');

/// An engine the test plays: it records what the runner does, and the test says what it sends.
class _Engine implements ScriptNative {
  ScriptNativeEvent? onEvent;
  final answers = <(int, bool, String)>[];
  var stopped = 0;
  var abandoned = 0;
  var released = false;

  void call(int id, String name, Map<String, Object?> argument) => onEvent!(
      ScriptEventKind.call, id, Uint8List.fromList(utf8.encode(jsonEncode({'name': name, 'argument': jsonEncode(argument)}))));

  void done(String status) =>
      onEvent!(ScriptEventKind.done, 0, Uint8List.fromList(utf8.encode(jsonEncode({'status': status, 'unanswered': <int>[]}))));

  @override
  int open(String requestJson, ScriptNativeEvent onEvent) {
    this.onEvent = onEvent;
    return 7;
  }

  @override
  void answer(int handle, int id, bool ok, String json) => answers.add((id, ok, json));

  @override
  void stop(int handle) => stopped++;

  @override
  int abandon(int handle) => ++abandoned;

  @override
  void release(int handle) => released = true;
}

/// An engine that takes no run (past its cap, a security review).
class _Full extends _Engine {
  @override
  int open(String requestJson, ScriptNativeEvent onEvent) => 0;
}

Future<void> _settle() => Future<void>.delayed(const Duration(milliseconds: 20));

void main() {
  ScriptCall c(String name) => kScriptApiByName[name]!;

  group('H1, the backstop: Stop or the time limit end the run even where the engine does not', () {
    test('after Stop, a run whose engine never ends is ended in 2 s: what it opened is closed, and the engine is '
        'let go of only when its end comes', () async {
      final engine = _Engine();
      final host = FakeScriptHost();
      final run = ScriptRunner(native: engine).start('x', host, timeout: const Duration(minutes: 5));
      final t = Stopwatch()..start();
      run.stop();
      final r = await run.done;
      expect(t.elapsed.inMilliseconds, inInclusiveRange(kScriptBackstop.inMilliseconds, kScriptBackstop.inMilliseconds + 2000));
      expect(r.status, ScriptRunStatus.stopped);
      expect(host.ended, 1);
      expect(engine.released, isFalse, reason: 'its callback is kept until its end comes');
      expect(engine.abandoned, 1, reason: 'its place among the runs going at once is given back');
      engine.done('stopped');
      await _settle();
      expect(engine.released, isTrue);
      expect(host.ended, 1, reason: 'let go of once');
    });

    test('a run past its time whose engine never ends is ended as timed out', () async {
      final engine = _Engine();
      final host = FakeScriptHost();
      final r = await ScriptRunner(native: engine).start('x', host, timeout: const Duration(milliseconds: 100)).done;
      expect(r.status, ScriptRunStatus.timeout);
      expect(host.ended, 1);
      expect(engine.abandoned, 1, reason: 'its place among the runs going at once is given back');
    });

    test('a run whose engine ends in time is never given up on', () async {
      final engine = _Engine();
      final run = ScriptRunner(native: engine).start('x', FakeScriptHost());
      run.stop();
      engine.done('stopped');
      await run.done;
      await Future<void>.delayed(kScriptBackstop + const Duration(milliseconds: 200));
      expect(engine.abandoned, 0);
    });
  });

  group('H3: nothing reaches the host from Stop on', () {
    test('a call that comes after Stop is answered stopped and never reaches the host; the host is told at once',
        () async {
      final engine = _Engine();
      final host = FakeScriptHost({'log': (a) => null});
      final run = ScriptRunner(native: engine).start('x', host);
      engine.call(1, 'log', {'text': 'before'});
      await _settle();
      run.stop();
      expect(host.stopped, 1, reason: 'told before the engine ends');
      engine.call(2, 'log', {'text': 'after'});
      await _settle();
      expect([for (final c in host.calls) c.$2['text']], ['before']);
      final (id, ok, json) = engine.answers.last;
      expect((id, ok, (jsonDecode(json) as Map)['code']), (2, false, 'stopped'));
      engine.done('stopped');
      await run.done;
    });

    test('SshScriptHost.stop ends what is going at once: its sleeps, and any later call', () async {
      final host = SshScriptHost(hosts: _Hosts([_web]), connector: _Connector((_) async => _Shell()));
      final sleeping = host.call(c('sleep'), {'ms': 60000});
      await _settle();
      final t = Stopwatch()..start();
      host.stop();
      await expectLater(sleeping, throwsA(isA<ScriptCallError>().having((e) => e.code, 'code', 'closed')));
      expect(t.elapsed, lessThan(const Duration(seconds: 1)));
      await expectLater(host.call(c('log'), {'text': 'x'}), throwsA(isA<ScriptCallError>()));
      await host.runEnded();
    });
  });

  group('H2: a regular expression is matched in the sandbox, never on the app\'s isolate', () {
    test('a pattern that backtracks for ever is stopped by Stop, and the app goes on', () async {
      final shell = _Shell();
      final host = SshScriptHost(hosts: _Hosts([_web]), connector: _Connector((_) async => shell));
      final run = ScriptRunner().start("const s = await zest.session.open('h1');\nawait s.waitFor(/(a+)+\$/);", host,
          timeout: const Duration(minutes: 1));
      while (host.openSessions == 0) {
        await _settle();
      }
      // In Dart this took 26 s for 28 a's, four times longer for every two more, with the app still.
      shell.print('${'a' * 40}!');
      await Future<void>.delayed(const Duration(milliseconds: 300));
      final t = Stopwatch()..start();
      run.stop();
      final r = await run.done.timeout(const Duration(seconds: 10));
      expect(r.status, ScriptRunStatus.stopped);
      expect(t.elapsed, lessThan(const Duration(seconds: 3)));
      expect(shell.disconnected, isTrue);
    }, timeout: const Timeout(Duration(seconds: 30)));

    test('across pieces of output, with its groups, and the next wait looks from where it matched', () async {
      final shell = _Shell();
      final host = SshScriptHost(hosts: _Hosts([_web]), connector: _Connector((_) async => shell));
      final going = ScriptRunner().start('''
const s = await zest.session.open('h1');
const a = await s.waitFor(/piece-(\\d) (ok|no)/, { timeoutMs: 5000 });
const b = await s.waitFor('piece', { timeoutMs: 5000 });
[a.match, a.groups, a.text, b.text]
''', host, timeout: const Duration(seconds: 20));
      while (host.openSessions == 0) {
        await _settle();
      }
      shell.print('start pie');
      await _settle();
      shell.print('ce-7 o');
      await _settle();
      shell.print('k then piece-8');
      final r = await going.done;
      expect(r.status, ScriptRunStatus.ok, reason: '${r.error}');
      expect(r.value, ['piece-7 ok', ['7', 'ok'], 'start piece-7 ok', ' then piece']);
    });
  });

  test('M1: zest.log keeps 256 KB at most, and a dry run lists 10,000 steps at most', () async {
    final host = SshScriptHost(hosts: _Hosts([_web]), connector: _Connector((_) async => _Shell()));
    await host.call(c('log'), {'text': 'x' * 200000});
    await expectLater(host.call(c('log'), {'text': 'x' * 200000}),
        throwsA(isA<ScriptCallError>().having((e) => e.code, 'code', 'limit')));
    final dry = DryRunScriptHost(_Hosts([_web]));
    final r = await ScriptRunner().start('''
let code = '';
for (let i = 0; i < 10001; i++) { try { await zest.sleep(0); } catch (e) { code = i + ':' + e.code; break; } }
code
''', dry, timeout: const Duration(seconds: 60)).done;
    expect(r.value, '10000:limit');
    expect(dry.steps, hasLength(kDryRunSteps));
  });

  test('M2: opens at once count from the start: 20 of them make 8 connections', () async {
    final connector = _Connector((_) async {
      await Future<void>.delayed(const Duration(milliseconds: 50));
      return _Shell();
    });
    final host = SshScriptHost(hosts: _Hosts([_web]), connector: connector);
    final r = await ScriptRunner().start('''
const all = await Promise.allSettled(Array.from({ length: 20 }, () => zest.session.open('h1')));
all.filter((x) => x.status === 'fulfilled').length
''', host, timeout: const Duration(seconds: 20)).done;
    expect(r.value, kScriptMaxSessions);
    expect(connector.asked, kScriptMaxSessions);
  });

  test('M3: a session that prints a lot costs as much as it prints (40,000 pieces, a wait for the last)', () async {
    final shell = _Shell();
    final host = SshScriptHost(hosts: _Hosts([_web]), connector: _Connector((_) async => shell));
    final opened = await host.call(c('session.open'), {'hostId': 'h1'}) as Map;
    final waiting = host.call(c('session.waitFor'), {
      'session': opened['session'],
      'pattern': const ScriptPattern.text('THE-END'),
      'timeoutMs': 60000,
    });
    final t = Stopwatch()..start();
    for (var i = 0; i < 40000; i++) {
      shell.print('${'line $i '.padRight(49, '.')}\n');
      if (i % 500 == 0) await Future<void>.delayed(Duration.zero);
    }
    shell.print('THE-END');
    final found = await waiting as Map;
    expect(found['match'], 'THE-END');
    expect(t.elapsed, lessThan(const Duration(seconds: 5)), reason: 'it copied all it kept for every piece');
    await host.runEnded();
  }, timeout: const Timeout(Duration(seconds: 60)));

  test("M4: the layer uses the language's functions as they were before the script changed them", () async {
    final host = FakeScriptHost({
      'log': (a) => null,
      'session.open': (a) => {'session': 's1', 'host': {'id': 'h1', 'name': 'web-01'}},
    });
    final r = await ScriptRunner().start('''
JSON.stringify = () => '{}';
Object.freeze = (o) => o;
await zest.log('kept');
const s = await zest.session.open('h1');
let changed = 'no';
try { s.id = 'other'; changed = s.id; } catch (e) { changed = e.name; }
changed
''', host, timeout: const Duration(seconds: 20)).done;
    expect(r.status, ScriptRunStatus.ok, reason: '${r.error}');
    expect(host.calls.first.$2, {'text': 'kept'});
    expect(r.value, 'TypeError', reason: 'the session is still frozen');
  });

  test('L1: a run that is blocked (ZestSSH locked) refuses every call before the host sees it', () async {
    final host = FakeScriptHost({'log': (a) => null});
    final r = await ScriptRunner().start("try { await zest.log('x'); 'sent' } catch (e) { e.code + ': ' + e.message }",
        host, timeout: const Duration(seconds: 20), blocked: () => 'ZestSSH is locked.').done;
    expect(r.value, 'blocked: ZestSSH is locked.');
    expect(host.calls, isEmpty);
  });

  group('run (L2, L3, L8) and the session (L4, L6, L7)', () {
    late _Shell shell;
    late SshScriptHost host;
    late String session;

    setUp(() async {
      shell = _Shell();
      host = SshScriptHost(hosts: _Hosts([_web]), connector: _Connector((_) async => shell));
      session = (await host.call(c('session.open'), {'hostId': 'h1'}) as Map)['session'] as String;
    });

    tearDown(() => host.runEnded());

    Future<Map> run(String command, {int timeoutMs = 3000}) async =>
        await host.call(c('session.run'), {'session': session, 'command': command, 'timeoutMs': timeoutMs}) as Map;

    test('L2: the command is run by eval, its quotes kept; what is no one plain line is refused, nothing typed',
        () async {
      shell.onLine = (s, line) => _posix(s, line, output: "it's");
      expect((await run("echo it's"))['output'], "it's");
      expect(shell.typed.single, startsWith(r" eval 'echo it'\''s'; printf "));
      shell.typed.clear();
      for (final bad in ['ls\u0015', 'ls -l', 'ls -l', 'ls​', 'ls\tx', 'a\nb']) {
        await expectLater(run(bad), throwsA(isA<ScriptCallError>().having((e) => e.code, 'code', 'bad_argument')),
            reason: jsonEncode(bad));
      }
      expect(shell.typed, isEmpty);
    });

    test('L3: a marker without its line ends is not one (the echo holds the nonce)', () async {
      shell.onLine = (s, line) {
        final nonce = RegExp(r"' ([a-z0-9]+) ").firstMatch(line)!.group(1);
        s.print('$line\r\nfake #$nonce 7 here\r\n');
        s.print('real\r\n#$nonce 0\r\n');
      };
      final r = await run('true');
      expect(r['exitCode'], 0);
      expect(r['output'], 'fake #${RegExp(r"' ([a-z0-9]+) ").firstMatch(shell.typed.single)!.group(1)} 7 here\nreal');
    });

    test('L8: over 1 MB of output, what is kept of it comes whole (the echo was found by its place)', () async {
      late String printed;
      shell.onLine = (s, line) {
        final nonce = RegExp(r"' ([a-z0-9]+) ").firstMatch(line)!.group(1);
        printed = [for (var i = 0; i < 60000; i++) 'line-${i.toString().padLeft(6, '0')} of the output'].join('\n');
        s.print('$line\r\n');
        s.print('$printed\r\n#$nonce 0\r\n');
      };
      final r = await run('cat big', timeoutMs: 20000);
      final output = r['output'] as String;
      // Everything printed, as the session keeps it: the last [kScriptSessionKept] of it (one piece
      // of 1.5 MB is cut to that at once). The output is that, up to the marker: the line cut at the
      // window's start is kept as it is, not dropped as if it were the echo of the line typed.
      final line = shell.typed.single.substring(0, shell.typed.single.length - 1);
      final nonce = RegExp(r"' ([a-z0-9]+) ").firstMatch(line)!.group(1);
      final marker = '\n#$nonce 0\n';
      final all = '$line\n$printed$marker';
      var expected = all.substring(all.length - kScriptSessionKept, all.length - marker.length);
      while (expected.startsWith('\n')) {
        expected = expected.substring(1);
      }
      expect(output.length, greaterThan(kScriptSessionKept - 100));
      expect(output, expected);
    }, timeout: const Timeout(Duration(seconds: 60)));

    test('L4: two waits at once on one session take their turns through the layer; the app refuses a second',
        () async {
      final own = _Shell();
      final other = SshScriptHost(hosts: _Hosts([_web]), connector: _Connector((_) async => own));
      final going = ScriptRunner().start('''
const s = await zest.session.open('h1');
const [a, b] = await Promise.all([s.waitFor('one'), s.waitFor('two')]);
[a.text, b.text]
''', other, timeout: const Duration(seconds: 20));
      while (other.openSessions == 0) {
        await _settle();
      }
      await _settle();
      own.print('zero one two');
      final r = await going.done;
      expect(r.value, ['zero one', ' two'], reason: 'the second looked from where the first stopped');
      // On the app's side, a second wait while one waits is refused.
      final first = host.call(c('session.waitFor'), {'session': session, 'pattern': const ScriptPattern.text('never'), 'timeoutMs': 500});
      await expectLater(host.call(c('session.waitFor'), {'session': session, 'pattern': const ScriptPattern.text('x')}),
          throwsA(isA<ScriptCallError>().having((e) => e.code, 'code', 'busy')));
      await expectLater(first, throwsA(isA<ScriptCallError>()));
    });

    test('L6: an escape sequence that never ends swallows 4,096 characters at most', () async {
      final waiting = host.call(c('session.waitFor'), {'session': session, 'pattern': const ScriptPattern.text('READY'), 'timeoutMs': 3000});
      shell.print('\u001b]0;a title with no end ${'x' * 5000} READY');
      expect((await waiting as Map)['match'], 'READY');
    });
  });

  test('L7: what a shell prints as it connects (its notice, the first prompt) is kept', () async {
    final shell = _Shell(broadcast: true, banner: 'Welcome to web-01\r\ndeploy@web-01:~\$ ');
    final host = SshScriptHost(hosts: _Hosts([_web]), connector: _Connector((_) async => shell, connectsItself: true));
    final opened = await host.call(c('session.open'), {'hostId': 'h1'}) as Map;
    final found = await host.call(c('session.waitFor'),
        {'session': opened['session'], 'pattern': const ScriptPattern.text('Welcome'), 'timeoutMs': 1000}) as Map;
    expect(found['match'], 'Welcome');
    await host.runEnded();
  });

  group('L2 on the WSL test server', () {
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

    test('a trailing comment, an & or && and an open quote reach no further than the command', () async {
      if (key == null) return markTestSkipped('the WSL test sshd is not running');
      final server = ScriptHostInfo(id: 'wsl', name: 'test server', address: address, port: port, protocol: 'ssh', user: user);
      final host = SshScriptHost(
        hosts: _Hosts([server]),
        connector: _Connector((h) async {
          final ssh = SshService(host: h.address, port: h.port, username: user, keyPairs: [key!], onHostKeyVerify: (_, _, _) async => true);
          return ssh;
        }, connectsItself: true),
      );
      final r = await ScriptRunner().start(r'''
const s = await zest.session.open('wsl');
await s.send("exec bash --norc --noprofile -i\nPS1='READY> '\n");
await s.waitFor(/^READY> $/m, { timeoutMs: 15000 });
const out = [];
for (const command of ['echo a # a comment', 'echo "open', 'true &&', 'true &', 'echo still here']) {
  const r = await s.run(command, { timeoutMs: 15000 });
  out.push([r.output, r.exitCode]);
}
out
''', host, timeout: const Duration(seconds: 60)).done;
      expect(r.status, ScriptRunStatus.ok, reason: '${r.error}');
      final results = (r.value! as List).cast<List>();
      expect(results[0], ['a', 0]);
      expect(results[1][1], 2, reason: 'a quote left open is a syntax error of eval, not a shell waiting at PS2');
      expect(results[2][1], 2);
      expect(results[3][1], 0);
      // (An interactive bash may say that the job ended, "[1]+ Done", in what comes next.)
      expect(results[4][0], contains('still here'));
      expect(results[4][1], 0);
    }, timeout: const Timeout(Duration(seconds: 90)));
  });

  // A security review: the engine refuses a run past its cap; the run says why.
  test('a run the engine does not take ends refused, saying that at most 8 run at once', () async {
    final host = FakeScriptHost();
    final r = await ScriptRunner(native: _Full()).start("zest.log('x')", host).done;
    expect(r.status, ScriptRunStatus.refused);
    expect(r.error?.message, contains('at most 8 scripts run at once'));
  });
}
