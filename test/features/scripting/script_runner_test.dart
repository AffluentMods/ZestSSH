import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/features/scripting/script_api.dart';
import 'package:zestssh/features/scripting/script_host.dart';
import 'package:zestssh/features/scripting/script_runner.dart';

/// Scripts on the built-in JavaScript engine (5.0, step 1: packages/zest_native's feature
/// `script`), their calls checked against the API table and answered by a fake host.
void main() {
  final runner = ScriptRunner();

  /// A fake that answers every call of the table.
  FakeScriptHost fake({Duration? waitTakes}) => FakeScriptHost({
        'hosts.list': (a) => [
              {'id': 'h1', 'name': 'web-01', 'address': '10.50.0.11', 'port': 22, 'user': 'deploy', 'protocol': 'ssh', 'group': null, 'tags': ['prod']},
            ],
        'session.open': (a) => {
              'session': 's1',
              'host': {'id': a['hostId'], 'name': 'web-01'},
            },
        'session.send': (a) => {'sent': (a['text'] as String).length},
        // A regular expression's wait: the text so far, which the layer matches in the sandbox.
        'session.waitFor': (a) async {
          if (waitTakes != null) await Future<void>.delayed(waitTakes);
          return {'at': 100, 'text': r'deploy@web-01:~$ ', 'closed': false};
        },
        'session.next': (a) => {'at': a['after'], 'text': '', 'closed': false},
        'session.take': (a) => null,
        'session.read': (a) => 'line one\nline two',
        'session.run': (a) => {'output': 'up 3 days', 'exitCode': 0},
        'session.close': (a) => null,
        'sleep': (a) => null,
        'log': (a) => null,
        'fail': (a) => null,
      });

  Future<ScriptRunResult> run(String source, ScriptHost host, {Duration timeout = const Duration(seconds: 20)}) =>
      runner.start(source, host, timeout: timeout).done;

  // A security review, through the engine the app runs (packages/zest_native,
  // built by the app's hook): QuickJS-ng 0.16 aborted the whole app on the first script; a promise
  // fan-out and a fill over a typed array's prototype ran past the time limit for good.
  test('the engine the app runs: a WeakMap keyed by a symbol ends well; a fan-out and a fill end at the limit',
      () async {
    final weak = await run(
        "const m = new WeakMap(); const k = {}; let s = Symbol('a'); m.set(k, s); m.set(s, 1); s = null;\n"
        'globalThis.keep = [m, k]; 1',
        fake());
    expect((weak.status, weak.value), (ScriptRunStatus.ok, 1));
    for (final source in [
      'function f() { Promise.resolve().then(f); Promise.resolve().then(f); }\nf();\nawait new Promise(() => {});',
      "const o = Object.create(new Uint8Array(0));\nObject.defineProperty(o, 'length', { value: 2 ** 53 - 1 });\n"
          'Array.prototype.fill.call(o, 0)',
    ]) {
      final clock = Stopwatch()..start();
      final r = await run(source, fake(), timeout: const Duration(milliseconds: 300));
      expect(r.status, ScriptRunStatus.timeout, reason: source);
      expect(clock.elapsed, lessThan(const Duration(seconds: 2)), reason: source);
    }
  });

  test('a script uses every call of the table through zest, each reaching the host as the table says', () async {
    final host = fake();
    final r = await run('''
const [web] = await zest.hosts.list({ query: 'web' });
const s = await zest.session.open(web.id);
await s.send('ls\\n');
const w = await s.waitFor(/[\$#] \$/m, { timeoutMs: 5000 });
const text = await s.read({ lines: 10 });
const { output, exitCode } = await s.run('uptime', { timeoutMs: 9000 });
await s.close();
await zest.sleep(5);
await zest.log('done with ' + s.host.name);
[web.name, s.id, w.match, text.split('\\n').length, output, exitCode]
''', host);
    expect(r.status, ScriptRunStatus.ok, reason: '${r.error}');
    expect(r.value, ['web-01', 's1', r'$ ', 2, 'up 3 days', 0]);
    expect([for (final c in host.calls) c.$1], [
      'hosts.list', 'session.open', 'session.send', 'session.waitFor', 'session.take', 'session.read', 'session.run',
      'session.close', 'sleep', 'log',
    ]);
    // Where the expression matched, in all the session printed: the wait's text began at 100.
    expect(host.calls.firstWhere((c) => c.$1 == 'session.take').$2, {'session': 's1', 'to': 117});
    final args = {for (final c in host.calls) c.$1: c.$2};
    expect(args['hosts.list'], {'query': 'web'});
    expect(args['session.open'], {'hostId': 'h1'});
    expect(args['session.send'], {'session': 's1', 'text': 'ls\n'});
    final pattern = args['session.waitFor']!['pattern']! as ScriptPattern;
    expect((pattern.source, pattern.flags), (r'[$#] $', 'm'));
    expect(args['session.waitFor']!['timeoutMs'], 5000);
    expect(args['session.read'], {'session': 's1', 'lines': 10});
    expect(args['session.run'], {'session': 's1', 'command': 'uptime', 'timeoutMs': 9000});
    expect(args['sleep'], {'ms': 5});
    expect(host.ended, 1, reason: 'the host lets go when the run ends');
  });

  test('zest holds the calls of the table and nothing else, and the bridge is not reachable', () async {
    final r = await run('''
const own = (o, prefix) => Object.keys(o).flatMap((k) => typeof o[k] === 'function' ? [prefix + k]
  : (o[k] && typeof o[k] === 'object' ? own(o[k], prefix + k + '.') : []));
const s = await zest.session.open('h1');
[own(zest, ''), Object.keys(s).filter((k) => typeof s[k] === 'function').map((k) => 'session.' + k),
 typeof __zestCall, typeof globalThis.__zestCall, Object.isFrozen(zest), Object.isFrozen(zest.hosts), Object.isFrozen(s)]
''', fake());
    expect(r.status, ScriptRunStatus.ok, reason: '${r.error}');
    final v = r.value! as List;
    final surface = {...(v[0] as List).cast<String>(), ...(v[1] as List).cast<String>()};
    expect(surface, {for (final c in kScriptApi) if (c.forScripts) c.name});
    expect(v.sublist(2), ['undefined', 'undefined', true, true, true]);
  });

  test('arguments the table does not allow are refused before the host sees them', () async {
    final host = fake();
    final r = await run('''
const tries = [
  () => zest.sleep('soon'),
  () => zest.sleep(-1),
  () => zest.sleep(1.5),
  () => zest.hosts.list({ query: 7 }),
  () => zest.session.open(),
  () => zest.log({ not: 'text' }),
];
const codes = [];
for (const t of tries) { try { await t(); codes.push('ok'); } catch (e) { codes.push(e.name + ':' + e.code); } }
codes
''', host);
    expect(r.status, ScriptRunStatus.ok, reason: '${r.error}');
    expect(r.value, List.filled(6, 'ZestError:bad_argument'));
    expect(host.calls, isEmpty);
  });

  test("a host's refusal reaches the script with its code; any other failure is said without its text", () async {
    final host = FakeScriptHost({
      'session.open': (a) => throw const ScriptCallError('unknown_host', 'zest.session.open(hostId): no host has that id.'),
      'hosts.list': (a) => throw StateError('password hunter2 rejected by db-07.example.com'),
    });
    final r = await run('''
const said = [];
try { await zest.session.open('nope'); } catch (e) { said.push(e.code, e.message); }
try { await zest.hosts.list(); } catch (e) { said.push(e.code, e.message); }
said
''', host);
    expect(r.status, ScriptRunStatus.ok, reason: '${r.error}');
    final said = (r.value! as List).cast<String>();
    expect(said.sublist(0, 2), ['unknown_host', 'zest.session.open(hostId): no host has that id.']);
    expect(said[2], 'failed');
    expect(said[3], isNot(contains('hunter2')));
    expect(said[3], isNot(contains('example.com')));
  });

  test('zest.fail ends the run as failed with its message, and the host is told', () async {
    final host = fake();
    final r = await run("await zest.log('before');\nzest.fail('the disk is full');\nawait zest.log('never');", host);
    expect(r.status, ScriptRunStatus.error);
    expect(r.error!.name, 'ZestFailure');
    expect(r.error!.message, 'the disk is full');
    expect(r.error!.line, 2);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect([for (final c in host.calls) c.$1], ['log', 'fail']);
  });

  test('a script error says where; console output comes back line by line', () async {
    final lines = <String>[];
    final r = await runner
        .start("console.log('one');\nconsole.log('two', 2);\nnull.x;", fake(), onOutput: lines.add)
        .done;
    expect(r.status, ScriptRunStatus.error);
    expect(r.error!.name, 'TypeError');
    expect(r.error!.line, 3);
    expect(r.output, ['one', 'two 2']);
    expect(lines, ['one', 'two 2']);
  });

  test('a run stopped from Dart ends within 100 ms, also while a call is waiting; its host lets go', () async {
    for (final source in ['while (true) {}', "const s = await zest.session.open('h1');\nawait s.waitFor('never');"]) {
      final host = fake(waitTakes: const Duration(hours: 1));
      final run = runner.start(source, host, timeout: const Duration(minutes: 1));
      await Future<void>.delayed(const Duration(milliseconds: 150));
      final stopped = Stopwatch()..start();
      run.stop();
      final r = await run.done;
      expect(r.status, ScriptRunStatus.stopped, reason: source);
      expect(stopped.elapsedMilliseconds, lessThan(150), reason: source);
      expect(host.ended, 1);
    }
  });

  test('a run past its time ends as timeout, busy or waiting', () async {
    final busy = await run('while (true) {}', fake(), timeout: const Duration(milliseconds: 300));
    expect(busy.status, ScriptRunStatus.timeout);
    final waiting = await run('await zest.sleep(60000);', FakeScriptHost({'sleep': (a) => Completer<void>().future}),
        timeout: const Duration(milliseconds: 300));
    expect(waiting.status, ScriptRunStatus.timeout);
  });

  test('two runs at once each get their own answers and do not see each other', () async {
    final a = FakeScriptHost({'log': (a) => Future<void>.delayed(const Duration(milliseconds: 200)), 'sleep': (a) => null});
    final b = FakeScriptHost({'log': (a) => null, 'sleep': (a) => null});
    final first = runner.start("globalThis.mine = 'a';\nawait zest.log('from a');\nmine", a).done;
    final second = runner.start("await zest.log('from b');\ntypeof globalThis.mine", b).done;
    final results = await Future.wait([first, second]);
    expect(results[0].value, 'a');
    expect(results[1].value, 'undefined');
    expect(a.calls.single.$2, {'text': 'from a'});
    expect(b.calls.single.$2, {'text': 'from b'});
  });

  test('a script of more than 1 MB is refused, and nothing is asked of the host', () async {
    final host = fake();
    final r = await run('//${'a' * (1 << 20)}\n1', host);
    expect(r.status, ScriptRunStatus.refused);
    expect(host.calls, isEmpty);
  });
}
