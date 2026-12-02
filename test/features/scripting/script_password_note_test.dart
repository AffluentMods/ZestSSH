import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/features/scripting/script_password_note.dart';

/// The note a script gets as it is saved where a line looks like a password (a
/// security review part 3). The lines the review found leaking through read_script's scrub are each found here; the
/// usual lines of a script are not. A best effort: it says, it never refuses.
void main() {
  test('the ways a password is written into a script are found, line by line', () {
    for (final line in [
      "const pw = 'S3cretPw';",
      'const password = "hunter22";',
      'let apiKey = `sk-live-1234`;',
      "s.run('mysql -u root -pS3cretPw shop');",
      "s.run('mysqldump --password=S3cretPw shop');",
      "s.run('sshpass -p S3cretPw ssh web-01');",
      "s.run('PGPASSWORD=S3cretPw psql -h db');",
      "s.run('curl -u deploy:S3cretPw https://example.com/api');",
      "s.run(\"echo 'S3cretPw' | sudo -S systemctl restart app\");",
      "s.run('git clone https://deploy:S3cretPw@example.com/app.git');",
    ]) {
      expect(scriptPasswordLines(line), [1], reason: line);
    }
  });

  test('a literal sent right after a password prompt is found, not one sent elsewhere', () {
    const source = '''
const s = zest.connect('db-01');
s.send('sudo -i\\n');
s.wait('assword');
s.send('hunter22\\n');
s.send('uptime\\n');
''';
    expect(scriptPasswordLines(source), [4]);
  });

  test('the usual lines of a script are not taken for passwords', () {
    const source = '''
// zest-api: 1
// The password is kept in ZestSSH: zest.secret types it.
const s = zest.connect('db-01');
const prompt = /assword/;
s.wait(prompt);
s.send(zest.secret('db admin'));
const host = 'web-01';
s.run('mysql -u root -p shop');
s.run('uptime');
const secretName = 'db admin';
''';
    expect(scriptPasswordLines(source), isEmpty);
  });

  // Saving runs the note on the app's own thread, and a draft an AI app left may be one long line:
  // patterns with a start that matches at many places and "anything to the end" took time squared
  // (19 s for an 80 KB line).
  test('one long line is read in time as long as it is, whatever it repeats', () {
    final clock = Stopwatch()..start();
    for (final piece in ['wait(', 'curl ', 'mysql ', 'mysqldump ', 'a://', 'waitwaitwait ', 'xyz']) {
      final line = piece * (200000 ~/ piece.length);
      expect(scriptPasswordLines(line), isEmpty, reason: piece);
    }
    // A long line of waits that ends with a prompt's word is one, and the literal sent next is found.
    expect(scriptPasswordLines("${'wait(' * 40000}'password')\ns.send('hunter22\\n');"), [2]);
    expect(clock.elapsed, lessThan(const Duration(seconds: 3)));
  });

  test('what the patterns found before, they find in a long line too', () {
    final filler = 'x ' * 50000;
    for (final line in [
      "s.run('mysql $filler -pS3cretPw shop');",
      "s.run('mysqldump $filler --password=S3cretPw shop');",
      "s.run('curl $filler -u deploy:S3cretPw https://example.com/api');",
      "s.run('git clone $filler https://deploy:S3cretPw@example.com/app.git');",
      "s.run('see svn+ssh://deploy:S3cretPw@example.com/app');",
    ]) {
      expect(scriptPasswordLines(line), [1], reason: line.replaceAll(filler, '...'));
    }
    // A prompt waited for, the literal after it the password; a word before the bracket is no wait call.
    expect(scriptPasswordLines("s.waitFor  ($filler/password:/i);\ns.send('hunter22\\n');"), [2]);
    expect(scriptPasswordLines("await waitpassword('x');\ns.send('hunter22\\n');"), isEmpty,
        reason: "the prompt's word is looked for after the bracket, as the pattern had it");
    expect(scriptPasswordLines("await waitpassword('Password:');\ns.send('hunter22\\n');"), [2]);
    expect(scriptPasswordLines("await wait password('x');\ns.send('hunter22\\n');"), isEmpty);
    expect(scriptPasswordLines("s.run('ftp://:3x');"), isEmpty, reason: 'no user before the colon');
  });
}
