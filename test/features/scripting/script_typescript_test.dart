import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:zest_native/script.dart';
import 'package:zestssh/features/scripting/crt_layer.dart';
import 'package:zestssh/features/scripting/script_api.dart';
import 'package:zestssh/features/scripting/script_approvals.dart';
import 'package:zestssh/features/scripting/script_host.dart';
import 'package:zestssh/features/scripting/script_language.dart';
import 'package:zestssh/features/scripting/script_plan.dart';
import 'package:zestssh/features/scripting/script_runner.dart';
import 'package:zestssh/features/scripting/script_runs.dart';

import 'script_test_support.dart';

/// TypeScript scripts (5.0): a script says its language on a line, `// zest-language: typescript`;
/// the engine takes its types out (every line and column kept) and runs the rest. It goes through
/// the same dry run, plan, approvals and run as JavaScript, every guard as it is: these tests run a
/// TypeScript script and its JavaScript twin side by side on the real engine. Hosts are made up.

/// A disk check, typed.
const _ts = '''// zest-language: typescript
interface Disk { output: string; exitCode: number }
type Host = { id: string; name: string };
const [web]: Host[] = await zest.hosts.list({ query: "web-01" });
const s = await zest.session.open(web.id);
await s.waitFor(/[\$#] \$/m);
const r: Disk = await s.run("df -h /", { timeoutMs: 5000 }) as Disk;
await s.send("sudo systemctl restart nginx\\n");
if (r!.exitCode !== 0) zest.fail(`df failed on \${web.name satisfies string}`);
console.log(r.output);
await s.close();
<number>r.exitCode
''';

/// The same, with its types left out by hand.
const _js = '''// zest-language: javascript
const [web] = await zest.hosts.list({ query: "web-01" });
const s = await zest.session.open(web.id);
await s.waitFor(/[\$#] \$/m);
const r = await s.run("df -h /", { timeoutMs: 5000 });
await s.send("sudo systemctl restart nginx\\n");
if (r.exitCode !== 0) zest.fail(`df failed on \${web.name}`);
console.log(r.output);
await s.close();
r.exitCode
''';

/// A run's engine request, kept ([RustScriptNative] otherwise).
class _Kept implements ScriptNative {
  final requests = <Map<String, Object?>>[];
  final _real = RustScriptNative();

  @override
  int open(String request, ScriptNativeEvent onEvent) {
    requests.add(jsonDecode(request) as Map<String, Object?>);
    return _real.open(request, onEvent);
  }

  @override
  void answer(int handle, int id, bool ok, String json) => _real.answer(handle, id, ok, json);

  @override
  void stop(int handle) => _real.stop(handle);

  @override
  int abandon(int handle) => _real.abandon(handle);

  @override
  void release(int handle) => _real.release(handle);
}

void main() {
  /// [source] run as the person runs a script: its dry run's plan approved, every question answered
  /// yes and kept, on [kWeb] through a shell that answers df.
  Future<({ScriptRunOutcome outcome, ScriptPlan plan, List<ScriptCommandQuestion> asked, List<String> typed, List<String> output})>
      runAsThePerson(String source) async {
    final shell = ScriptedShell()..onLine = (sh, line) => answerRun(sh, line, output: '/dev/sda1 41%');
    shell.print(kPrompt);
    late ScriptPlan plan;
    final asked = <ScriptCommandQuestion>[];
    final output = <String>[];
    final outcome = await ScriptRuns(isLocked: () => false).run(
      source,
      hosts: TestHosts([kWeb]),
      connector: TestConnector((_) async => shell),
      askEveryCommand: true,
      approvePlan: (p, _) async {
        plan = p;
        return true;
      },
      ask: (q) async {
        asked.add(q);
        return true;
      },
      onOutput: output.add,
    );
    return (outcome: outcome, plan: plan, asked: asked, typed: shell.typed, output: output);
  }

  test('a TypeScript script goes through the same plan and questions as its JavaScript twin, with the same results',
      () async {
    final t = await runAsThePerson(_ts);
    final j = await runAsThePerson(_js);
    expect(t.outcome.result!.status, ScriptRunStatus.ok, reason: '${t.outcome.result!.error}');
    expect(j.outcome.result!.status, ScriptRunStatus.ok, reason: '${j.outcome.result!.error}');
    // The plan: the same hosts and steps, in order.
    expect(t.plan.hosts, ['web-01 (192.168.10.11)']);
    expect(t.plan.hosts, j.plan.hosts);
    expect([for (final s in t.plan.steps) (s.hostName, s.text, s.runs)], [for (final s in j.plan.steps) (s.hostName, s.text, s.runs)]);
    expect([for (final s in t.plan.steps) s.text], ['df -h /', 'sudo systemctl restart nginx\n']);
    expect(t.plan.endedEarly, isNull);
    // The questions while it runs, the typing, what it printed and its value.
    expect([for (final q in t.asked) (q.hostName, q.text, q.runs)], [for (final q in j.asked) (q.hostName, q.text, q.runs)]);
    expect(t.asked, isNotEmpty);
    expect(t.typed.where((x) => x.contains('df -h /')), isNotEmpty);
    expect(t.typed.length, j.typed.length);
    expect(t.output, j.output);
    expect(t.output.join('\n'), contains('/dev/sda1 41%'));
    expect(t.outcome.result!.value, 0);
    expect(t.outcome.result!.value, j.outcome.result!.value);
    // Its record keeps the script's own text (its mark), the language line in it.
    expect(t.outcome.record.toJson()['script_sha256'], isNot(j.outcome.record.toJson()['script_sha256']));
  });

  test('the engine is told the language only for TypeScript, so an older engine never sees a word it does not know',
      () async {
    final kept = _Kept();
    final runner = ScriptRunner(native: kept);
    final dry = DryRunScriptHost(TestHosts([kWeb]));
    expect((await runner.start('1 + 1', dry).done).value, 2);
    expect((await runner.start('// zest-language: javascript\n1 + 1', dry).done).value, 2);
    expect((await runner.start('// zest-language: typescript\n(1 as number) + 1', dry).done).value, 2);
    expect([for (final r in kept.requests) r['language']], [null, null, 'typescript']);
  });

  test("a TypeScript script's error points at the line and column the person wrote", () async {
    const ts = '// zest-language: typescript\n'
        'interface Opts {\n'
        '  port: number;\n'
        '}\n'
        'const o: Opts = { port: 22 };\n'
        'const n: number = (o as any).missing.deeper;\n';
    const js = '// zest-language: javascript\n'
        '\n'
        '\n'
        '\n'
        'const o = { port: 22 };\n'
        // Its twin as the person would write it on the same columns.
        'const n         = (o       ).missing.deeper;\n';
    final dry = DryRunScriptHost(TestHosts([kWeb]));
    final t = await ScriptRunner().start(ts, dry).done;
    final j = await ScriptRunner().start(js, dry).done;
    expect(t.status, ScriptRunStatus.error);
    expect(t.error!.name, 'TypeError');
    expect(t.error!.line, 6);
    expect((t.error!.line, t.error!.column), (j.error!.line, j.error!.column));
    expect(t.error!.stack, contains('script.ts:6'));
  });

  test('TypeScript that would need compiling, or does not parse, ends the dry run saying where; nothing connects',
      () async {
    for (final (source, line, words) in [
      ('// zest-language: typescript\nlet a = 1;\nenum Color { Red }\n', 3, 'enum'),
      ('// zest-language: typescript\nclass P {\n  constructor(private x: number) {}\n}\n', 3, 'constructor parameter'),
      ('// zest-language: typescript\nlet a: = 1;\n', 2, ''),
      ('// zest-language: typescript\nconst el = <div>hi</div>;\n', 2, ''),
    ]) {
      final shell = ScriptedShell();
      final connector = TestConnector((_) async => shell);
      var planned = false;
      final outcome = await ScriptRuns(isLocked: () => false).run(
        source,
        hosts: TestHosts([kWeb]),
        connector: connector,
        approvePlan: (p, _) async {
          planned = true;
          expect(p.endedEarly, contains('SyntaxError'), reason: source);
          expect(p.endedEarly, contains('line $line'), reason: source);
          expect(p.endedEarly, contains(words), reason: source);
          expect(p.sendsAnything, isFalse);
          return true;
        },
        ask: (_) async => true,
      );
      expect(planned, isTrue, reason: 'the plan is still shown, saying what is wrong');
      expect(outcome.result!.status, ScriptRunStatus.error, reason: source);
      expect(outcome.result!.error!.line, line, reason: source);
      expect(connector.asked, 0, reason: 'nothing opened: $source');
      expect(shell.typed, isEmpty);
    }
  });

  test('a script in a language this ZestSSH does not run is refused, as one of a newer API version is', () async {
    final dry = DryRunScriptHost(TestHosts([kWeb]));
    final r = await ScriptRunner().start("// zest-language: ruby\nputs 'x'", dry).done;
    expect(r.status, ScriptRunStatus.refused);
    expect(r.error!.message, contains('"ruby"'));
    expect(r.error!.message, contains('newer ZestSSH'));
    expect(dry.steps, isEmpty);
  });

  test("zest.d.ts is TypeScript the engine reads, and a script written against it runs", () async {
    // The declarations alone are all types: they blank out to nothing that runs.
    final declarations = scriptApiDeclarations();
    final dry = DryRunScriptHost(TestHosts([kWeb]));
    final alone = await ScriptRunner().start('$kTypeScriptLine\n$declarations\n"read"', dry).done;
    expect(alone.status, ScriptRunStatus.ok, reason: '${alone.error}');
    expect(alone.value, 'read');
    // The TypeScript starter, with the declarations before it, runs its dry run to its end.
    final starter = scriptStarter(ScriptLanguage.typescript);
    final both = await ScriptRunner().start('$starter\n$declarations', dry).done;
    expect(both.status, ScriptRunStatus.ok, reason: '${both.error}');
    expect([for (final s in dry.steps) s.call], containsAllInOrder(['hosts.list', 'session.open', 'session.run', 'session.close']));
  });

  test('all language starters run as their language, and the recorder\'s JavaScript runs as TypeScript too', () async {
    for (final language in ScriptLanguage.values) {
      final dry = DryRunScriptHost(TestHosts([kWeb]));
      final isCrtLanguage = language == ScriptLanguage.jscript || language == ScriptLanguage.python;
      final r = await ScriptRunner()
          .start(
            scriptStarter(language),
            dry,
            extraCalls: isCrtLanguage ? kCrtCompatCallsByName : const {},
            allowExtraLanguages: true,
          )
          .done;
      expect(r.status, ScriptRunStatus.ok, reason: '$language: ${r.error}');
      expect(scriptLanguageOf(scriptStarter(language)), language);
      if (isCrtLanguage) {
        expect(
          [for (final s in dry.steps) s.call],
          containsAllInOrder(['crt.session.connect', 'crt.screen.send', 'crt.screen.waitForString']),
        );
      } else {
        expect([for (final s in dry.steps) s.call], ['hosts.list', 'session.open', 'session.run', 'session.close']);
      }
    }
    const recorded = '// zest-api: 1\nconst [web] = await zest.hosts.list({ query: "web-01" });\n'
        'const s = await zest.session.open(web.id);\nawait s.waitFor("deploy@web-01:~\$");\n'
        'await s.send("uptime\\n");\n';
    final asJs = DryRunScriptHost(TestHosts([kWeb]));
    final asTs = DryRunScriptHost(TestHosts([kWeb]));
    await ScriptRunner().start(recorded, asJs).done;
    await ScriptRunner().start(withScriptLanguage(recorded, ScriptLanguage.typescript), asTs).done;
    expect([for (final s in asTs.steps) (s.call, s.detail)].toString(), [for (final s in asJs.steps) (s.call, s.detail)].toString());
  });
}
