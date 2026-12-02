import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/features/scripting/ssh_script_host.dart';

import 'script_test_support.dart';

Future<void> _settle() async {
  for (var i = 0; i < 20; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

/// What a script's session printed before a password was typed, read once it was: every password
/// is masked whole, whichever was typed first. (They were masked one after the other in the order
/// they were typed: a shorter one inside a longer one broke the longer one up, and its rest
/// showed.) Passwords and hosts are made up.
void main() {
  test('a password inside a longer one, typed first, does not leave the rest of the longer one showing', () async {
    final secrets = <String>{};
    final shell = ScriptedShell();
    final text = ScriptSessionText(host: kWeb, secrets: secrets)..attach(shell);
    shell.print('${kPrompt}echo demo-pass-2026-long\r\ndemo-pass-2026-long\r\n');
    await _settle();
    // Typed later in the run: the shorter first.
    secrets
      ..add('demo-pass')
      ..add('demo-pass-2026-long');
    final shown = text.pendingFromMark()['text'] as String;
    expect(shown, isNot(contains('2026-long')));
    expect(shown, contains('echo ${'*' * 'demo-pass-2026-long'.length}'));
    await text.close();
  });

  test('two passwords that overlap are both masked where they meet', () async {
    final secrets = <String>{};
    final shell = ScriptedShell();
    final text = ScriptSessionText(host: kWeb, secrets: secrets)..attach(shell);
    shell.print('token alex-9031-deploy\r\n');
    await _settle();
    secrets
      ..add('alex-9031')
      ..add('9031-deploy');
    final shown = text.pendingFromMark()['text'] as String;
    expect(shown, contains('token ${'*' * 'alex-9031-deploy'.length}'));
    expect(shown, isNot(contains('alex')));
    await text.close();
  });
}
