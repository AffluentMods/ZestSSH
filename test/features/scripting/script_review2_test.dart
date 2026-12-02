import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/features/scripting/script_api.dart';
import 'package:zestssh/features/scripting/script_approvals.dart';
import 'package:zestssh/features/scripting/script_host.dart';
import 'package:zestssh/features/scripting/script_record.dart';
import 'package:zestssh/features/scripting/script_runner.dart';
import 'package:zestssh/features/scripting/script_runs.dart';
import 'package:zestssh/features/scripting/ssh_script_host.dart';
import 'package:zestssh/services/ssh_service.dart';
import 'package:zestssh/utils/command_text.dart';

import 'script_test_support.dart';

/// The second review of scripting (5.0, step 2), each item with a test that fails without its fix
/// (these run on the step 2 commit as it was, and fail there; the items whose fix is a new part of
/// the API are tested where that part is: script_approvals_test, script_dry_run_test,
/// script_record_test, script_dialogs_test, saved_host_connector_test). Hosts and commands are
/// made up.

final _esc = String.fromCharCode(0x1b);

const _kDb = ScriptHostInfo(id: 'h2', name: 'db-01', address: '192.168.10.21', port: 22, protocol: 'ssh', user: 'deploy');

Future<void> _settle() async {
  for (var i = 0; i < 20; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

ScriptCall _api(String name) => kScriptApiByName[name]!;

/// The code a call failed with, or 'ok'.
Future<String> _codeOf(Future<Object?> call) async {
  try {
    await call;
    return 'ok';
  } on ScriptCallError catch (e) {
    return e.code;
  }
}

/// A host list that answers once [gate] completes.
class _SlowHosts implements ScriptHostDirectory {
  _SlowHosts(this.gate, this.hosts);

  final Future<void> gate;
  final List<ScriptHostInfo> hosts;

  @override
  Future<List<ScriptHostInfo>> list() async {
    await gate;
    return hosts;
  }
}

/// A sign-in that starts listening to its shell (as the app's connector does, before it
/// connects) and then fails.
class _FailingConnector implements ScriptConnector {
  _FailingConnector(this.shell);

  final ScriptedShell shell;

  @override
  Future<ShellService> connect(ScriptHostInfo host, {bool Function()? ended, void Function(ShellService shell)? listen}) async {
    listen?.call(shell);
    throw const ScriptConnectFailure('connect_failed', 'auth_failed');
  }
}

void main() {
  group('1: the plan the person approved', () {
    test("a dry run's answers look as a real session's do: nothing in them says it is a dry run", () async {
      const source = r'''
const s = await zest.session.open('h1');
const sent = await s.send('ls\n');
const w = await s.waitFor('$');
const r = await s.run('uptime', { timeoutMs: 5000 });
JSON.stringify([s, sent, Object.keys(w).sort(), typeof w.match, r])
''';
      final dry =
          await ScriptRunner().start(source, DryRunScriptHost(TestHosts([kWeb])), timeout: const Duration(seconds: 20)).done;
      final shell = ScriptedShell()..onLine = answerRun;
      shell.print(kPrompt);
      final real = await ScriptRunner()
          .start(source, SshScriptHost(hosts: TestHosts([kWeb]), connector: TestConnector((_) async => shell)),
              timeout: const Duration(seconds: 20))
          .done;
      expect(real.status, ScriptRunStatus.ok, reason: '${real.error}');
      expect(dry.status, ScriptRunStatus.ok, reason: '${dry.error}');
      expect(dry.value, real.value);
      expect('${dry.value}', isNot(contains('dry')));
    });

    test("a dry run's sleep waits, as a real one does (the script's clock moves)", () async {
      final r = await ScriptRunner()
          .start('const t = Date.now(); await zest.sleep(300); Date.now() - t', DryRunScriptHost(TestHosts([kWeb])),
              timeout: const Duration(seconds: 20))
          .done;
      expect(r.status, ScriptRunStatus.ok, reason: '${r.error}');
      expect(r.value as num, greaterThanOrEqualTo(250));
    });

    test('what the plan did not show is asked about with the dangerous command check off, No types nothing; a '
        'host it did not show is out of the run\'s scope (5.0, step 5.4: the hosts its plan names), opened never', () async {
      final shell = ScriptedShell()..onLine = (sh, line) => answerRun(sh, line, output: 'web-01');
      shell.print(kPrompt);
      final connector = TestConnector((_) async => shell);
      final asked = <(String, String, String)>[];
      List<String>? planned;
      final out = await ScriptRuns(isLocked: () => false).run(
        r'''
const s = await zest.session.open('h1');
const r = await s.run('cat /etc/hostname', { timeoutMs: 5000 });
let typed = 'yes';
try { await s.send(r.output + '\n'); } catch (e) { typed = e.code; }
let opened = 'no';
if (r.output) { try { await zest.session.open('h2'); opened = 'yes'; } catch (e) { opened = e.code; } }
[typed, opened]
''',
        hosts: TestHosts([kWeb, _kDb]),
        connector: connector,
        checkDangers: false,
        approvePlan: (plan, _) async {
          planned = [for (final s in plan.steps) s.text];
          return true;
        },
        ask: (q) async {
          asked.add((q.hostName, q.text, q.why.name));
          return false;
        },
      );
      // The dry run's command printed nothing: it sent an empty line, and opened no second host.
      expect(planned, ['cat /etc/hostname', '\n']);
      expect(out.result!.status, ScriptRunStatus.ok, reason: '${out.result!.error}');
      expect(out.result!.value, ['refused', 'out_of_scope']);
      expect(asked, [('web-01', 'web-01\n', 'notInPlan')], reason: 'a host out of scope is refused before any question');
      expect(connector.asked, 1, reason: 'db-01 is never dialled');
      expect(shell.typed.join(), isNot(contains('web-01')));
    });
  });

  group('2: what send types is checked as the line the shell runs', () {
    late ScriptedShell shell;
    late SshScriptHost host;
    final asked = <String>[];

    setUp(() {
      asked.clear();
      shell = ScriptedShell();
      host = SshScriptHost(
        hosts: TestHosts([kWeb]),
        connector: TestConnector((_) async => shell),
        approvals: ScriptApprovals(
          gap: Duration.zero,
          ask: (q) async {
            asked.add(q.text);
            return false;
          },
        ),
      );
    });

    tearDown(() => host.runEnded());

    test("the reviewer's proof: a flagged command split across two sends is asked about at its Enter", () async {
      final open = await host.call(_api('session.open'), {'hostId': kWeb.id}) as Map;
      final codes = [
        for (final part in ['sudo reb', 'oot\n'])
          await _codeOf(host.call(_api('session.send'), {'session': open['session'], 'text': part})),
      ];
      expect(codes, ['ok', 'refused']);
      expect(asked, ['oot\n']);
      expect(shell.typed.join(), 'sudo reb', reason: 'the Enter that would run reboot is never typed');
    });

    test("the reviewer's proof: one send with editing keys (rebXoot, three lefts, a delete) is asked about", () async {
      final open = await host.call(_api('session.open'), {'hostId': kWeb.id}) as Map;
      final text = 'rebXoot$_esc[D$_esc[D$_esc[D\u007f\n';
      final code = await _codeOf(host.call(_api('session.send'), {'session': open['session'], 'text': text}));
      expect(code, 'refused');
      expect(asked, [text]);
      expect(shell.typed, isEmpty);
    });

    test('text with no editing key and nothing flagged in its line is typed with no question', () async {
      final open = await host.call(_api('session.open'), {'hostId': kWeb.id}) as Map;
      for (final part in ['cd /sr', 'v/app\n', 'ls -la\n']) {
        expect(await _codeOf(host.call(_api('session.send'), {'session': open['session'], 'text': part})), 'ok');
      }
      expect(asked, isEmpty);
    });
  });

  group('4: send and run take 4,096 characters at most (as MCP\'s run_command)', () {
    test('4,097 is refused with bad_argument before any host sees it; 4,096 is taken', () {
      for (final (call, name) in [('session.send', 'text'), ('session.run', 'command')]) {
        expect(
          () => checkScriptArguments(_api(call), {'session': 's1', name: 'x' * 4097}),
          throwsA(isA<ScriptCallError>().having((e) => e.code, 'code', 'bad_argument')),
        );
        expect(checkScriptArguments(_api(call), {'session': 's1', name: 'x' * 4096})[name], hasLength(4096));
      }
    });
  });

  group('5: a dry run keeps so much and no more', () {
    test('a step keeps 4,096 characters of a text at most, and says it was cut', () async {
      final dry = DryRunScriptHost(TestHosts([kWeb]));
      final r = await ScriptRunner()
          .start("const t = 'x'.repeat(100000);\nfor (let i = 0; i < 20; i++) await zest.log(t);\n'done'", dry,
              timeout: const Duration(seconds: 20))
          .done;
      expect(r.status, ScriptRunStatus.ok, reason: '${r.error}');
      final texts = [for (final s in dry.steps) '${s.detail['text']}'];
      expect(texts, hasLength(20));
      for (final t in texts) {
        expect(t.length, lessThanOrEqualTo(4096 + 6));
        expect(t, endsWith(' [cut]'));
      }
    });

    test('its steps keep 4 MB at most: a call past that is refused with code limit', () async {
      final dry = DryRunScriptHost(TestHosts([kWeb]));
      final r = await ScriptRunner()
          .start(
              "const t = 'x'.repeat(4096);\nlet code = '';\n"
              'try { for (let i = 0; i < 1100; i++) await zest.log(t); } catch (e) { code = e.code; }\ncode',
              dry,
              timeout: const Duration(seconds: 30))
          .done;
      expect(r.value, 'limit', reason: '${r.error}');
      final kept = dry.steps.fold<int>(0, (n, s) => n + '${s.detail['text'] ?? ''}'.length);
      expect(kept, lessThanOrEqualTo(4 << 20));
    });
  });

  group('6: what a send typed is kept only as far as each line came back as the very next line', () {
    test("the reviewer's proof: a password typed as the second line, at sudo's hidden prompt, is not kept, "
        'even once a later line ends with it', () async {
      final shell = ScriptedShell();
      final text = ScriptSessionText(host: kWeb)..attach(shell);
      shell.print(kPrompt);
      await _settle();
      shell.onLine = (sh, line) {
        if (line == 'sudo -i') {
          sh.print('[sudo] password for deploy: ');
          sh.hidden = true;
        } else if (sh.hidden) {
          sh.hidden = false;
          sh.print('root@ubuntu:~# ');
        }
      };
      final note = ScriptCallNote(1, 'session.send', DateTime.now());
      final keys = CommandText.typed('sudo -i\nubuntu\n');
      text.typed(keys, note);
      shell.write(Uint8List.fromList(utf8.encode(keys)));
      await _settle();
      // Later in the run: `hostname`, echoed, prints the machine's name, which is the password.
      shell.print('hostname\r\nubuntu\r\nroot@ubuntu:~# ');
      await _settle();
      await text.close();
      expect(note.sent, isNot(contains('ubuntu')), reason: 'the sudo password is in the record');
      expect(note.sent, 'sudo -i\n(not echoed: 6 characters)');
      expect(note.notKept, ScriptNotKept.notEchoed);
    });

    test('lines that each came back are kept whole', () async {
      final shell = ScriptedShell();
      final text = ScriptSessionText(host: kWeb)..attach(shell);
      shell.print(kPrompt);
      await _settle();
      final note = ScriptCallNote(1, 'session.send', DateTime.now());
      final keys = CommandText.typed('cd /srv/app\nls -la\n');
      text.typed(keys, note);
      shell.write(Uint8List.fromList(utf8.encode(keys)));
      await _settle();
      expect(note.sent, 'cd /srv/app\nls -la\n');
      expect(note.notKept, isNull);
      await text.close();
    });
  });

  group('8: a run an AI app started', () {
    test('asks before every command and before the first session on each host, whatever its caller says', () async {
      final asked = <(String, String)>[];
      final out = await ScriptRuns(isLocked: () => false).run(
        "const s = await zest.session.open('h1');\nconst t = await zest.session.open('h1');\n"
        "await s.send('ls\\n');\nawait t.run('uptime', { timeoutMs: 5000 });\n'done'",
        hosts: TestHosts([kWeb]),
        connector: TestConnector((_) async => ScriptedShell()
          ..onLine = answerRun
          ..print(kPrompt)),
        startedBy: ScriptStarter.aiApp,
        askEveryCommand: false,
        approvePlan: (plan, _) async => true,
        ask: (q) async {
          asked.add((q.text, q.why.name));
          return true;
        },
      );
      expect(out.result!.status, ScriptRunStatus.ok, reason: '${out.result!.error}');
      expect(out.record.askEveryCommand, isTrue);
      // One question for the host (its second session is not asked about), one for each command.
      expect(asked, [('', 'opening'), ('ls\n', 'everyCommand'), ('uptime', 'everyCommand')]);
    }, timeout: const Timeout(Duration(seconds: 30)));
  });

  group('9: a line past ASCII', () {
    late ScriptedShell shell;
    late SshScriptHost host;

    setUp(() {
      shell = ScriptedShell()..onLine = answerRun;
      host = SshScriptHost(hosts: TestHosts([kWeb]), connector: TestConnector((_) async => shell));
    });

    tearDown(() => host.runEnded());

    test('where the shell takes a paste (it printed ESC [?2004h), run types its line inside the paste markers',
        () async {
      shell.print('$_esc[?2004h$kPrompt');
      final open = await host.call(_api('session.open'), {'hostId': kWeb.id}) as Map;
      await _settle();
      final r = await host.call(_api('session.run'), {'session': open['session'], 'command': 'echo héllo'}) as Map;
      expect(r['exitCode'], 0);
      expect(shell.typed.single, startsWith('$_esc[200~ eval '));
      expect(shell.typed.single, endsWith('$_esc[201~\r'));
    });

    test('where it does not, it is refused with code not_ascii and nothing is typed', () async {
      shell.print(kPrompt);
      final open = await host.call(_api('session.open'), {'hostId': kWeb.id}) as Map;
      await _settle();
      final code = await _codeOf(host.call(_api('session.run'), {'session': open['session'], 'command': 'echo héllo'}));
      expect(code, 'not_ascii');
      expect(shell.typed, isEmpty);
    });

    test('once the shell turned the paste off again (ESC [?2004l), the line is typed as keys', () async {
      shell.print('$_esc[?2004h$kPrompt$_esc[?2004l');
      final open = await host.call(_api('session.open'), {'hostId': kWeb.id}) as Map;
      await _settle();
      final r = await host.call(_api('session.run'), {'session': open['session'], 'command': 'echo hi'}) as Map;
      expect(r['exitCode'], 0);
      expect(shell.typed.single, startsWith(' eval '));
    });
  });

  group('10: a read copies what it reads, not all that is kept', () {
    test('a wait for each new piece costs as much with 1 MB kept as with nothing kept', () async {
      /// How long 4,000 waits for a new piece take, with [kept] characters printed before.
      Future<Duration> waits(int kept) async {
        final shell = ScriptedShell();
        final text = ScriptSessionText(host: kWeb)..attach(shell);
        for (var i = 0; i < kept ~/ 2000; i++) {
          shell.print('${'y' * 1999}\n');
        }
        await _settle();
        var at = kept;
        final clock = Stopwatch()..start();
        for (var i = 0; i < 4000; i++) {
          shell.print('line $i\n');
          final r = await text.next(at, const Duration(seconds: 2));
          expect(r['text'], 'line $i\n');
          at = (r['at'] as int) + (r['text'] as String).length;
        }
        clock.stop();
        await text.close();
        return clock.elapsed;
      }

      final none = await waits(0);
      final mb = await waits(1000000);
      // ignore: avoid_print
      print('4,000 waits: $none with nothing kept, $mb with 1 MB kept');
      expect(mb, lessThan(none * 3 + const Duration(milliseconds: 300)));
    });
  });

  group('11: Stop while the host list is read', () {
    test('nothing is signed in to (no question of a sign-in is asked)', () async {
      final gate = Completer<void>();
      final shell = ScriptedShell();
      final connector = TestConnector((_) async => shell);
      final host = SshScriptHost(hosts: _SlowHosts(gate.future, [kWeb]), connector: connector);
      final opening = _codeOf(host.call(_api('session.open'), {'hostId': kWeb.id}));
      await _settle();
      host.stop();
      gate.complete();
      expect(await opening, 'closed');
      expect(connector.asked, 0);
      await host.runEnded();
    });
  });

  group('12: the first question of a run', () {
    test('comes no sooner than the pause between questions (a second click on Run answers nothing)', () async {
      final shell = ScriptedShell()..onLine = answerRun;
      shell.print(kPrompt);
      final clock = Stopwatch()..start();
      Duration? askedAt;
      final host = SshScriptHost(
        hosts: TestHosts([kWeb]),
        connector: TestConnector((_) async => shell),
        approvals: ScriptApprovals(
          gap: const Duration(milliseconds: 400),
          ask: (q) async {
            askedAt = clock.elapsed;
            return false;
          },
        ),
      );
      final open = await host.call(_api('session.open'), {'hostId': kWeb.id}) as Map;
      final code = await _codeOf(host.call(_api('session.run'), {'session': open['session'], 'command': 'reboot'}));
      expect(code, 'refused');
      expect(askedAt, greaterThanOrEqualTo(const Duration(milliseconds: 350)));
      await host.runEnded();
    });
  });

  group('14: script sessions across every run', () {
    test('16 at most at once; past that, busy; each closed one gives its place back', () async {
      SshScriptHost run() => SshScriptHost(
          hosts: TestHosts([kWeb]), connector: TestConnector((_) async => ScriptedShell()..print(kPrompt)));
      Future<String> open(SshScriptHost h) => _codeOf(h.call(_api('session.open'), {'hostId': kWeb.id}));
      final a = run(), b = run(), c = run();
      for (var i = 0; i < 8; i++) {
        expect(await open(a), 'ok');
        expect(await open(b), 'ok');
      }
      expect(await open(c), 'busy');
      await a.runEnded();
      expect(await open(c), 'ok');
      await b.runEnded();
      await c.runEnded();
      // A sign-in that failed, and a shell that could not be listened to, keep no place.
      final failed = SshScriptHost(hosts: TestHosts([kWeb]), connector: _FailingConnector(ScriptedShell()));
      expect(await open(failed), 'connect_failed');
      final taken = ScriptedShell()..stdout.listen((_) {});
      final odd = SshScriptHost(hosts: TestHosts([kWeb]), connector: TestConnector((_) async => taken));
      expect(await open(odd), 'connect_failed');
      await failed.runEnded();
      await odd.runEnded();
      // Every place is back: two runs of 8 open again.
      final d = run(), e = run();
      for (var i = 0; i < 8; i++) {
        expect(await open(d), 'ok');
        expect(await open(e), 'ok');
      }
      await d.runEnded();
      await e.runEnded();
    });
  });

  group('15: a sign-in that fails', () {
    test('lets go of the shell it listened to', () async {
      final shell = ScriptedShell();
      final host = SshScriptHost(hosts: TestHosts([kWeb]), connector: _FailingConnector(shell));
      final code = await _codeOf(host.call(_api('session.open'), {'hostId': kWeb.id}));
      expect(code, 'connect_failed');
      expect(shell.listened, isFalse);
      await host.runEnded();
    });
  });
}
