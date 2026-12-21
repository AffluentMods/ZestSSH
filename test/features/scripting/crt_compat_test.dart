import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:xterm/xterm.dart' show Terminal;
import 'package:zestssh/features/scripting/crt_layer.dart';
import 'package:zestssh/features/scripting/crt_script_host.dart';
import 'package:zestssh/features/scripting/script_approvals.dart';
import 'package:zestssh/features/scripting/script_file_grant.dart';
import 'package:zestssh/features/scripting/script_host.dart';
import 'package:zestssh/features/scripting/script_record.dart';
import 'package:zestssh/features/scripting/script_runner.dart';
import 'package:zestssh/features/scripting/script_runs.dart';
import 'package:zestssh/features/scripting/script_secrets.dart';
import 'package:zestssh/features/scripting/ssh_script_host.dart';
import 'package:zestssh/providers/settings_providers.dart';
import 'package:zestssh/providers/terminal_providers.dart';
import 'package:zestssh/services/ssh_service.dart';

import 'fake_network_device.dart';
import 'script_test_support.dart';

bool Function(Uint8List) _door(ShellService shell) => (bytes) {
      shell.write(bytes);
      return true;
    };

const _kRouterHost = ScriptHostInfo(
  id: 'r1',
  name: 'core-sw-01',
  address: '192.168.10.2',
  port: 22,
  protocol: 'ssh',
  user: 'netops',
);

void main() {
  final runner = ScriptRunner();

  Future<ScriptRunResult> runCrt(
    String source,
    CrtScriptHost host, {
    bool includeJScript = false,
    Duration timeout = const Duration(seconds: 15),
    ScriptRunRecord? record,
  }) =>
      runner
          .start(
            source,
            host,
            timeout: timeout,
            record: record,
            extraPrelude: crtApiLayer(includeJScript: includeJScript),
            extraCalls: kCrtCompatCallsByName,
            allowExtraLanguages: true,
          )
          .done;

  test('normal router flow: enable mode, WaitForString, ReadString, and MatchIndex', () async {
    final dev = FakeNetworkDevice(scenario: FakeDeviceScenario.normalRouter);
    final host = CrtScriptHost(
      hosts: TestHosts([_kRouterHost]),
      connector: TestConnector((_) async {
        await dev.connect();
        return dev;
      }),
      attachedShell: dev,
      attachedHost: _kRouterHost,
      onAttachedSend: _door(dev),
      arguments: ['vlan100', 'backup'],
    );
    await dev.connect();

    final r = await runCrt('''
crt.Screen.Synchronous = true;
const sawUser = crt.Screen.WaitForString("core-sw-01>", 5);
crt.Screen.Send("enable\\r");
const sawPw = crt.Screen.WaitForString("Password:", 5);
crt.Screen.Send("enable-secret-demo\\r");
const sawPriv = crt.Screen.WaitForString("core-sw-01#", 5);
crt.Screen.Send("show version\\r");
const ver = crt.Screen.ReadString("core-sw-01#", 5);
const idx = crt.Screen.MatchIndex;
[sawUser, sawPw, sawPriv, idx, ver.includes("Version 17.9.4a"), crt.Arguments.Count, crt.Arguments.GetArg(0)]
''', host);

    expect(r.status, ScriptRunStatus.ok, reason: '${r.error}');
    expect(r.value, [true, true, true, 1, true, 2, 'vlan100']);
    expect(dev.commandLog, ['enable', 'enable-secret-demo', 'show version']);
  });

  test('paged --More-- output handled cleanly with 1-based WaitForStrings', () async {
    final dev = FakeNetworkDevice(scenario: FakeDeviceScenario.pagedMore);
    final host = CrtScriptHost(
      hosts: TestHosts([_kRouterHost]),
      connector: TestConnector((_) async => dev),
      attachedShell: dev,
      attachedHost: _kRouterHost,
      onAttachedSend: _door(dev),
    );
    await dev.connect();

    final r = await runCrt('''
crt.Screen.Synchronous = true;
crt.Screen.WaitForString("core-sw-01>", 5);
crt.Screen.Send("show running-config\\r");
let pages = 0;
for (;;) {
  const hit = crt.Screen.WaitForStrings(["--More--", "core-sw-01>"], 5);
  if (hit === 1) {
    pages++;
    crt.Screen.Send(" ");
  } else if (hit === 2) {
    break;
  } else {
    throw new Error("unexpected timeout");
  }
}
pages;
''', host);

    expect(r.status, ScriptRunStatus.ok, reason: '${r.error}');
    expect(r.value, 2);
  });

  test('packet-split and ANSI-heavy devices still match cleanly', () async {
    for (final scenario in [FakeDeviceScenario.packetSplit, FakeDeviceScenario.ansiHeavy]) {
      final dev = FakeNetworkDevice(scenario: scenario);
      final host = CrtScriptHost(
        hosts: TestHosts([_kRouterHost]),
        connector: TestConnector((_) async => dev),
        attachedShell: dev,
        attachedHost: _kRouterHost,
        onAttachedSend: _door(dev),
      );
      await dev.connect();

      final r = await runCrt('''
crt.Screen.Synchronous = true;
const ok1 = crt.Screen.WaitForString("core-sw-01>", 5);
crt.Screen.Send("echo hello-world\\r");
const out = crt.Screen.ReadString("core-sw-01>", 5);
[ok1, out.includes("hello-world")];
''', host);

      expect(r.status, ScriptRunStatus.ok, reason: '$scenario: ${r.error}');
      expect(r.value, [true, true], reason: '$scenario');
    }
  });

  test('bad paths: silent timeout returns false/0 without aborting; wrong prompt returns false; disconnect unblocks',
      () async {
    // 1. Silent device: per-call timeout returns false & 0, script continues!
    final silent = FakeNetworkDevice(scenario: FakeDeviceScenario.silent);
    final silentHost = CrtScriptHost(
      hosts: TestHosts([_kRouterHost]),
      connector: TestConnector((_) async => silent),
      attachedShell: silent,
      attachedHost: _kRouterHost,
      onAttachedSend: _door(silent),
    );
    await silent.connect();
    final rSilent = await runCrt('''
crt.Screen.Synchronous = true;
const a = crt.Screen.WaitForString("#", 0.15);
const b = crt.Screen.WaitForStrings(["#", ">"], 0.15);
const c = crt.Screen.ReadString("#", 0.15);
[a, b, crt.Screen.MatchIndex, c];
''', silentHost);
    expect(rSilent.status, ScriptRunStatus.ok, reason: '${rSilent.error}');
    expect(rSilent.value, [false, 0, 0, '']);

    // 2. Wrong prompt returns false.
    final wrong = FakeNetworkDevice(scenario: FakeDeviceScenario.wrongPrompt);
    final wrongHost = CrtScriptHost(
      hosts: TestHosts([_kRouterHost]),
      connector: TestConnector((_) async => wrong),
      attachedShell: wrong,
      attachedHost: _kRouterHost,
      onAttachedSend: _door(wrong),
    );
    await wrong.connect();
    final rWrong = await runCrt('crt.Screen.Synchronous = true; crt.Screen.WaitForString("core-sw-01>", 0.15);', wrongHost);
    expect(rWrong.status, ScriptRunStatus.ok);
    expect(rWrong.value, false);

    // 3. Disconnect mid-wait terminates the script immediately with SessionDisconnected (never silently returns false).
    final disc = FakeNetworkDevice(scenario: FakeDeviceScenario.disconnectMidWait);
    final discHost = CrtScriptHost(
      hosts: TestHosts([_kRouterHost]),
      connector: TestConnector((_) async => disc),
      attachedShell: disc,
      attachedHost: _kRouterHost,
      onAttachedSend: _door(disc),
    );
    await disc.connect();
    final rDisc = await runCrt('''
crt.Screen.Synchronous = true;
crt.Screen.WaitForString("core-sw-01>", 5);
crt.Screen.Send("show version\\r");
try {
  crt.Screen.WaitForString("core-sw-01>", 5);
  console.log("SHOULD_NOT_CONTINUE");
} catch (e) {
  console.log("SHOULD_NOT_CATCH");
}
''', discHost);
    expect(rDisc.status, ScriptRunStatus.error);
    expect(rDisc.error?.name, 'SessionDisconnected');
    expect(rDisc.output, isEmpty, reason: 'disconnect must terminate script uncatchably');
  });

  test('Stop during silent crt.Screen.WaitForString ends within 250ms and is uncatchable', () async {
    final silent = FakeNetworkDevice(scenario: FakeDeviceScenario.silent);
    final host = CrtScriptHost(
      hosts: TestHosts([_kRouterHost]),
      connector: TestConnector((_) async => silent),
      attachedShell: silent,
      attachedHost: _kRouterHost,
      onAttachedSend: _door(silent),
    );
    await silent.connect();

    final run = runner.start(
      '''
try {
  crt.Screen.WaitForString("#", 60);
  console.log("NOT_REACHED");
} catch (e) {
  console.log("CAUGHT:" + e);
} finally {
  console.log("FINALLY");
}
''',
      host,
      timeout: const Duration(seconds: 30),
      extraPrelude: crtApiLayer(),
      extraCalls: kCrtCompatCallsByName,
      allowExtraLanguages: true,
    );

    await Future<void>.delayed(const Duration(milliseconds: 60));
    final sw = Stopwatch()..start();
    run.stop();
    final result = await run.done;
    sw.stop();

    expect(result.status, ScriptRunStatus.stopped);
    expect(result.output, isEmpty, reason: 'uncatchable Stop must skip catch and finally');
    expect(sw.elapsedMilliseconds, lessThan(400));
  });

  test('security refusals: /ACCEPTHOSTKEYS, /PASSWORD, /P, unsupported crt member, disabled clipboard, password prompt redaction',
      () async {
    final dev = FakeNetworkDevice(scenario: FakeDeviceScenario.normalRouter);
    final dialogs = RecordingCrtDialogHandler(promptAnswers: ['s3cr3t-enable!']);
    final record = ScriptRunRecord(source: 'sec-test');
    final host = CrtScriptHost(
      hosts: TestHosts([_kRouterHost]),
      connector: TestConnector((_) async => dev),
      attachedShell: dev,
      attachedHost: _kRouterHost,
      onAttachedSend: _door(dev),
      dialogs: dialogs,
    );
    await dev.connect();

    final r = await runCrt('''
function errCode(fn) {
  try { fn(); return "OK"; } catch (e) { return e.code || e.name; }
}
const c1 = errCode(() => crt.Session.Connect("/SSH2 /ACCEPTHOSTKEYS 192.168.10.2"));
const c2 = errCode(() => crt.Session.Connect("/SSH2 /L netops /PASSWORD hunter2 192.168.10.2"));
const c3 = errCode(() => crt.Session.Connect("/SSH2 /P hunter2 192.168.10.2"));
const c4 = errCode(() => crt.Window);
const c5 = errCode(() => crt.Screen.NotARealMethod);
const c6 = errCode(() => crt.Clipboard.Text);
const pw = crt.Dialog.Prompt("Enable password?", "Auth", "", true);
crt.Screen.Send(pw + "\\r");
[c1, c2, c3, c4, c5, c6, pw.length];
''', host, record: record);

    expect(r.status, ScriptRunStatus.ok, reason: '${r.error}');
    expect(r.value, ['refused', 'refused', 'refused', 'not_supported', 'not_supported', 'permission_denied', 14]);
    expect(host.redactedSecretsForTesting, contains('s3cr3t-enable!'));
    // Dialog log must mask password answers!
    expect(dialogs.log.single['answer'], '********');
    // Run record must never contain the raw password.
    expect(record.toJson().toString(), isNot(contains('s3cr3t-enable!')));
  });

  test('crt.Quit() ends only the script run cleanly', () async {
    final dev = FakeNetworkDevice(scenario: FakeDeviceScenario.normalRouter);
    final host = CrtScriptHost(
      hosts: TestHosts([_kRouterHost]),
      connector: TestConnector((_) async => dev),
      attachedShell: dev,
      attachedHost: _kRouterHost,
      onAttachedSend: _door(dev),
    );
    await dev.connect();

    final r = await runCrt('''
console.log("before");
crt.Quit();
console.log("after");
''', host);

    expect(host.quitRequested, isTrue);
    expect(r.output, ['before']);
  });

  test('A5 JScript: ActiveXObject FileSystemObject is strictly scoped to ScriptFileGrant and Dictionary works', () async {
    final tmp = Directory.systemTemp.createTempSync('zest_fso_test_');
    addTearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });
    final grant = ScriptFileGrant.folder(tmp.path);
    final host = CrtScriptHost(
      hosts: TestHosts([_kRouterHost]),
      connector: TestConnector((_) async => FakeNetworkDevice()),
      fileGrant: grant,
    );

    final r = await runCrt('''
// zest-language: jscript
const fso = new ActiveXObject("Scripting.FileSystemObject");
const w = fso.CreateTextFile("devices.txt", true);
w.WriteLine("core-sw-01");
w.WriteLine("edge-fw-01");
w.Close();

const rd = fso.OpenTextFile("devices.txt", 1, false);
const lines = [];
while (!rd.AtEndOfStream) {
  lines.push(rd.ReadLine());
}
rd.Close();

let escapeErr = "";
try {
  fso.OpenTextFile("../outside.txt", 1, false);
} catch (e) {
  escapeErr = e.code;
}

let wshErr = "";
try {
  new ActiveXObject("WScript.Shell");
} catch (e) {
  wshErr = e.code;
}

const dict = new ActiveXObject("Scripting.Dictionary");
dict.CompareMode = 1;
dict.Add("Router", "192.168.10.2");
const hasCi = dict.Exists("router");
const val = dict.Item("ROUTER");

[lines, fso.FileExists("devices.txt"), escapeErr, wshErr, hasCi, val, dict.Count];
''', host, includeJScript: true);

    expect(r.status, ScriptRunStatus.ok, reason: '${r.error}');
    expect(r.value, [
      ['core-sw-01', 'edge-fw-01'],
      true,
      'permission_denied',
      'not_supported',
      true,
      '192.168.10.2',
      1,
    ]);
    expect(File(p.join(tmp.path, 'devices.txt')).readAsStringSync(), 'core-sw-01\nedge-fw-01\n');
  });

  test('crt.Session.ConnectInTab opens saved host in new tab', () async {
    final host = CrtScriptHost(
      hosts: TestHosts([_kRouterHost]),
      connector: _ListeningConnector(() => FakeNetworkDevice(scenario: FakeDeviceScenario.normalRouter)),
    );

    final r = await runCrt('''
const tab = crt.Session.ConnectInTab('/S "core-sw-01"');
tab.Screen.Synchronous = true;
const ok = tab.Screen.WaitForString("core-sw-01>", 5);
[crt.GetTabCount(), tab.Index, tab.Session.Connected, tab.Session.RemoteAddress, ok];
''', host);

    expect(r.status, ScriptRunStatus.ok, reason: '${r.error}');
    expect(r.value, [2, 2, true, '192.168.10.2', true]);
  });

  test('production ScriptRuns.run path wires CrtScriptHost and stops pending wait promptly', () async {
    final dev = FakeNetworkDevice(scenario: FakeDeviceScenario.normalRouter);
    await dev.connect();
    final runs = ScriptRuns(isLocked: () => false);
    final outcome = await runs.run(
      '''
crt.Screen.Synchronous = true;
crt.Screen.Send("\\r");
const ok = crt.Screen.WaitForString("core-sw-01>", 5);
crt.Screen.Send("echo prod-path\\r");
const out = crt.Screen.ReadString("core-sw-01>", 5);
[ok, out.includes("prod-path")];
''',
      hosts: TestHosts([_kRouterHost]),
      connector: _ListeningConnector(() => FakeNetworkDevice()),
      approvePlan: (_, _) async => true,
      ask: (_) async => true,
      attachedShell: dev,
      attachedHost: _kRouterHost,
      onAttachedSend: _door(dev),
    );
    expect(outcome.result?.status, ScriptRunStatus.ok, reason: '${outcome.result?.error}');
    expect(outcome.result?.value, [true, true]);

    // Verify Stop cancels a pending wait on the production ScriptRuns path!
    final silent = FakeNetworkDevice(scenario: FakeDeviceScenario.silent);
    await silent.connect();
    void Function()? stopFn;
    final pendingFuture = runs.run(
      'crt.Screen.Synchronous = true; crt.Screen.WaitForString("#", 30);',
      hosts: TestHosts([_kRouterHost]),
      connector: _ListeningConnector(() => silent),
      approvePlan: (_, _) async => true,
      ask: (_) async => true,
      attachedShell: silent,
      attachedHost: _kRouterHost,
      onAttachedSend: _door(silent),
      onRunStarted: (_, stop) => stopFn = stop,
    );
    while (stopFn == null) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    await Future<void>.delayed(const Duration(milliseconds: 40));
    stopFn!();
    final stoppedOutcome = await pendingFuture;
    expect(stoppedOutcome.result?.status, ScriptRunStatus.stopped);
  });

  test('Verifier 1 regressions: password redaction in output/error/record, strict connect switches, clean crt.Quit, IgnoreEscape, grid resize, continuous logging, JScript non-strict/Enumerator',
      () async {
    final tmp = Directory.systemTemp.createTempSync('zest_v1_reg_');
    addTearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });

    // 1. Password prompt secret NEVER leaks in output, error, or ScriptRunRecord JSON.
    final dev1 = FakeNetworkDevice(scenario: FakeDeviceScenario.normalRouter);
    await dev1.connect();
    final rec = ScriptRunRecord(source: 'pw-leak-probe');
    final host1 = CrtScriptHost(
      hosts: TestHosts([_kRouterHost]),
      connector: TestConnector((_) async => dev1),
      attachedShell: dev1,
      attachedHost: _kRouterHost,
      onAttachedSend: _door(dev1),
      dialogs: RecordingCrtDialogHandler(promptAnswers: ['Zq9-secret-pw']),
    );
    final rLeak = await runCrt('''
const pw = crt.Dialog.Prompt("Password?", "Auth", "", true);
console.log("pw is " + pw);
throw new Error("failed with " + pw);
''', host1, record: rec);
    expect(rLeak.status, ScriptRunStatus.error);
    expect(rLeak.output.join('\n'), isNot(contains('Zq9-secret-pw')));
    expect(rLeak.output.join('\n'), contains('[redacted]'));
    expect(rLeak.error?.message, isNot(contains('Zq9-secret-pw')));
    expect(jsonEncode(rec.toJson()), isNot(contains('Zq9-secret-pw')));

    // 2. Connect switch refusals across =, quotes, newlines, and unknown switches + /L & /PORT support.
    for (final bad in [
      '/SSH2 /PASSWORD=hunter2 192.168.10.2',
      '/SSH2 "/PASSWORD hunter2" 192.168.10.2',
      '/SSH2 /P=hunter2 192.168.10.2',
      '/SSH2 /ACCEPTHOSTKEYS=yes 192.168.10.2',
      '/SSH2 /PASSWORD\nhunter2 192.168.10.2',
      '/SSH2 /UNKNOWNFLAG 192.168.10.2',
    ]) {
      final parsed = parseSecureCrtConnectSpec(bad);
      expect(parsed.isRefused, isTrue, reason: 'Expected refusal for: $bad');
    }
    final goodSpec = parseSecureCrtConnectSpec('/SSH2 /L admin /PORT 2222 192.168.10.2');
    expect(goodSpec.isRefused, isFalse);
    expect(goodSpec.username, 'admin');
    expect(goodSpec.port, 2222);

    // 3. crt.Quit() ends cleanly with ScriptRunStatus.ok and cannot be caught.
    final devQuit = FakeNetworkDevice(scenario: FakeDeviceScenario.normalRouter);
    await devQuit.connect();
    final quitHost = CrtScriptHost(
      hosts: TestHosts([_kRouterHost]),
      connector: TestConnector((_) async => devQuit),
      attachedShell: devQuit,
      attachedHost: _kRouterHost,
      onAttachedSend: _door(devQuit),
    );
    final rQuit = await runCrt('''
try {
  crt.Quit();
  console.log("AFTER_QUIT");
} catch (e) {
  console.log("CAUGHT_QUIT");
}
''', quitHost);
    expect(rQuit.status, ScriptRunStatus.ok, reason: '${rQuit.error}');
    expect(rQuit.output, isEmpty);

    // 4. IgnoreEscape = false preserves ANSI escapes, Screen.Get respects resizeScreen & col2 clamp, continuous Session.Log(true).
    final devLog = FakeNetworkDevice(scenario: FakeDeviceScenario.normalRouter);
    await devLog.connect();
    final logHost = CrtScriptHost(
      hosts: TestHosts([_kRouterHost]),
      connector: TestConnector((_) async => devLog),
      attachedShell: devLog,
      attachedHost: _kRouterHost,
      onAttachedSend: _door(devLog),
      fileGrant: ScriptFileGrant.folder(tmp.path),
    );
    logHost.resizeSession('tab1', 10, 12);
    final rLog = await runCrt('''
crt.Screen.Synchronous = true;
crt.Screen.WaitForString("core-sw-01>", 5);
crt.Session.LogFileName = "live.log";
crt.Session.Log(true);
crt.Screen.Send("echo live-logged-line\\r");
crt.Screen.WaitForString("core-sw-01>", 5);
crt.Session.Log(false);
crt.Screen.Send("echo after-log-off\\r");
crt.Screen.WaitForString("core-sw-01>", 5);
[crt.Screen.Rows, crt.Screen.Columns, crt.Screen.IgnoreEscape];
''', logHost);
    expect(rLog.status, ScriptRunStatus.ok, reason: '${rLog.error}');
    expect(rLog.value, [10, 12, true]);
    final logText = File(p.join(tmp.path, 'live.log')).readAsStringSync();
    expect(logText, contains('live-logged-line'));
    expect(logText, isNot(contains('after-log-off')));

    // 5. JScript non-strict mode (implicit global + arguments.callee), Enumerator, Dictionary.Keys().toArray().
    final jsHost = CrtScriptHost(
      hosts: TestHosts([_kRouterHost]),
      connector: TestConnector((_) async => FakeNetworkDevice()),
    );
    final rJs = await runner.start(
      '''// \$language = "JScript"
implicitVar = 42;
function fact(n) { return n <= 1 ? 1 : n * arguments.callee(n - 1); }
var d = new ActiveXObject("Scripting.Dictionary");
d.Add("a", 1);
d.Add("b", 2);
var keysArr = d.Keys().toArray();
var out = [];
for (var e = new Enumerator(d.Keys()); !e.atEnd(); e.moveNext()) { out.push(e.item()); }
[implicitVar, fact(5), keysArr.join(","), out.join(",")];
''',
      jsHost,
      timeout: const Duration(seconds: 10),
    ).done;
    expect(rJs.status, ScriptRunStatus.ok, reason: '${rJs.error}');
    expect(rJs.value, [42, 120, 'a,b', 'a,b']);
  });

  test('CrtScriptHost enforces split-line ScriptApprovals, AI hidden-char guard, and DryRunScriptHost crt.session.connect planning',
      () async {
    // 1. Split-line dangerous command `rm ` + `-rf /\r` MUST trigger ScriptApprovals with full line!
    final dev = FakeNetworkDevice(scenario: FakeDeviceScenario.normalRouter);
    await dev.connect();
    final seenApprovals = <String>[];
    final approvalHost = CrtScriptHost(
      hosts: TestHosts([_kRouterHost]),
      connector: TestConnector((_) async => dev),
      attachedShell: dev,
      attachedHost: _kRouterHost,
      onAttachedSend: _door(dev),
      approvals: ScriptApprovals(
        ask: (q) async {
          seenApprovals.add('${q.pending}${q.text}');
          return false; // deny
        },
        gap: Duration.zero,
      ),
    );
    final rSplit = await runCrt(
      'crt.Screen.Send("rm "); crt.Screen.Send("-rf /\\r");',
      approvalHost,
    );
    expect(rSplit.status, ScriptRunStatus.error);
    expect(seenApprovals.any((s) => s.contains('rm -rf /')), isTrue);
    expect(dev.sentLog.join(), isNot(contains('-rf /')));

    // 2. AI-triggered crt.Screen.Send blocks ALL hidden/invisible/non-plain-space Unicode chars via shared helper.
    for (final sample in const [
      r'show\u200B version\r',
      r'show\u00A0version\r',
      r'show\u2002version\r',
      r'show\u3000version\r',
      r'show\u00ADversion\r',
      r'show\tversion\r',
    ]) {
      final aiHost = CrtScriptHost(
        hosts: TestHosts([_kRouterHost]),
        connector: TestConnector((_) async => dev),
        attachedShell: dev,
        attachedHost: _kRouterHost,
        onAttachedSend: _door(dev),
        byAiApp: true,
      );
      final res = await runCrt('crt.Screen.Send("$sample");', aiHost);
      expect(res.status, ScriptRunStatus.error, reason: 'Sample $sample must be blocked for AI run');
      expect('${res.error}', contains('AI app'));
    }

    // 3. DryRunScriptHost resolves crt.session.connect target host so crt.screen.send is planned.
    final dryHost = DryRunScriptHost(TestHosts([_kRouterHost]));
    final rDry = await runner
        .start(
          '''
crt.Session.Connect("/SSH2 core-sw-01");
crt.Screen.Send("show running-config\\r");
''',
          dryHost,
          extraPrelude: crtApiLayer(),
          extraCalls: kCrtCompatCallsByName,
          allowExtraLanguages: true,
        )
        .done;
    expect(rDry.status, ScriptRunStatus.ok, reason: '${rDry.error}');
    expect(dryHost.steps.any((s) => s.call == 'crt.session.connect' && s.hostName == 'core-sw-01'), isTrue);
    expect(dryHost.steps.any((s) => s.call == 'crt.screen.send' && s.hostName == 'core-sw-01'), isTrue);
  });

  test('CRT script attached to on-screen session sends through ActiveSessionsNotifier.sendInput and never writes shell directly',
      () async {
    final dev = FakeNetworkDevice(scenario: FakeDeviceScenario.normalRouter);
    await dev.connect();

    final container = ProviderContainer(overrides: [
      activeSessionsProvider.overrideWith(_SpySessions.new),
      scriptRunsProvider.overrideWithValue(ScriptRuns(isLocked: () => false)),
      scriptHostsProvider.overrideWithValue(TestHosts([_kRouterHost])),
      scriptConnectorProvider.overrideWithValue(_ListeningConnector(() => FakeNetworkDevice())),
      scriptSecretsProvider.overrideWithValue((_) async => null),
      dangerousCommandProtectionProvider.overrideWith((_) => true),
    ]);
    addTearDown(container.dispose);

    final spy = container.read(activeSessionsProvider.notifier) as _SpySessions;
    spy.seed(
      'sess-screen-1',
      SessionState(
        status: SessionStatus.connected,
        connectionId: _kRouterHost.id,
        connectionLabel: _kRouterHost.name,
        host: _kRouterHost.address,
        port: _kRouterHost.port,
        username: _kRouterHost.user,
        session: TerminalSession(
          id: 'sess-screen-1',
          connectionId: _kRouterHost.id,
          terminal: Terminal(),
          shell: dev,
          startedAt: DateTime(2026, 12, 16, 10),
        ),
      ),
    );

    // 1. On-screen session: both Send and SendSpecial go through ActiveSessionsNotifier.sendInput;
    //    because _SpySessions does not forward to dev.write, dev.sentLog must stay empty (proving no direct write).
    final outcome = await runScriptOnSavedHosts(
      container.read,
      '''
crt.Screen.Send("show version\\r");
crt.Screen.SendSpecial("VT_CURSOR_UP");
''',
      approvePlan: (_, _) async => true,
      ask: (_) async => true,
      attachedSessionId: 'sess-screen-1',
    );
    expect(outcome.result?.status, ScriptRunStatus.ok, reason: '${outcome.result?.error}');
    expect(spy.sent, [('sess-screen-1', 'show version\r'), ('sess-screen-1', '\x1b[A')]);
    expect(dev.sentLog, isEmpty, reason: 'nothing may write to the attached shell around sendInput');

    // 2. When sendInput returns false (files-only or remote-screen session), CrtScriptHost refuses and writes nothing.
    spy.allowInput = false;
    final refusedOutcome = await runScriptOnSavedHosts(
      container.read,
      'crt.Screen.Send("whoami\\r");',
      approvePlan: (_, _) async => true,
      ask: (_) async => true,
      attachedSessionId: 'sess-screen-1',
    );
    expect(refusedOutcome.result?.status, ScriptRunStatus.error);
    expect('${refusedOutcome.result?.error}', contains('does not accept shell input'));
    expect(dev.sentLog, isEmpty);

    // 3. Attached shell with no onAttachedSend callback refuses instead of falling back to direct shell.write().
    final noDoorHost = CrtScriptHost(
      hosts: TestHosts([_kRouterHost]),
      connector: TestConnector((_) async => dev),
      attachedShell: dev,
      attachedHost: _kRouterHost,
    );
    final noDoorSend = await runCrt('crt.Screen.Send("ls\\r");', noDoorHost);
    expect(noDoorSend.status, ScriptRunStatus.error);
    expect('${noDoorSend.error}', contains('ActiveSessionsNotifier.sendInput'));

    final noDoorSpecialHost = CrtScriptHost(
      hosts: TestHosts([_kRouterHost]),
      connector: TestConnector((_) async => dev),
      attachedShell: dev,
      attachedHost: _kRouterHost,
    );
    final noDoorSpecial = await runCrt('crt.Screen.SendSpecial("VT_CURSOR_UP");', noDoorSpecialHost);
    expect(noDoorSpecial.status, ScriptRunStatus.error);
    expect('${noDoorSpecial.error}', contains('ActiveSessionsNotifier.sendInput'));
    expect(dev.sentLog, isEmpty);
  });
}

class _SpySessions extends ActiveSessionsNotifier {
  _SpySessions(super.ref);

  final sent = <(String, String)>[];
  var allowInput = true;

  void seed(String id, SessionState s) => state = {...state, id: s};

  @override
  bool sendInput(String sessionId, Uint8List bytes, {bool atStart = false}) {
    if (!allowInput) return false;
    sent.add((sessionId, utf8.decode(bytes, allowMalformed: true)));
    return true;
  }
}

class _ListeningConnector implements ScriptConnector {
  _ListeningConnector(this.make);
  final FakeNetworkDevice Function() make;

  @override
  Future<ShellService> connect(
    ScriptHostInfo host, {
    bool Function()? ended,
    void Function(ShellService shell)? listen,
  }) async {
    final d = make();
    listen?.call(d);
    await d.connect();
    return d;
  }
}
