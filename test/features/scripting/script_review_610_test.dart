import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/features/scripting/script_host.dart';

/// The 6.1.0 review of scripting.
void main() {
  test('masking a password printed many times takes time as long as the text, not its square', () {
    // What a session printed, a script printed or a run gave back, with a password of the run in it on every
    // line, and another password of the run that is not in it: masked on the app's own thread.
    final text = 'Secr3t!x\n' * 32000;
    final took = Stopwatch()..start();
    final masked = maskScriptSecrets(text, {'Secr3t!x', 'other-password-1'});
    took.stop();
    expect(masked, '$kScriptSecretMask\n' * 32000);
    expect(took.elapsed, lessThan(const Duration(seconds: 2)));

    // As it was: the longest first, the first found first, pieces in what the line held before.
    expect(maskScriptSecrets('abcd abc bc', {'bc', 'abcd'}), '$kScriptSecretMask a$kScriptSecretMask $kScriptSecretMask');
    final typed = maskScriptTyped('pw: Sec', 'r3t!x and Secr3t!x', {'Secr3t!x'});
    expect(typed.pending, 'pw: $kScriptSecretMask');
    expect(typed.text, '$kScriptSecretMask and $kScriptSecretMask');
  });
}
