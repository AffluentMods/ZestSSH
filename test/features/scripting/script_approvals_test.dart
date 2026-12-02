import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zest_native/script.dart';
import 'package:zestssh/features/scripting/script_approvals.dart';
import 'package:zestssh/features/scripting/script_host.dart' show DryRunStep;
import 'package:zestssh/features/scripting/script_plan.dart';
import 'package:zestssh/features/scripting/script_record.dart';
import 'package:zestssh/features/scripting/script_runner.dart';
import 'package:zestssh/features/scripting/script_runs.dart';
import 'package:zestssh/features/scripting/ssh_script_host.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/security_providers.dart';

import 'script_test_support.dart';

/// The questions a script run asks while it runs (5.0, step 2): what the dangerous command check
/// flags, or every command where the run says so; a No fails that call with refused and the
/// script goes on; no answer in time is a No; Stop, the run's time limit and ZestSSH locking
/// answer a waiting question No. And the run as ScriptRuns starts it: its plan first, Cancel runs
/// nothing, a locked app starts none, and locking stops it.
void main() {
  late ScriptedShell shell;
  late TestConnector connector;

  setUp(() {
    shell = ScriptedShell()..onLine = answerRun;
    shell.print(kPrompt);
    connector = TestConnector((_) async => shell);
  });

  /// Runs [source] on web-01 with [approvals] answering, and gives its result and record.
  Future<(ScriptRunResult, ScriptRunRecord)> run(String source, ScriptApprovals approvals,
      {Duration timeout = const Duration(seconds: 30), void Function(ScriptRun run)? started}) async {
    final record = ScriptRunRecord(source: source);
    final host = SshScriptHost(hosts: TestHosts([kWeb]), connector: connector, approvals: approvals);
    final going = ScriptRunner().start(source, host, timeout: timeout, record: record);
    started?.call(going);
    return (await going.done, record);
  }

  const risky = "const s = await zest.session.open('h1');\n";

  test('a command the dangerous command check flags is asked about, with its host and its text; yes types it',
      () async {
    final asked = <ScriptCommandQuestion>[];
    final (r, record) = await run(
      "${risky}await s.send('ls\\n');\nawait s.run('rm -rf /var/www', { timeoutMs: 5000 });\n'done'",
      ScriptApprovals(ask: (q) async {
        asked.add(q);
        return true;
      }),
    );
    expect(r.status, ScriptRunStatus.ok, reason: '${r.error}');
    expect(asked, hasLength(1), reason: 'ls is not flagged, and is not asked about');
    expect(asked.single.hostName, 'web-01');
    expect(asked.single.text, 'rm -rf /var/www');
    expect(asked.single.runs, isTrue);
    expect(asked.single.why, ScriptApprovalWhy.flagged);
    expect(asked.single.dangers, isNotEmpty);
    expect(shell.typed.where((t) => t.contains('rm -rf /var/www')), hasLength(1));
    final note = record.calls.firstWhere((c) => c.call == 'session.run');
    expect(note.approval!.toJson(), containsPair('answer', 'yes'));
    expect(note.approval!.why, ScriptApprovalWhy.flagged);
  });

  test('a No fails that call with code refused, types nothing, and the script goes on', () async {
    final (r, record) = await run(
      "${risky}let code = '';\ntry { await s.send('shutdown -h now\\n'); } catch (e) { code = e.code; }\n"
      "const after = await s.run('echo next', { timeoutMs: 5000 });\n[code, after.exitCode]",
      ScriptApprovals(ask: (q) async => false),
    );
    expect(r.status, ScriptRunStatus.ok, reason: '${r.error}');
    expect(r.value, ['refused', 0]);
    expect(shell.typed.join(), isNot(contains('shutdown')));
    final note = record.calls.firstWhere((c) => c.call == 'session.send');
    expect(note.outcome, 'refused');
    expect(note.approval!.answer, ScriptApprovalAnswer.no);
    expect(note.sent, isNull, reason: 'nothing typed, nothing kept');
  });

  test('ask before every command: each send and each run is asked about, flagged or not', () async {
    final asked = <(String, ScriptApprovalWhy)>[];
    final (r, _) = await run(
      "${risky}await s.send('ls\\n');\nawait s.run('uptime', { timeoutMs: 5000 });\nawait s.waitFor('\$');\n'done'",
      ScriptApprovals(
        askEveryCommand: true,
        gap: Duration.zero,
        ask: (q) async {
          asked.add((q.text, q.why));
          return true;
        },
      ),
    );
    expect(r.status, ScriptRunStatus.ok, reason: '${r.error}');
    expect(asked, [('ls\n', ScriptApprovalWhy.everyCommand), ('uptime', ScriptApprovalWhy.everyCommand)]);
  });

  test('with the dangerous command check off, a flagged command is not asked about', () async {
    var asked = 0;
    final (r, _) = await run(
      "${risky}await s.run('rm -rf /tmp/build', { timeoutMs: 5000 });\n'done'",
      ScriptApprovals(checkDangers: false, ask: (q) async => (++asked) > 0),
    );
    expect(r.status, ScriptRunStatus.ok, reason: '${r.error}');
    expect(asked, 0);
  });

  test('no answer in time is a No: the call is refused and the question closed', () async {
    ScriptCommandQuestion? shown;
    final (r, record) = await run(
      "${risky}let code = '';\ntry { await s.run('reboot', { timeoutMs: 5000 }); } catch (e) { code = e.code; }\ncode",
      ScriptApprovals(
        timeout: const Duration(milliseconds: 200),
        ask: (q) {
          shown = q;
          // A dialog that is never answered: it closes when the question is taken back.
          return q.answer.then((_) => null);
        },
      ),
    );
    expect(r.value, 'refused', reason: '${r.error}');
    expect(shown!.isOpen, isFalse);
    expect(record.calls.firstWhere((c) => c.call == 'session.run').approval!.answer, ScriptApprovalAnswer.noAnswer);
  });

  test('Stop while a question waits answers it No and takes it back; the run ends stopped and its session is closed',
      () async {
    ScriptCommandQuestion? shown;
    late ScriptRun going;
    final ran = run(
      "${risky}await s.run('reboot', { timeoutMs: 5000 });",
      ScriptApprovals(ask: (q) {
        shown = q;
        return q.answer.then((_) => null);
      }),
      started: (r) => going = r,
    );
    while (shown == null) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    going.stop();
    final (r, record) = await ran;
    expect(r.status, ScriptRunStatus.stopped);
    expect(shown!.isOpen, isFalse);
    expect(await shown!.answer, isFalse);
    expect(record.calls.firstWhere((c) => c.call == 'session.run').approval!.answer, ScriptApprovalAnswer.stopped);
    expect(shell.disconnected, isTrue);
    expect(shell.typed.join(), isNot(contains('reboot')));
  });

  // On fake time, with the engine played by the test, so that a busy machine cannot move the
  // limit past the question: the run's limit is counted from its start, and a question waiting
  // neither pauses nor restarts it. (The engine's own clock, which ends a run waiting for the app
  // at the same limit, is rust/src/script/tests.rs's the_time_limit_ends_a_busy_script_and_a_waiting_one.)
  test("the run's time limit keeps counting while a question waits", () async {
    const limit = Duration(seconds: 5);
    final time = FakeAsync();
    final shell = ScriptedShell()..onLine = answerRun;
    final engine = _PlayedEngine();
    final record = ScriptRunRecord(source: 'played by the test');
    ScriptCommandQuestion? shown;
    ScriptRunResult? result;
    time.run((time) {
      shell.print(kPrompt);
      final host = SshScriptHost(
        hosts: TestHosts([kWeb]),
        connector: TestConnector((_) async => shell),
        approvals: ScriptApprovals(ask: (q) {
          shown = q;
          // A dialog that is never answered: it closes when the question is taken back.
          return q.answer.then((_) => null);
        }),
      );
      // (What the engine plays: the source itself is not run.)
      ScriptRunner(native: engine)
          .start("${risky}await s.run('reboot', { timeoutMs: 5000 });", host, timeout: limit, record: record)
          .done
          .then((r) => result = r);
      expect(engine.timeoutMs, limit.inMilliseconds, reason: "the engine's own clock is given the same limit");

      // The script opens web-01, then runs a command the dangerous command check flags.
      engine.call(1, 'session.open', {'hostId': 'h1'});
      time.flushMicrotasks();
      final (_, opened, openedJson) = engine.answers.single;
      expect(opened, isTrue, reason: openedJson);
      final session = (jsonDecode(openedJson) as Map)['session'];
      engine.call(2, 'session.run', {'session': session, 'command': 'reboot', 'timeoutMs': 5000});
      // The first question comes once the pause after the run's start is over.
      time.elapse(kScriptQuestionGap);
      expect(shown, isNotNull, reason: 'asked about');
      expect(shown!.isOpen, isTrue);

      // Until a moment before the limit (counted from the run's start, not from the question) it waits.
      time.elapse(limit - time.elapsed - const Duration(milliseconds: 1));
      expect(shown!.isOpen, isTrue);
      expect(engine.answers, hasLength(1), reason: 'the run call is not answered yet');

      // At the limit, long before the question's own two minutes, it is taken back as stopped and
      // the call fails; nothing is typed.
      time.elapse(const Duration(milliseconds: 1));
      expect(time.elapsed, limit);
      expect(shown!.isOpen, isFalse, reason: 'taken back at the time limit');
      expect(engine.answers, hasLength(2));
      final (id, ok, json) = engine.answers.last;
      expect((id, ok), (2, false), reason: json);
      expect(shell.typed.join(), isNot(contains('reboot')));
      expect(record.calls.firstWhere((c) => c.call == 'session.run').approval!.answer, ScriptApprovalAnswer.stopped);
      expect(result, isNull, reason: "its end is the engine's, a moment past its own deadline");
    });

    // The engine ends the run as timed out. What follows is not about time: closing the session
    // awaits its streams' cancel, which completes on the event loop, not on fake time.
    engine.done('timeout', elapsedMs: limit.inMilliseconds);
    for (var i = 0; i < 100 && result == null; i++) {
      time.flushMicrotasks();
      await Future<void>.delayed(Duration.zero);
    }
    expect(result?.status, ScriptRunStatus.timeout);
    expect(shell.disconnected, isTrue, reason: 'what the run opened is closed');
    expect(time.elapsed, limit, reason: 'no fake time passed while it ended');
    expect(time.pendingTimers.where((t) => t.duration == kScriptQuestionTimeout), isEmpty,
        reason: "the question's own timer is gone with it");
  });

  // The second review's 1: the run is held to the plan the person approved.
  group('held to the plan', () {
    ScriptPlan planOf(List<(String, String, bool)> steps, {List<String> opens = const ['h1']}) => ScriptPlan(
          hosts: const [],
          hostIds: opens,
          steps: [for (final (id, text, runs) in steps) ScriptPlanStep(hostName: '', hostId: id, text: text, runs: runs)],
          sendsAnything: true,
        );

    test('a plan that sends nothing lets nothing be sent: open, send and run fail with not_in_plan, unasked',
        () async {
      var asked = 0;
      final approvals = ScriptApprovals(
        gap: Duration.zero,
        plan: const ScriptPlan(hosts: [], steps: [], sendsAnything: false),
        ask: (q) async => (++asked) > 0,
      );
      expect(await approvals.allowOpen(hostId: 'h1', hostName: 'web-01'), ScriptAllow.notInPlan);
      expect(await approvals.allow(hostId: 'h1', hostName: 'web-01', text: 'ls\n', runs: false), ScriptAllow.notInPlan);
      expect(await approvals.allow(hostId: 'h1', hostName: 'web-01', text: 'uptime', runs: true), ScriptAllow.notInPlan);
      expect(asked, 0);
      final (r, _) = await run("let code = '';\ntry { await zest.session.open('h1'); } catch (e) { code = e.code; }\ncode",
          approvals);
      expect(r.value, 'not_in_plan', reason: '${r.error}');
      expect(connector.asked, 0);
    });

    test('what the plan showed goes unasked; the same text on another host, or sent where it was run, is asked',
        () async {
      final asked = <(String, String, ScriptApprovalWhy)>[];
      final approvals = ScriptApprovals(
        gap: Duration.zero,
        checkDangers: false,
        plan: planOf([('h1', 'uptime', true)]),
        ask: (q) async {
          asked.add((q.hostName, q.text, q.why));
          return true;
        },
      );
      expect(await approvals.allowOpen(hostId: 'h1', hostName: 'web-01'), ScriptAllow.yes);
      expect(await approvals.allow(hostId: 'h1', hostName: 'web-01', text: 'uptime', runs: true), ScriptAllow.yes);
      expect(asked, isEmpty);
      await approvals.allowOpen(hostId: 'h2', hostName: 'db-01');
      await approvals.allow(hostId: 'h2', hostName: 'db-01', text: 'uptime', runs: true);
      await approvals.allow(hostId: 'h1', hostName: 'web-01', text: 'uptime', runs: false);
      expect(asked, [
        ('db-01', '', ScriptApprovalWhy.notInPlan),
        ('db-01', 'uptime', ScriptApprovalWhy.notInPlan),
        ('web-01', 'uptime', ScriptApprovalWhy.notInPlan),
      ]);
      // A host opened with a yes is not asked about again in the same run.
      await approvals.allowOpen(hostId: 'h2', hostName: 'db-01');
      expect(asked, hasLength(3));
    });

    test('a flagged step the plan showed is still asked about when the check is on', () async {
      final asked = <ScriptApprovalWhy>[];
      final approvals = ScriptApprovals(
        gap: Duration.zero,
        plan: planOf([('h1', 'rm -rf /var/www', true)]),
        ask: (q) async {
          asked.add(q.why);
          return true;
        },
      );
      await approvals.allow(hostId: 'h1', hostName: 'web-01', text: 'rm -rf /var/www', runs: true);
      expect(asked, [ScriptApprovalWhy.flagged]);
    });
  });

  group('as ScriptRuns starts a run', () {
    Future<ScriptRunOutcome> start(
      ScriptRuns runs,
      String source, {
      ScriptPlanAsk? approvePlan,
      ScriptAsk? ask,
      ScriptStarter startedBy = ScriptStarter.person,
    }) =>
        runs.run(
          source,
          hosts: TestHosts([kWeb]),
          connector: connector,
          approvePlan: approvePlan ?? (plan, _) async => true,
          ask: ask ?? (q) async => true,
          startedBy: startedBy,
        );

    test('the plan comes first, with what the dry run found; Run runs it, and its record says so', () async {
      ScriptPlan? seen;
      final out = await start(
        ScriptRuns(isLocked: () => false),
        "${risky}await s.send('cd /srv\\n');\nawait s.run('rm -rf /var/www', { timeoutMs: 5000 });\n'done'",
        approvePlan: (plan, _) async {
          seen = plan;
          expect(connector.asked, 0, reason: 'nothing is opened before Run');
          return true;
        },
      );
      expect(seen!.hosts, ['web-01 (192.168.10.11)'], reason: 'each host with its address');
      expect([for (final s in seen!.steps) (s.hostName, s.text, s.runs, s.flagged)], [
        ('web-01', 'cd /srv\n', false, false),
        ('web-01', 'rm -rf /var/www', true, true),
      ]);
      expect(seen!.sendsAnything, isTrue);
      expect(out.result!.status, ScriptRunStatus.ok, reason: '${out.result!.error}');
      expect(out.record.plan!.answer, ScriptApprovalAnswer.yes);
      expect(out.record.endedAs, 'ok');
      expect(out.record.askEveryCommand, isFalse);
    });

    test('Cancel on the plan runs nothing', () async {
      final out = await start(ScriptRuns(isLocked: () => false), "${risky}await s.send('ls\\n');",
          approvePlan: (plan, _) async => false);
      expect(out.result, isNull);
      expect(connector.asked, 0);
      expect(out.record.endedAs, 'cancelled');
      expect(out.record.plan!.answer, ScriptApprovalAnswer.no);
    });

    test('a run an AI app started asks before its host is opened and before every command', () async {
      final asked = <(bool, String)>[];
      final out = await start(
        ScriptRuns(isLocked: () => false),
        "${risky}await s.send('ls\\n');\n'done'",
        startedBy: ScriptStarter.aiApp,
        ask: (q) async {
          asked.add((q.opens, q.text));
          return true;
        },
      );
      expect(out.record.askEveryCommand, isTrue);
      expect(asked, [(true, ''), (false, 'ls\n')]);
      expect(out.record.toJson(), containsPair('started_by', 'ai_app'));
    });

    test('a locked ZestSSH starts none: no plan, nothing opened', () async {
      var planned = false;
      final out = await start(ScriptRuns(isLocked: () => true), "${risky}await s.send('ls\\n');",
          approvePlan: (plan, _) async => planned = true);
      expect(planned, isFalse);
      expect(out.result, isNull);
      expect(connector.asked, 0);
      expect(out.record.endedAs, 'locked');
    });

    test('locking while it runs stops it: its question answered No, its session closed, its record says locked',
        () async {
      final container = ProviderContainer(overrides: [
        isAppLockedProvider.overrideWith((ref) => _Lock()),
        dbReadyProvider.overrideWithValue(true),
      ]);
      addTearDown(container.dispose);
      final runs = container.read(scriptRunsProvider);
      ScriptCommandQuestion? shown;
      final going = start(runs, "${risky}await s.run('reboot', { timeoutMs: 5000 });", ask: (q) {
        shown = q;
        return q.answer.then((_) => null);
      });
      while (shown == null) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(runs.going, 1);
      (container.read(isAppLockedProvider.notifier) as _Lock).lockNow();
      final out = await going;
      expect(out.result!.status, ScriptRunStatus.stopped);
      expect(out.record.endedAs, 'locked');
      expect(await shown!.answer, isFalse);
      expect(shell.disconnected, isTrue);
      expect(runs.going, 0);
      // And locked, it starts none.
      final next = await start(runs, "$risky'x'");
      expect(next.record.endedAs, 'locked');
    });

    test('locking while its plan is asked about takes the question back and runs nothing', () async {
      final container = ProviderContainer(overrides: [
        isAppLockedProvider.overrideWith((ref) => _Lock()),
        dbReadyProvider.overrideWithValue(true),
      ]);
      addTearDown(container.dispose);
      final runs = container.read(scriptRunsProvider);
      final asking = Completer<Future<void>>();
      final going = start(runs, "${risky}await s.send('ls\\n');", approvePlan: (plan, takenBack) async {
        asking.complete(takenBack);
        await takenBack;
        return false;
      });
      final takenBack = await asking.future;
      (container.read(isAppLockedProvider.notifier) as _Lock).lockNow();
      await takenBack;
      final out = await going;
      expect(out.result, isNull);
      expect(out.record.endedAs, 'locked');
      expect(out.record.plan!.answer, ScriptApprovalAnswer.stopped);
      expect(connector.asked, 0);
    });

    test('locking during its dry run stops the dry run at once: no plan is asked about', () async {
      final runs = ScriptRuns(isLocked: () => false);
      var planned = false;
      final going = start(runs, 'while (true) {}', approvePlan: (plan, _) async => planned = true);
      while (runs.going == 0) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      await Future<void>.delayed(const Duration(milliseconds: 100));
      final clock = Stopwatch()..start();
      runs.stopAll();
      final out = await going;
      expect(clock.elapsed, lessThan(const Duration(seconds: 5)), reason: 'not the 30 seconds a dry run may take');
      expect(out.record.endedAs, 'locked');
      expect(planned, isFalse);
      expect(out.result, isNull);
    });
  });

  // A security review: a Tab in send() is completion at a prompt, so what runs is not what was
  // sent (send('sudo shu\t now\n') ran shutdown now), and it was no editing key.
  test('a Tab in what is sent is an editing key: asked about, and listed with them in the plan', () async {
    expect(kScriptEditingKeys.hasMatch('sudo shu\t now\n'), isTrue);
    expect(kScriptEditingKeys.hasMatch('ls -la\n'), isFalse);
    final asked = <ScriptCommandQuestion>[];
    final gate = ScriptApprovals(ask: (q) async {
      asked.add(q);
      return false;
    });
    expect(await gate.allow(hostId: 'h1', hostName: 'web-01', text: 'sudo shu\t now\n', runs: false), ScriptAllow.no);
    expect((asked.single.why, asked.single.editingKeys), (ScriptApprovalWhy.flagged, true));
    final plan = ScriptPlan.of(
        [const DryRunStep('session.send', hostId: 'h1', hostName: 'web-01', detail: {'text': 'sudo shu\t now\n'})],
        const ScriptRunResult(status: ScriptRunStatus.ok));
    expect(plan.askedWhenReached.single.editingKeys, isTrue);
  });

  // A security review: a character past ASCII in send() is typed as Meta keys by a readline in the C
  // locale (shutÃdown: C3 83 are Meta-C and Meta-Ctrl-C, nothing to do at the end of a line), so what runs
  // (shutdown) is not what the check read; run() refuses it for that reason, and send() had no such rule.
  test('a character past ASCII in what is sent counts with the editing keys: asked about, listed in the plan',
      () async {
    expect(kScriptEditingKeys.hasMatch('shutÃdown -h now\n'), isTrue);
    expect(kScriptEditingKeys.hasMatch('café\n'), isTrue);
    expect(kScriptEditingKeys.hasMatch('\u{1F600}'), isTrue, reason: 'past the first plane too');
    expect(kScriptEditingKeys.hasMatch('ls -la ~/a_b.txt\n'), isFalse);
    // The range's end is written as an escape: the character itself (U+FFFF, which is no character) is
    // not in the source, where an editor or a tool may drop or change it and nobody would see.
    expect(kScriptEditingKeys.pattern.codeUnits.every((c) => c < 0x80), isTrue,
        reason: 'a character past ASCII in the pattern itself');
    expect(kScriptEditingKeys.hasMatch('\uffff'), isTrue, reason: 'the last of the range');
    final asked = <ScriptCommandQuestion>[];
    final gate = ScriptApprovals(ask: (q) async {
      asked.add(q);
      return false;
    });
    expect(await gate.allow(hostId: 'h1', hostName: 'web-01', text: 'shutÃdown -h now\n', runs: false),
        ScriptAllow.no);
    expect((asked.single.why, asked.single.editingKeys), (ScriptApprovalWhy.flagged, true));
    final plan = ScriptPlan.of(
        [const DryRunStep('session.send', hostId: 'h1', hostName: 'web-01', detail: {'text': 'shutÃdown -h now\n'})],
        const ScriptRunResult(status: ScriptRunStatus.ok));
    expect(plan.askedWhenReached.single.editingKeys, isTrue);
  });

  // A security review: the plan held fragments, so the ones it showed, typed in
  // another order, made a line it never showed; and a question showed only the fragment.
  group('D5: lines, not fragments', () {
    const ok = ScriptRunResult(status: ScriptRunStatus.ok);
    DryRunStep send(String text) => DryRunStep('session.send', hostId: 'h1', hostName: 'web-01', detail: {'text': text});
    DryRunStep run(String command) => DryRunStep('session.run', hostId: 'h1', hostName: 'web-01', detail: {'command': command});

    test('the plan composes the lines its sends and runs make, each Enter ending one', () {
      final plan = ScriptPlan.of([send('ls '), send('-la\n'), send('cd /srv\r\nmake'), send('\n'), run('uptime')], ok);
      expect(plan.lines, {
        'h1': {'ls -la', 'cd /srv', 'make', 'uptime'},
      });
      expect(scriptCompletedLines('cd /srv\nmak', 'srv\nmak', runs: false), ['cd /srv']);
      expect(scriptCompletedLines('ls -l', 'l', runs: false), isEmpty, reason: 'no Enter: no line ends');
      expect(scriptCompletedLines('make all', 'all', runs: true), ['make all']);
    });

    test("fragments the plan showed, typed in another order: the line they make is asked about, with what the line "
        'held shown', () async {
      final plan = ScriptPlan.of([send('rm -rf /tmp/cache/'), send('\n'), send('../../home\n')], ok);
      final asked = <ScriptCommandQuestion>[];
      final gate = ScriptApprovals(ask: (q) async {
        asked.add(q);
        return false;
      }, plan: plan);
      // As the plan typed them: nothing asked.
      expect(await gate.allow(hostId: 'h1', hostName: 'web-01', text: 'rm -rf /tmp/cache/', runs: false), ScriptAllow.yes);
      expect(
          await gate.allow(
              hostId: 'h1', hostName: 'web-01', text: '\n', checkText: 'rm -rf /tmp/cache/\n', runs: false),
          ScriptAllow.yes);
      expect(asked, isEmpty);
      // The second without the Enter between: a line the plan never showed.
      expect(
          await gate.allow(
              hostId: 'h1', hostName: 'web-01', text: '../../home\n', checkText: 'rm -rf /tmp/cache/../../home\n', runs: false),
          ScriptAllow.no);
      expect((asked.single.why, asked.single.text, asked.single.pending),
          (ScriptApprovalWhy.notInPlan, '../../home\n', 'rm -rf /tmp/cache/'));
    });
  });
}

class _Lock extends StateNotifier<bool> implements AppLockNotifier {
  _Lock() : super(false);

  void lockNow() => state = true;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);

}

/// An engine the test plays (on fake time): the calls the script makes are sent by the test, and
/// what the runner answers is kept. It ends only when the test says, as the real one does at its
/// own deadline.
class _PlayedEngine implements ScriptNative {
  ScriptNativeEvent? _onEvent;
  final answers = <(int, bool, String)>[];
  int? timeoutMs;

  void call(int id, String name, Map<String, Object?> argument) => _onEvent!(ScriptEventKind.call, id,
      Uint8List.fromList(utf8.encode(jsonEncode({'name': name, 'argument': jsonEncode(argument)}))));

  void done(String status, {int elapsedMs = 0}) => _onEvent!(ScriptEventKind.done, 0,
      Uint8List.fromList(utf8.encode(jsonEncode({'status': status, 'unanswered': <int>[], 'elapsed_ms': elapsedMs}))));

  @override
  int open(String requestJson, ScriptNativeEvent onEvent) {
    _onEvent = onEvent;
    timeoutMs = (jsonDecode(requestJson) as Map)['timeout_ms'] as int;
    return 7;
  }

  @override
  void answer(int handle, int id, bool ok, String json) => answers.add((id, ok, json));

  @override
  void stop(int handle) {}

  @override
  int abandon(int handle) => -1;

  @override
  void release(int handle) {}
}
