import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/features/script_recorder/script_recorder.dart';

/// The screen as a test sets it.
class FakeScreen implements RecorderScreen {
  @override
  String cursorLine = '';
  @override
  String lastLineShown = '';
  @override
  bool fullScreen = false;
}

/// A pretend terminal and its shell: what is typed reaches the recorder first (as the app's
/// terminal hands it on), then, where the shell echoes, shows on the cursor's line and comes back
/// as output.
class Term {
  /// Its clock stands still unless [clock] moves it.
  Term({DateTime Function()? clock}) : rec = ScriptRecorder(clock: clock ?? () => DateTime(2026, 11, 24, 10));

  final ScriptRecorder rec;
  final screen = FakeScreen();
  bool echo = true;

  /// The host prints [text] on a new line and leaves the cursor after it.
  void prompt(String text) {
    if (screen.cursorLine.trim().isNotEmpty) screen.lastLineShown = screen.cursorLine;
    screen.cursorLine = text;
    rec.output(text);
  }

  /// Keys typed one by one, each echoed where the shell echoes.
  void type(String keys) {
    for (final c in keys.split('')) {
      rec.typed(c, screen);
      if (echo && c.codeUnitAt(0) >= 0x20) {
        screen.cursorLine += c;
        rec.output(c);
      }
    }
  }

  /// Enter, and the line's end as the host prints it.
  void enter() {
    rec.typed('\r', screen);
    rec.output('\r\n');
    screen.lastLineShown = screen.cursorLine;
    screen.cursorLine = '';
  }

  List<RecordedStep> get steps => rec.finish().steps;
}

const kPrompt = 'deploy@web-01:~\$ ';
const kShown = 'deploy@web-01:~\$';

void main() {
  test('a command typed at an echoing prompt is kept, with the prompt it was typed at', () {
    final t = Term()
      ..prompt(kPrompt)
      ..type('whoami')
      ..enter()
      ..prompt(kPrompt);
    expect(t.steps, [const RecordedLine(prompt: kShown, text: 'whoami')]);
  });

  group('secrets', () {
    test('a sudo password prompt: nothing of what is typed is held, even while it is typed', () {
      final t = Term()
        ..prompt(kPrompt)
        ..type('sudo -k; sudo true')
        ..enter()
        ..prompt('[sudo] password for deploy: ')
        ..echo = false;
      for (final c in 'hunter2-secret'.split('')) {
        t.type(c);
        expect(t.rec.holdsText, isFalse, reason: 'a password prompt holds nothing typed there');
      }
      t
        ..enter()
        ..echo = true
        ..prompt(kPrompt);
      final steps = t.steps;
      expect(steps, [
        const RecordedLine(prompt: kShown, text: 'sudo -k; sudo true'),
        const RecordedSecret(prompt: '[sudo] password for deploy:'),
      ]);
      expect(steps.toString(), isNot(contains('hunter2')));
    });

    test('an ssh passphrase prompt is a secret', () {
      final t = Term()
        ..prompt("Enter passphrase for key '/home/deploy/.ssh/id_ed25519': ")
        ..echo = false
        ..type('correct horse battery')
        ..enter();
      expect(t.steps, [const RecordedSecret(prompt: "Enter passphrase for key '/home/deploy/.ssh/id_ed25519':")]);
    });

    test('a prompt that names no password but does not echo: held until the line ends, then dropped', () {
      final t = Term()
        ..prompt('Value: ')
        ..echo = false
        ..type('s3cr3t-value');
      expect(t.rec.holdsText, isTrue);
      t.rec.typed('\r', t.screen);
      expect(t.rec.holdsText, isTrue, reason: 'its echo may still come');
      // The host ends the line, with nothing of it shown.
      t.rec.output('\r\n');
      expect(t.rec.holdsText, isFalse);
      expect(t.steps, [const RecordedSecret(prompt: 'Value:')]);
    });

    test('a prompt that does echo, and names no password, keeps what was typed', () {
      final t = Term()
        ..prompt('Name: ')
        ..type('zest')
        ..enter();
      expect(t.steps, [const RecordedLine(prompt: 'Name:', text: 'zest')]);
    });

    test('no echo and no line end: after the wait, nothing of it is kept', () {
      var now = DateTime(2026, 11, 24, 10);
      final t = Term(clock: () => now)
        ..prompt('Value: ')
        ..echo = false
        ..type('quiet-one');
      t.rec.typed('\r', t.screen);
      now = now.add(const Duration(seconds: 2));
      t.rec.tick();
      expect(t.rec.holdsText, isTrue);
      now = now.add(kRecorderEchoWait);
      t.rec.tick();
      expect(t.rec.holdsText, isFalse);
      expect(t.steps, [const RecordedSecret(prompt: 'Value:', waitedMs: 0)]);
    });

    test('a saved password typed for the person (Type a saved password) is a secret, none of it held', () {
      final t = Term()..prompt('Password: ');
      t.rec.typedSecret(t.screen);
      t.rec.typed('not-held', t.screen);
      expect(t.rec.holdsText, isFalse);
      t.enter();
      expect(t.steps, [const RecordedSecret(prompt: 'Password:')]);
    });

    test('a command that looks like it carries a password is not kept', () {
      final t = Term()
        ..prompt(kPrompt)
        ..type('mysql -uroot -phunter2 shop')
        ..enter();
      final steps = t.steps;
      expect(steps, [const RecordedNote(RecordedNoteKind.looksSecret, prompt: kShown)]);
      expect(steps.toString(), isNot(contains('hunter2')));
    });

    test('ZestSSH locking settles a line waiting for its echo: nothing of it kept', () {
      final t = Term()
        ..prompt('Value: ')
        ..echo = false
        ..type('abc');
      t.rec.typed('\r', t.screen);
      t.rec.lock();
      expect(t.rec.holdsText, isFalse);
      expect(t.steps, [const RecordedSecret(prompt: 'Value:')]);
    });

    test('the words of a password prompt, in the languages sudo speaks', () {
      for (final p in [
        '[sudo] password for deploy:',
        'Password:',
        "Enter passphrase for key '/home/deploy/.ssh/id_ed25519':",
        'Enter PIN for authenticator:',
        'Verification code:',
        '[sudo] Passwort für deploy:',
        '[sudo] contraseña para deploy:',
        '[sudo] mot de passe de deploy :',
        '[sudo] пароль для deploy:',
        '[sudo] deploy 的密码：',
        '[sudo] deploy のパスワード:',
        'Remember password?',
      ]) {
        expect(promptAsksForSecret(p), isTrue, reason: p);
      }
      for (final p in ['deploy@web-01:~\$', 'deploy@token-server:~\$', 'Name:', 'Continue? [Y/n]', '>>> ', 'mysql>']) {
        expect(promptAsksForSecret(p), isFalse, reason: p);
      }
    });
  });

  group('keys that are not text', () {
    test('Tab completion: the line as the screen shows it at Enter', () {
      final t = Term()
        ..prompt(kPrompt)
        ..type('systemctl sta');
      t.rec.typed('\t', t.screen);
      // The shell completes the word.
      t.screen.cursorLine = '${kPrompt}systemctl status';
      t.rec.output('tus');
      t
        ..type(' nginx')
        ..enter();
      expect(t.steps, [const RecordedLine(prompt: kShown, text: 'systemctl status nginx', edited: true)]);
    });

    test('the history (an arrow): the line recalled, as shown', () {
      final t = Term()..prompt(kPrompt);
      t.rec.typed('\x1b[A', t.screen);
      t.screen.cursorLine = '${kPrompt}uptime';
      t.enter();
      expect(t.steps, [const RecordedLine(prompt: kShown, text: 'uptime', edited: true)]);
    });

    test('Backspace is followed', () {
      final t = Term()
        ..prompt(kPrompt)
        ..type('lss');
      t.rec.typed('\x7f', t.screen);
      t.screen.cursorLine = '${kPrompt}ls';
      t.enter();
      expect(t.steps, [const RecordedLine(prompt: kShown, text: 'ls')]);
    });

    test('Ctrl+C on an empty line is a key of its own; on a line with text it gives the line up', () {
      final t = Term()
        ..prompt(kPrompt)
        ..type('ping 10.50.0.11')
        ..enter();
      t.rec.typed('\x03', t.screen);
      t
        ..prompt(kPrompt)
        ..type('half a line');
      t.rec.typed('\x03', t.screen);
      t
        ..prompt(kPrompt)
        ..type('pwd')
        ..enter();
      expect(t.steps, [
        const RecordedLine(prompt: kShown, text: 'ping 10.50.0.11'),
        const RecordedKey(RecordedKeyKind.ctrlC),
        const RecordedLine(prompt: kShown, text: 'pwd'),
      ]);
    });

    test('a full-screen program: one note, none of its keys', () {
      final t = Term()
        ..prompt(kPrompt)
        ..type('vim notes.txt')
        ..enter();
      t.screen.fullScreen = true;
      t.rec.typed('ihello\x1b:wq\r', t.screen);
      t.rec.typed('more', t.screen);
      t.screen.fullScreen = false;
      t
        ..prompt(kPrompt)
        ..type('ls')
        ..enter();
      expect(t.steps, [
        const RecordedLine(prompt: kShown, text: 'vim notes.txt'),
        const RecordedNote(RecordedNoteKind.fullScreen),
        const RecordedLine(prompt: kShown, text: 'ls'),
      ]);
    });
  });

  test('a command pasted with its Enter, its echo after: kept once the echo comes', () {
    final t = Term()..prompt(kPrompt);
    t.rec.typed('df -h\r', t.screen);
    expect(t.rec.holdsText, isTrue);
    t.rec.output('df -h\r\nFilesystem Size\r\n');
    t.prompt(kPrompt);
    expect(t.steps, [const RecordedLine(prompt: kShown, text: 'df -h')]);
  });

  test('two lines pasted at once: the second is kept only once its own prompt line shows it', () {
    final t = Term()..prompt(kPrompt);
    t.rec.typed('echo one\recho two\r', t.screen);
    t.rec.output('echo one\r\none\r\n${kPrompt}echo two\r\ntwo\r\n$kPrompt');
    expect(t.steps, [
      const RecordedLine(prompt: kShown, text: 'echo one'),
      const RecordedLine(prompt: kShown, text: 'echo two'),
    ]);
  });

  test('a prompt on the line above a blank cursor line is the prompt', () {
    final t = Term();
    t.screen
      ..lastLineShown = 'Type the release name and press Enter.'
      ..cursorLine = '';
    t
      ..type('4.3.1')
      ..enter();
    expect(t.steps, [const RecordedLine(prompt: 'Type the release name and press Enter.', text: '4.3.1')]);
  });

  test('how long the person waited before typing is kept (a long command before it)', () {
    var now = DateTime(2026, 11, 24, 10);
    final t = Term(clock: () => now)
      ..prompt(kPrompt)
      ..type('apt-get upgrade -y')
      ..enter();
    now = now.add(const Duration(seconds: 95));
    t
      ..prompt(kPrompt)
      ..type('uptime')
      ..enter();
    expect((t.steps[1] as RecordedLine).waitedMs, 95000);
  });

  test('the prompt ends the recording where the session still shows one', () {
    final t = Term()
      ..prompt(kPrompt)
      ..type('ls')
      ..enter()
      ..prompt(kPrompt);
    expect(t.rec.finish(screen: t.screen).endPrompt, kShown);
  });
}
