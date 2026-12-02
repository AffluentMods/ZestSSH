import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/features/logon_actions/logon_actions.dart';

void main() {
  const actions = LogonActions(steps: [
    LogonStep.wait('Username:'),
    LogonStep.send('admin'),
    LogonStep.wait(r'[Pp]assword:\s*$', regex: true, caseSensitive: false, timeoutSeconds: 12),
    LogonStep.password('db admin'),
    LogonStep.wait('>'),
    LogonStep.send('enable', enter: true),
    LogonStep.enter(),
  ]);

  test('they are kept and read back as they were', () {
    final read = LogonActions.decode(actions.encode());
    expect(read, actions);
    expect(LogonActions.sanitize(actions.encode()), actions.encode());
    expect(LogonActions.decode(LogonActions.empty.encode()), LogonActions.empty);
  });

  test('nothing that reads as no actions is kept', () {
    for (final bad in [
      '',
      'not json',
      '{"steps":[]}', // no version
      '{"v":2,"steps":[]}', // a later format
      '{"v":1,"steps":[{"kind":"wait"}]}',
      '{"v":1,"steps":[{"kind":"send","text":""}]}',
      '{"v":1,"steps":[{"kind":"wait","text":"x","timeout":0}]}',
      '{"v":1,"steps":[{"kind":"wait","text":"x","timeout":3601}]}',
      '{"v":1,"steps":[{"kind":"run","text":"rm -rf /"}]}',
    ]) {
      expect(LogonActions.decode(bad), isNull, reason: bad);
    }
    final many = '{"v":1,"steps":[${List.filled(kLogonMaxSteps + 1, '{"kind":"enter"}').join(',')}]}';
    expect(LogonActions.decode(many), isNull);
  });

  test('a send holds no hidden character: a line end, a tab, an escape or a direction mark', () {
    for (final text in ['enable\nreload', 'a\tb', 'x\x1b[2J', 'abc\u202Eevil', 'zero\u200Bwidth', 'del\x7f']) {
      expect(LogonStep.send(text).problem, LogonStepProblem.hidden, reason: text);
      expect(LogonStep.wait(text).problem, LogonStepProblem.hidden, reason: text);
    }
    expect(const LogonStep.send('show run | include hostname').problem, isNull);
    expect(const LogonStep.send('Grüße, 你好').problem, isNull);
  });

  test('a regular expression that could hold up the app is refused where it is typed, and kept where it arrives',
      () {
    const slow = LogonStep.wait(r'(a+)+$', regex: true);
    expect(slow.problem, LogonStepProblem.patternRefused);
    expect(const LogonStep.wait('(', regex: true).problem, LogonStepProblem.patternInvalid);
    expect(const LogonStep.wait(r'[$#]\s*$', regex: true).problem, isNull);
    // Arrived by sync: kept, so the run can say why it does not go on.
    final arrived = LogonActions.decode(const LogonActions(steps: [slow]).encode());
    expect(arrived, isNotNull);
    expect(arrived!.firstProblem, (index: 0, problem: LogonStepProblem.patternRefused));
    // As text, the same characters are just text.
    expect(const LogonStep.wait(r'(a+)+$').problem, isNull);
  });

  test("a team's host keeps none that type a saved password, nor the Telnet tick", () {
    expect(LogonActions.forTeam(actions.encode()), isNull);
    const plain = LogonActions(steps: [LogonStep.wait('login:'), LogonStep.send('guest')], passwordsOverTelnet: true);
    final kept = LogonActions.decode(LogonActions.forTeam(plain.encode()))!;
    expect(kept.steps, plain.steps);
    expect(kept.passwordsOverTelnet, isFalse);
  });

  test('what a host keeps after its form is saved', () {
    expect(LogonActions.toKeep(LogonActions.empty, null), isNull, reason: 'never had any: still none');
    expect(LogonActions.toKeep(LogonActions.empty, actions.encode()), '{"v":1,"steps":[]}');
    expect(LogonActions.toKeep(actions, null), actions.encode());
  });

  test('any change is another fingerprint, the Telnet tick too', () {
    final print = actions.fingerprint;
    expect(LogonActions.decode(actions.encode())!.fingerprint, print);
    expect(actions.copyWith(passwordsOverTelnet: true).fingerprint, isNot(print));
    expect(actions.copyWith(steps: [...actions.steps.reversed]).fingerprint, isNot(print));
    expect(actions.copyWith(steps: [...actions.steps]..[1] = const LogonStep.send('root')).fingerprint, isNot(print));
  });

  test('as a script, each step is one of the engine\'s calls, and a password only by its name', () {
    final script = actions.asScript();
    expect(script, contains('await session.waitFor("Username:", { timeoutMs: 30000 });'));
    expect(script, contains(r'await session.send("admin\n");'));
    expect(script, contains('await session.send(zest.secret("db admin"));'));
    expect(script, contains(r'await session.send("\n");'));
  });

  test('a log line never says what a step holds', () {
    expect('${actions.steps[3]}', 'LogonStep(password)');
    expect('$actions', 'LogonActions(7 steps)');
  });
}
