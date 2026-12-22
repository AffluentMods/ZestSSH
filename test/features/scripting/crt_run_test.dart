import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:xterm/xterm.dart' show Terminal;
import 'package:zestssh/features/scripting/crt_script_host.dart';
import 'package:zestssh/features/scripting/host_scope.dart';
import 'package:zestssh/features/scripting/script_approvals.dart';
import 'package:zestssh/features/scripting/script_host.dart';
import 'package:zestssh/features/scripting/script_plan.dart';
import 'package:zestssh/features/scripting/script_record.dart';
import 'package:zestssh/features/scripting/script_runner.dart';
import 'package:zestssh/features/scripting/script_runs.dart';
import 'package:zestssh/features/scripting/ssh_script_host.dart';
import 'package:zestssh/services/ssh_service.dart';

import 'fake_network_device.dart';
import 'script_test_support.dart';

/// SecureCRT-style scripts through [ScriptRuns.run], as the app starts them: what is asked, what is
/// refused, what the script sees of the session on screen, and what is left behind at its end.

const _kSwitch =
    ScriptHostInfo(id: 'r1', name: 'core-sw-01', address: '192.168.10.2', port: 22, protocol: 'ssh', user: 'netops');
const _kEdge =
    ScriptHostInfo(id: 'r2', name: 'edge-sw-02', address: '192.168.10.3', port: 2222, protocol: 'ssh', user: 'netops');

class _Connector implements ScriptConnector {
  _Connector();
  final opened = <String>[];
  final devices = <FakeNetworkDevice>[];

  @override
  Future<ShellService> connect(ScriptHostInfo host,
      {bool Function()? ended, void Function(ShellService shell)? listen}) async {
    opened.add(host.name);
    final d = FakeNetworkDevice(hostname: host.name);
    devices.add(d);
    listen?.call(d);
    await d.connect();
    return d;
  }
}

/// Dialogs that answer after [wait], and say what they were asked.
class _Dialogs implements CrtDialogHandler {
  _Dialogs({this.wait = Duration.zero, this.answer = 'typed'});
  final Duration wait;
  final String answer;
  static const button = 6;
  final asked = <String>[];
  var cancelled = false;

  @override
  Future<int> messageBox(String message, {required String title, required int buttons}) async {
    asked.add('$title|$message|$buttons');
    await Future<void>.delayed(wait);
    return button;
  }

  @override
  Future<String> prompt(String message,
      {required String title, required String defaultValue, required bool isPassword}) async {
    asked.add('$title|$message|$defaultValue|$isPassword');
    await Future<void>.delayed(wait);
    return answer;
  }

  @override
  Future<String> fileOpenDialog(
          {required String title,
          required String buttonLabel,
          required String defaultFilename,
          required String filter}) async =>
      'C:/secret.txt';

  @override
  void cancelPending() => cancelled = true;
}

class _Ran {
  _Ran(this.outcome, this.questions, this.dev, this.connector);
  final ScriptRunOutcome outcome;
  final List<ScriptCommandQuestion> questions;
  final FakeNetworkDevice dev;
  final _Connector connector;

  ScriptRunResult get result => outcome.result!;
  Object? get value {
    expect(result.status, ScriptRunStatus.ok, reason: '${result.error}');
    return result.value;
  }
}

void main() {
  /// Runs [source] on core-sw-01, on screen as [dev].
  Future<_Ran> run(
    String source, {
    List<ScriptHostInfo> hosts = const [_kSwitch, _kEdge],
    FakeNetworkDevice? dev,
    bool attached = true,
    bool answer = true,
    ScriptStarter startedBy = ScriptStarter.person,
    CrtDialogHandler? dialogs,
    HostScope? scope,
    Terminal? screen,
    Duration timeout = const Duration(seconds: 20),
    ScriptRuns? runs,
    _Connector? connector,
    void Function(ScriptRunRecord record, void Function() stop)? onRunStarted,
    void Function(ScriptPlan plan)? onPlan,
  }) async {
    final d = dev ?? FakeNetworkDevice();
    if (attached && dev == null) await d.connect();
    final c = connector ?? _Connector();
    final questions = <ScriptCommandQuestion>[];
    final outcome = await (runs ?? ScriptRuns(isLocked: () => false)).run(
      source,
      hosts: TestHosts(hosts),
      connector: c,
      approvePlan: (plan, _) async {
        onPlan?.call(plan);
        return true;
      },
      ask: (q) async {
        questions.add(q);
        return answer;
      },
      startedBy: startedBy,
      timeout: timeout,
      scope: scope,
      attachedShell: attached ? d : null,
      attachedHost: attached ? _kSwitch : null,
      attachedScreen: screen == null ? null : () => ScriptScreen.of(screen),
      onAttachedSend: attached
          ? (bytes) {
              d.write(bytes);
              return true;
            }
          : null,
      crtDialogs: dialogs,
      onRunStarted: onRunStarted,
    );
    return _Ran(outcome, questions, d, c);
  }

  String code(String call) => 'var __c = "ok"; try { $call } catch (e) { __c = e.code || e.name; } __c;';

  group('what is asked', () {
    test('nothing about what the approved plan showed, on the session on screen and on one the script opens', () async {
      final r = await run(r"""
crt.Screen.Synchronous = true;
crt.Screen.Send("show version\r");
crt.Screen.WaitForString("core-sw-01>", 5);
var t = crt.Session.ConnectInTab("/SSH2 edge-sw-02");
t.Screen.Synchronous = true;
t.Screen.Send("show running-config\r");
t.Screen.WaitForString("edge-sw-02>", 5);
""");
      expect(r.value, isNotNull);
      expect(r.questions, isEmpty);
      expect(r.dev.commandLog, ['show version']);
      expect(r.connector.devices.single.commandLog, ['show running-config']);
    });

    test('a line the plan did not show, and a dangerous one', () async {
      final unplanned = await run(r"""
crt.Screen.Synchronous = true;
var said = crt.Screen.ReadString("nothing-prints-this", 0.2);
crt.Screen.Send("show clock\r");
crt.Screen.Send("vlan " + said.length + "\r");
""", dev: await _chatty());
      expect(unplanned.questions, isNotEmpty);
      final danger = await run(r'crt.Screen.Send("rm -rf /\r");', answer: false);
      expect(danger.questions, hasLength(1));
      expect(danger.result.status, ScriptRunStatus.error);
      expect(danger.dev.sentLog, isEmpty);
    });

    test('cursor keys, as they edit the line; a break is refused', () async {
      final keys = await run('crt.Screen.SendSpecial("VT_CURSOR_UP");');
      expect(keys.value, isNull);
      expect(keys.questions, hasLength(1));
      expect(keys.dev.sentLog, ['\x1b[A']);
      for (final name in ['TN_BREAK', 'SSH_BREAK', 'MENU_CONNECT', 'NO_SUCH_KEY']) {
        final r = await run(code('crt.Screen.SendSpecial("$name");'));
        expect(r.value, isNot('ok'), reason: name);
        expect(r.dev.sentLog, isEmpty, reason: name);
      }
    });

    test('what is typed must be text: nothing is typed for a missing value', () async {
      for (final v in ['undefined', 'null', 'true', '{}', '[1]', 'NaN']) {
        final r = await run(code('crt.Screen.Send($v);'));
        expect(r.value, isNot('ok'), reason: v);
        expect(r.dev.sentLog, isEmpty, reason: v);
      }
      expect((await run('crt.Screen.Send(42);')).dev.sentLog, ['42']);
    });
  });

  group('what it sees', () {
    test('the screen as it was: its text, its cursor and its size', () async {
      final screen = Terminal(maxLines: 1000)..resize(100, 30);
      screen.write('Welcome\r\ncore-sw-01>');
      final r = await run(
        '[crt.Screen.Get(2, 1, 2, 11), crt.Screen.CurrentRow, crt.Screen.CurrentColumn, crt.Screen.Rows, '
        'crt.Screen.Columns, crt.Screen.Get(1, 1, 1, 10).length]',
        screen: screen,
      );
      expect(r.value, ['core-sw-01>', 2, 12, 30, 100, 10]);
    });

    test('Get gives rows without line ends, Get2 with one between rows; CR LF is kept in what is read', () async {
      final r = await run(r"""
crt.Screen.Synchronous = true;
crt.Screen.Send("show clock\r");
var read = crt.Screen.ReadString("core-sw-01>", 5);
[read.indexOf("\r\n") >= 0, /[^\r]\n/.test(read), crt.Screen.Get(1, 1, 2, 5), crt.Screen.Get2(1, 1, 2, 5)];
""", screen: Terminal()..write('abcde\r\nfghij\r\n'));
      expect(r.value, [true, false, 'abcdefghij', 'abcde\r\nfghij']);
    });
  });

  group('where it connects', () {
    test('a user or a port that is not the saved one is refused, and nothing opens', () async {
      for (final spec in ['/SSH2 /L root core-sw-01', '/SSH2 /P 2200 core-sw-01', '/SSH1 core-sw-01', '/SSH2 nowhere']) {
        final r = await run(code("crt.Session.Connect('$spec');"), attached: false);
        expect(r.value, isNot('ok'), reason: spec);
        expect(r.connector.opened, isEmpty, reason: spec);
      }
      final r = await run(code("crt.Session.Connect('/SSH2 /L netops /P 2222 edge-sw-02');"), attached: false);
      expect(r.value, 'ok');
      expect(r.connector.opened, ['edge-sw-02']);
    });

    test('a name two hosts have is refused', () async {
      const twin = ScriptHostInfo(
          id: 'r9', name: 'core-sw-01', address: '192.168.10.9', port: 22, protocol: 'ssh', user: 'netops');
      final r = await run(code('crt.Session.Connect("/SSH2 core-sw-01");'),
          attached: false, hosts: const [_kSwitch, twin]);
      expect(r.value, 'ambiguous_host');
      expect(r.connector.opened, isEmpty);
    });

    test("a host outside the script's own is refused, and no more sessions open than for any script", () async {
      final out = await run(code('crt.Session.Connect("/SSH2 edge-sw-02");'),
          attached: false, scope: HostScope.hosts({'r1'}));
      expect(out.value, 'out_of_scope');
      final many = await run(
        'var n = 0; try { for (var i = 0; i < 60; i++) { crt.Session.ConnectInTab("/SSH2 core-sw-01"); n++; } } '
        'catch (e) { } n;',
        attached: false,
      );
      expect(many.value, lessThan(60));
      expect(many.connector.opened.length, many.value);
    });

    test('a session it did not open is not closed by it; one it opened is, and at its end too', () async {
      final r = await run(code('crt.Session.Disconnect();'));
      expect(r.value, isNot('ok'));
      expect(r.dev.isConnected, isTrue);
      final own = await run('crt.Session.Connect("/SSH2 edge-sw-02"); crt.Session.Disconnect(); 1;', attached: false);
      expect(own.value, 1);
      expect(own.connector.devices.single.isConnected, isFalse);
      final left = await run('crt.Session.Connect("/SSH2 edge-sw-02"); 1;', attached: false);
      expect(left.connector.devices.single.isConnected, isFalse);
    });
  });

  group('its end', () {
    test('nothing listens to the session on screen any more, however it ended', () async {
      for (final source in ['1;', 'crt.Quit();', 'throw new Error("x");']) {
        final r = await run(source);
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(r.dev.listened, isFalse, reason: source);
        expect(r.dev.isConnected, isTrue, reason: source);
      }
    });

    test('crt.Quit() ends it well, and nothing after it runs', () async {
      final r = await run('console.log("a"); try { crt.Quit(); } finally { console.log("b"); } console.log("c");');
      expect(r.result.status, ScriptRunStatus.ok);
      expect(r.result.output, ['a']);
      final later = await run('async function f() { await 0; crt.Quit(); console.log("after"); } f();');
      expect(later.result.status, ScriptRunStatus.ok, reason: '${later.result.error}');
      expect(later.result.output, isEmpty);
    });

    test('a second script on the same session is not run while the first goes', () async {
      final runs = ScriptRuns(isLocked: () => false);
      final dev = FakeNetworkDevice();
      await dev.connect();
      final started = Completer<void Function()>();
      final first = run('crt.Screen.WaitForString("never", 15);',
          dev: dev, runs: runs, onRunStarted: (_, stop) => started.complete(stop));
      final stop = await started.future;
      final second = await run(r'crt.Screen.Send("x\r");', dev: dev, runs: runs);
      expect(second.outcome.result, isNull);
      expect(second.outcome.record.toJson().toString(), contains(kScriptSessionBusy));
      expect(dev.sentLog, isEmpty);
      stop();
      await first;
      expect((await run('1;', dev: dev, runs: runs)).value, 1);
    });
  });

  group('its dialogs', () {
    test("are answered by the person, and the time limit stands still while they are open", () async {
      final d = _Dialogs(wait: const Duration(milliseconds: 1500));
      final r = await run(
        'var b = crt.Dialog.MessageBox("Go on?", "Backup", 32 | 4); var n = crt.Dialog.Prompt("VLAN?", "Backup", "10"); '
        '[b, n];',
        dialogs: d,
        timeout: const Duration(seconds: 1),
      );
      expect(r.value, [6, 'typed']);
      expect(d.asked, ['Backup|Go on?|36', 'Backup|VLAN?|10|false']);
    });

    test('a password is in no plan, output, question or record', () async {
      const secret = 'enable-secret-demo';
      late ScriptPlan plan;
      final r = await run(
        r"""
crt.Screen.Synchronous = true;
crt.Screen.WaitForString("core-sw-01>", 1);
var pw = crt.Dialog.Prompt("Enable password", "Login", "", true);
crt.Screen.Send("enable\r");
crt.Screen.WaitForString("Password:", 5);
crt.Screen.Send(pw + "\r");
crt.Screen.WaitForString("core-sw-01#", 5);
console.log("it was " + pw);
""",
        dialogs: _Dialogs(answer: secret),
        onPlan: (p) => plan = p,
      );
      expect(r.result.status, ScriptRunStatus.ok, reason: '${r.result.error}');
      expect(r.dev.commandLog, ['enable', secret]);
      expect(plan.asksPerson, isTrue);
      expect([for (final s in plan.steps) s.text].join('\n'), isNot(contains(secret)));
      expect(r.result.output.join('\n'), isNot(contains(secret)));
      expect(r.outcome.record.toJson().toString(), isNot(contains(secret)));
      expect([for (final q in r.questions) '${q.pending}${q.text}'].join('\n'), isNot(contains(secret)));
    });

    // What each way of typing it writes, where its person says yes.
    const secret = "demo'9k; reboot";
    final ways = <String, (String source, bool attached, String typed)>{
      'crt.Screen.Send': (r'var pw = crt.Dialog.Prompt("P", "T", "", true); crt.Screen.Send(pw + "\r");', true, '$secret\r'),
      'in two sends': (
        r'var pw = crt.Dialog.Prompt("P", "T", "", true); crt.Screen.Send("log " + pw); crt.Screen.Send(" now\r");',
        true,
        'log $secret now\r'
      ),
      'itself in two halves': (
        r'var pw = crt.Dialog.Prompt("P", "T", "", true); crt.Screen.Send(pw.slice(0, 11)); crt.Screen.Send(pw.slice(11) + "\r");',
        true,
        '$secret\r'
      ),
      'SendKeys': (r'var pw = crt.Dialog.Prompt("P", "T", "", true); crt.Screen.SendKeys(pw + "{ENTER}");', true, '$secret\r'),
      'Python': (
        '# \$language = "Python3"\n# \$interface = "1.0"\n'
            'pw = crt.Dialog.Prompt("P", "T", "", True)\ncrt.Screen.Send(pw + "\\r")\n',
        true,
        '$secret\r'
      ),
      'session.send': (
        r'const pw = crt.Dialog.Prompt("P", "T", "", true); const s = await zest.session.open("r2"); await s.send(pw + "\n");',
        false,
        '$secret\r'
      ),
    };
    for (final MapEntry(key: way, value: (source, attached, typed)) in ways.entries) {
      test('a password a rule finds something in is asked about, and shown nowhere: $way', () async {
        final halves = ['reboot', 'demo'];
        for (final yes in [false, true]) {
          late ScriptPlan plan;
          final r = await run(source,
              attached: attached, dialogs: _Dialogs(answer: secret), answer: yes, onPlan: (p) => plan = p);
          final device = attached ? r.dev : r.connector.devices.single;
          final sent = device.sentLog.join();
          // (Its first half alone is asked about as text the plan did not show.)
          if (yes || way != 'itself in two halves') {
            expect(r.questions.where((q) => q.dangers.isNotEmpty), isNotEmpty, reason: '$way: asked');
          }
          expect(r.questions, isNotEmpty, reason: way);
          expect(sent, yes ? typed : isNot(contains('reboot')), reason: way);
          if (!yes && way != 'in two sends') expect(device.sentLog, isEmpty, reason: way);
          expect(r.result.status, yes ? ScriptRunStatus.ok : ScriptRunStatus.error, reason: '${r.result.error}');
          final seen = [
            for (final q in r.questions) ...[
              '${q.pending}${q.text}',
              for (final d in q.dangers) '${d.found} ${d.start}',
            ],
            for (final s in plan.steps) s.text,
            r.outcome.record.toJson().toString(),
            r.result.output.join(),
            '${r.result.error}',
          ].join('\n');
          expect(seen, isNot(contains(secret)), reason: way);
          if (way != 'itself in two halves') {
            for (final half in halves) {
              expect(seen, isNot(contains(half)), reason: way);
            }
          }
        }
      });
    }

    test('one that ends a word a rule knows is judged with what stands before it', () async {
      final r = await run(r'var pw = crt.Dialog.Prompt("P", "T", "", true); crt.Screen.Send("re"); crt.Screen.Send(pw + "\r");',
          dialogs: _Dialogs(answer: 'boot'), answer: false);
      expect([for (final q in r.questions) (q.pending, q.text)], [('re', '$kScriptSecretMask\r')]);
      expect(r.questions.single.dangers, isNotEmpty);
      expect(r.dev.sentLog, ['re']);
    });

    test('one with a control character in it is asked about as editing keys', () async {
      final r = await run(r'var pw = crt.Dialog.Prompt("P", "T", "", true); crt.Screen.Send(pw);',
          dialogs: _Dialogs(answer: 'a\x01b'), answer: false);
      expect(r.questions.single.editingKeys, isTrue);
      expect(r.dev.sentLog, isEmpty);
    });

    test('one run in a session of its own: asked, and in no question, plan, output or record', () async {
      const source = r'''
const pw = crt.Dialog.Prompt("P", "T", "", true);
const s = await zest.session.open("r2");
let said = 'ran';
try { await s.run("login " + pw, { timeoutMs: 400 }); } catch (e) { said = e.code; }
zest.log("used " + pw);
[said, await s.read(20)];
''';
      for (final yes in [false, true]) {
        late ScriptPlan plan;
        final r = await run(source,
            attached: false, dialogs: _Dialogs(answer: secret), answer: yes, onPlan: (p) => plan = p);
        final value = r.value! as List<Object?>;
        expect(r.questions.single.dangers, isNotEmpty);
        expect(r.questions.single.text, 'login $kScriptSecretMask');
        expect(r.connector.devices.single.sentLog, yes ? hasLength(1) : isEmpty);
        if (!yes) expect(value.first, 'refused');
        final seen = [
          for (final s in plan.steps) s.text,
          r.outcome.record.toJson().toString(),
          '$value',
        ].join('\n');
        for (final part in ['reboot', 'demo']) {
          expect(seen, isNot(contains(part)), reason: '$yes');
        }
        expect(r.outcome.record.toJson().toString(), contains('used $kScriptSecretMask'));
      }
    });

    test('a password is in nothing the script gives back, wherever it is in it', () async {
      final r = await run(
          r'var pw = crt.Dialog.Prompt("P", "T", "", true); var o = { a: [pw, 1, null, true, { b: "x" + pw + "y" }], n: Number(pw), m: 247, ok: "fine" }; '
          r'o[pw] = 1; o["k" + pw] = 2; o;',
          dialogs: _Dialogs(answer: '24680'));
      expect(r.value, {
        'a': ['[redacted]', 1, null, true, {'b': 'x[redacted]y'}],
        'n': '[redacted]',
        'm': 247,
        'ok': 'fine',
        '[redacted]': 1,
        'k[redacted]': 2,
      });
    });

    test('one is not the answer a plain question starts with', () async {
      final dialogs = _Dialogs(answer: 'hunter22');
      await run(
          r'var pw = crt.Dialog.Prompt("P", "T", "", true); crt.Dialog.Prompt("Again?", "T", "x" + pw + "y", false); '
          r'crt.Dialog.Prompt("Name?", "T", "admin", false); 1;',
          dialogs: dialogs);
      expect(dialogs.asked, ['T|P||true', 'T|Again?||false', 'T|Name?|admin|false']);
    });

    test('a number a password is only a part of is given back redacted too', () async {
      final r = await run(
          r'var pw = crt.Dialog.Prompt("P", "T", "", true); var o = { n: Number(pw + "5"), m: 987 }; o;',
          dialogs: _Dialogs(answer: '1234'));
      expect(r.value, {'n': '[redacted]5', 'm': 987});
      expect(r.outcome.record.toJson().toString(), isNot(contains('1234')));
    });

    test('one shown by a later dialog of the script is masked there', () async {
      final d = _Dialogs(answer: 'demo-9k');
      await run('var pw = crt.Dialog.Prompt("P", "T", "", true); crt.Dialog.MessageBox("Used " + pw, pw);', dialogs: d);
      expect(d.asked.last, '$kScriptSecretMask|Used $kScriptSecretMask|0');
    });

    test('a message box that cannot be shown as it is asked for is refused, in the plan and in the run', () async {
      for (final buttons in [6, 9, 0x50, 0x100, 0x201, 0x204, 0x300, 0x303, 0x1000]) {
        final d = _Dialogs();
        late ScriptPlan plan;
        final r = await run('crt.Dialog.MessageBox("Go on?", "", $buttons);', dialogs: d, onPlan: (p) => plan = p);
        expect(r.result.status, ScriptRunStatus.error, reason: '$buttons');
        expect('${r.result.error}', contains('$buttons'), reason: '$buttons');
        expect(plan.endedEarly, isNotNull, reason: '$buttons');
        expect(d.asked, isEmpty, reason: '$buttons');
      }
      final d = _Dialogs();
      expect((await run('crt.Dialog.MessageBox("Go on?", "", 3 | 32 | 512);', dialogs: d)).value, 6);
      expect(d.asked, ['|Go on?|547']);
    });

    test('are refused for a run an AI app started, and where nobody is there', () async {
      final d = _Dialogs();
      final ai = await run(code('crt.Dialog.MessageBox("Go on?");'), dialogs: d, startedBy: ScriptStarter.aiApp);
      expect(ai.value, isNot('ok'));
      final alert = await run(code('crt.Dialog.MessageBox("Go on?");'), dialogs: d, startedBy: ScriptStarter.alert);
      expect(alert.value, 'not_supported');
      expect(d.asked, isEmpty);
      final nobody = await run(code('crt.Dialog.Prompt("VLAN?");'));
      expect(nobody.value, 'not_supported');
      final file = await run(code('crt.Dialog.FileOpenDialog("Pick");'), dialogs: d);
      expect(file.value, isNot('ok'));
    });

    test('close with the run', () async {
      final d = _Dialogs(wait: const Duration(seconds: 30));
      final started = Completer<void Function()>();
      final going = run('crt.Dialog.MessageBox("Go on?");', dialogs: d, onRunStarted: (_, stop) => started.complete(stop));
      final stop = await started.future;
      while (d.asked.isEmpty) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      stop();
      final r = await going;
      expect(r.result.status, ScriptRunStatus.stopped);
      expect(d.cancelled, isTrue);
    });
  });

  group('its plan', () {
    test('reaches past a paging loop, and lists what comes after it', () async {
      late ScriptPlan plan;
      final r = await run(
        r"""
crt.Screen.Synchronous = true;
crt.Screen.WaitForString("core-sw-01>", 1);
crt.Screen.Send("show running-config\r");
for (;;) {
  var hit = crt.Screen.WaitForStrings(["--More--", "core-sw-01>"], 5);
  if (hit === 1) { crt.Screen.Send(" "); } else { break; }
}
crt.Screen.Send("show clock\r");
""",
        dev: await _paged(),
        onPlan: (p) => plan = p,
      );
      expect(r.result.status, ScriptRunStatus.ok, reason: '${r.result.error}');
      expect(plan.endedEarly, isNull);
      expect([for (final s in plan.steps) s.text], containsAll([contains('show running-config'), contains('show clock')]));
      expect(plan.hosts, isNotEmpty);
    });
  });
}

Future<FakeNetworkDevice> _chatty() async {
  final d = FakeNetworkDevice();
  await d.connect();
  Timer(const Duration(milliseconds: 5), () {});
  unawaited(Future<void>.delayed(const Duration(milliseconds: 60), () => d.pushOutput('hello\r\n')));
  return d;
}

Future<FakeNetworkDevice> _paged() async {
  final d = FakeNetworkDevice(scenario: FakeDeviceScenario.pagedMore);
  await d.connect();
  return d;
}
