import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/features/scripting/script_host.dart';
import 'package:zestssh/features/scripting/script_language.dart';
import 'package:zestssh/features/scripting/script_record.dart';
import 'package:zestssh/features/scripting/script_runner.dart';
import 'package:zestssh/features/scripting/script_runs.dart';
import 'package:zestssh/features/scripting/ssh_script_host.dart';
import 'package:zestssh/features/scripting/widgets/script_code_field.dart';
import 'package:zestssh/features/scripting/widgets/script_start_pane.dart';

import 'fake_network_device.dart';
import 'script_test_support.dart';

/// The Scripts page's own scripts to start from run as they are, on hosts of the names they have in
/// them, and type nothing their plan did not show.
void main() {
  const web2 =
      ScriptHostInfo(id: 'h2', name: 'web-02', address: '192.168.10.12', port: 22, protocol: 'ssh', user: 'deploy');
  const sw =
      ScriptHostInfo(id: 'h3', name: 'switch-01', address: '192.168.10.2', port: 22, protocol: 'ssh', user: 'netops');

  Future<ScriptRunOutcome> run(ScriptTemplate t, ScriptConnector connector) async {
    final questions = <Object>[];
    final out = await ScriptRuns(isLocked: () => false).run(
      t.source,
      hosts: TestHosts(const [kWeb, web2, sw]),
      connector: connector,
      approvePlan: (_, _) async => true,
      ask: (q) async {
        questions.add(q);
        return true;
      },
      startedBy: ScriptStarter.person,
      timeout: const Duration(seconds: 20),
    );
    expect(questions, isEmpty, reason: 'its plan shows all it types');
    return out;
  }

  TestConnector shells(({String out, int code}) Function(String line) answer, List<String> lines) =>
      TestConnector((host) async {
        final s = ScriptedShell()
          ..onLine = (shell, line) {
            lines.add(line);
            final a = answer(line);
            answerRun(shell, line, output: a.out, code: a.code);
          };
        s.print(kPrompt);
        return s;
      });

  test('disk space: every host the name matches', () async {
    final lines = <String>[];
    final c = shells((_) => (out: '/dev/sda1 50G 21G 29G 42% /', code: 0), lines);
    final out = await run(ScriptTemplate.diskSpace, c);
    expect(out.result!.status, ScriptRunStatus.ok, reason: '${out.result!.error}');
    expect(c.shells, hasLength(2));
    expect(lines.where((l) => l.contains('df -h /')), hasLength(2));
  });

  test('restart a service: right when it runs again, and it fails where it does not', () async {
    for (final (restart, state, ok) in [(0, 'active', true), (0, 'failed', false), (1, 'active', false)]) {
      final c = shells(
          (l) => l.contains('is-active') ? (out: state, code: state == 'active' ? 0 : 3) : (out: 'no', code: restart),
          <String>[]);
      final out = await run(ScriptTemplate.restartService, c);
      expect(out.result!.status == ScriptRunStatus.ok, ok, reason: '$restart $state ${out.result!.error}');
    }
  });

  test('ask a switch: what show version prints', () async {
    late FakeNetworkDevice d;
    final c = TestConnector((host) async {
      d = FakeNetworkDevice(hostname: host.name);
      return d;
    });
    c.onListen = (shell) => (shell as FakeNetworkDevice).connect();
    final out = await run(ScriptTemplate.askSwitch, c);
    expect(out.result!.status, ScriptRunStatus.ok, reason: '${out.result!.error}');
    expect(d.commandLog, ['terminal length 0', 'show version']);
  });

  test('each names its language for the page', () {
    expect([for (final t in ScriptTemplate.values) scriptLanguageOf(t.source)],
        [ScriptLanguage.javascript, ScriptLanguage.javascript, ScriptLanguage.python]);
  });

  testWidgets('line numbers: one for each line, a wrapped line keeps one, an empty last line has its own',
      (tester) async {
    List<String> of(String text, {double width = 400}) => ScriptLineNumbers(
          text: text,
          style: const TextStyle(fontSize: 10, height: 2),
          numberColor: const Color(0xFF888888),
          textWidth: width,
          top: 0,
          scaler: TextScaler.noScaling,
        ).rows();
    expect(of('a\n\nb'), ['1', '2', '3']);
    expect(of('a\n'), ['1', '2']);
    expect(of(''), ['1']);
    // The test font is as wide as it is high: 12 characters in 100 are two rows.
    expect(of('aaaaaaaaaaaa\nb', width: 100), ['1', '', '2']);
  });

  for (final platform in [TargetPlatform.windows, TargetPlatform.android]) {
    testWidgets('line numbers start where the text beside them does (${platform.name})', (tester) async {
      debugDefaultTargetPlatformOverride = platform;
      final c = ScriptSourceController()..text = 'one\ntwo\nthree';
      addTearDown(c.dispose);
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: ScriptCodeField(
              fieldKey: const ValueKey('f'), controller: c, label: 'JavaScript', header: const SizedBox(), minLines: 5),
        ),
      ));
      final text = tester.renderObject<RenderEditable>(
          find.descendant(of: find.byType(EditableText), matching: find.byWidgetPredicate((w) => '${w.runtimeType}' == '_Editable')));
      final paint = tester.renderObject<RenderCustomPaint>(find.byKey(const ValueKey('script-line-numbers')));
      final numbers = paint.painter! as ScriptLineNumbers;
      final textTop = text.localToGlobal(Offset.zero).dy;
      final gutterTop = paint.localToGlobal(Offset.zero).dy;
      expect(gutterTop + numbers.top, textTop);
      expect(text.preferredLineHeight,
          (TextPainter(
            text: TextSpan(text: '1', style: numbers.style),
            textDirection: TextDirection.ltr,
            strutStyle: codeStrut(numbers.style),
          )..layout())
              .height);
      debugDefaultTargetPlatformOverride = null;
    });
  }
}
