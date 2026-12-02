import 'dart:ui' show Locale;

import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/features/script_recorder/script_draft.dart';
import 'package:zestssh/features/script_recorder/script_recorder.dart';
import 'package:zestssh/features/scripting/script_record.dart';
import 'package:zestssh/features/scripting/script_runner.dart';
import 'package:zestssh/features/scripting/ssh_script_host.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';

import '../scripting/script_test_support.dart';
import 'script_recorder_test.dart' show Term;

/// A recording written as a draft of the 5.0 engine: `zest.session.open` of the host, then for each
/// line `waitFor` its prompt and `send` it with Enter; a password typed where the terminal did not
/// show it is a `zest.secret` to name, never the password; and the draft runs, once the person
/// names the password, to the same end.
void main() {
  final words = ScriptDraftWords.of(lookupAppLocalizations(const Locale('en')));

  test('the draft of a recording, step by step', () {
    final draft = writeScriptDraft(
      steps: const [
        RecordedLine(prompt: r'deploy@web-01:~$', text: 'whoami'),
        RecordedLine(prompt: r'deploy@web-01:~$', text: 'sudo -k; sudo true'),
        RecordedSecret(prompt: '[sudo] password for deploy:'),
        RecordedLine(prompt: r'deploy@web-01:~$', text: 'systemctl status nginx', edited: true),
        RecordedKey(RecordedKeyKind.ctrlC),
        RecordedNote(RecordedNoteKind.fullScreen),
        RecordedLine(prompt: r'deploy@web-01:~$', text: 'apt-get upgrade -y', waitedMs: 95000),
      ],
      hostId: 'h1',
      hostName: 'web-01',
      when: 'Nov 24, 2026 10:02',
      words: words,
      endPrompt: r'deploy@web-01:~$',
    );
    expect(draft.secrets, 1);
    expect(draft.source, r'''
// zest-api: 1
// Recorded in ZestSSH in a session on web-01, Nov 24, 2026 10:02.
// A draft: it runs only once you save it in Scripts. Each step waits for the prompt a line was typed at, then types the line and Enter.
const s = await zest.session.open("h1"); // web-01

await s.waitFor("deploy@web-01:~$");
await s.send("whoami\n");

await s.waitFor("deploy@web-01:~$");
await s.send("sudo -k; sudo true\n");

await s.waitFor("[sudo] password for deploy:");
// Typed here where the terminal did not show it: nothing of it was kept. Put the name of a password saved in ZestSSH in place of this one.
await s.send(zest.secret("saved password 1"));

await s.waitFor("deploy@web-01:~$");
// Keys that edit the line were pressed here (Tab, the arrows, the history): this is the line as the terminal showed it.
await s.send("systemctl status nginx\n");

// Ctrl+C was pressed here.
await s.send("\u0003");

// A full-screen program (an editor, a pager) had the screen here: its keys were not recorded.

await s.waitFor("deploy@web-01:~$", { timeoutMs: 190000 });
await s.send("apt-get upgrade -y\n");

await s.waitFor("deploy@web-01:~$");
await s.close();
''');
  });

  test('a text in the draft reads as it runs: quotes, backslashes, control and hidden characters escaped', () {
    expect(jsStringLiteral(r'echo "a\b"'), r'"echo \"a\\b\""');
    expect(jsStringLiteral('tab\there\n'), r'"tab\there\n"');
    expect(jsStringLiteral('rm \u202Etxt.exe'), r'"rm \u202etxt.exe"');
    expect(jsStringLiteral('zero\u200Bwidth'), r'"zero\u200bwidth"');
    expect(jsStringLiteral('café'), '"café"');
  });

  test('a prompt with a clock in it is waited for by a regular expression, any time there', () {
    expect(waitForArgument(r'deploy@web-01:~$'), r'"deploy@web-01:~$"');
    expect(waitForArgument(r'[10:02:31] deploy@web-01:~$'), r'/\[\d{1,2}:\d{2}(?::\d{2})?\] deploy@web\-01:~\$/');
    final re = RegExp(r'\[\d{1,2}:\d{2}(?::\d{2})?\] deploy@web\-01:~\$');
    expect(re.hasMatch(r'[23:59:00] deploy@web-01:~$ '), isTrue);
  });

  test('a host name with a line break or a direction override cannot break out of its comment', () {
    final draft = writeScriptDraft(
      steps: const [RecordedLine(prompt: '', text: 'ls')],
      hostId: 'h1',
      hostName: 'web-01\nzest.fail("x")\u202E',
      when: 'now',
      words: words,
    );
    for (final line in draft.source.split('\n')) {
      if (line.contains('zest.fail')) expect(line.trimLeft().startsWith('//') || line.contains('; //'), isTrue, reason: line);
    }
    expect(draft.source, isNot(contains('\u202E')));
  });

  test('recorded, then run: the draft holds no password, and with one named it does what was done', () async {
    // The recording, as the person did it.
    final t = Term()
      ..prompt(kPrompt)
      ..type('whoami')
      ..enter()
      ..prompt(kPrompt)
      ..type('sudo -k; sudo true && echo sudo-ok')
      ..enter()
      ..prompt('[sudo] password for deploy: ')
      ..echo = false
      ..type('hunter2-long')
      ..enter()
      ..echo = true
      ..prompt(kPrompt)
      ..type('echo done')
      ..enter()
      ..prompt(kPrompt);
    final (:steps, :endPrompt) = t.rec.finish(screen: t.screen);
    final draft = writeScriptDraft(steps: steps, hostId: kWeb.id, hostName: kWeb.name, when: 'today', words: words, endPrompt: endPrompt);
    expect(draft.source, isNot(contains('hunter2')));
    expect(draft.secrets, 1);

    // The person names the password the placeholder stands for, as the draft asks.
    final source = draft.source.replaceAll('saved password 1', 'sudo deploy');
    final shell = ScriptedShell();
    shell.onLine = (s, line) {
      if (s.hidden) {
        s.hidden = false;
        s.print(line == 'hunter2-long' ? 'sudo-ok\r\n$kPrompt' : 'Sorry, try again.\r\n');
      } else if (line == 'whoami') {
        s.print('deploy\r\n$kPrompt');
      } else if (line.startsWith('sudo -k')) {
        s.hidden = true;
        s.print('[sudo] password for deploy: ');
      } else if (line == 'echo done') {
        s.print('done\r\n$kPrompt');
      }
    };
    shell.print('Welcome to web-01\r\n$kPrompt');
    final record = ScriptRunRecord(source: source);
    final host = SshScriptHost(
      hosts: TestHosts([kWeb]),
      connector: TestConnector((_) async => shell),
      secrets: (name) async => name == 'sudo deploy' ? 'hunter2-long' : null,
    );
    final r = await ScriptRunner().start(source, host, timeout: const Duration(seconds: 30), record: record).done;
    expect(r.status, ScriptRunStatus.ok, reason: '${r.error}');
    expect(shell.typed.join(), 'whoami\rsudo -k; sudo true && echo sudo-ok\rhunter2-long\recho done\r');
    expect(record.toPrettyJson(), isNot(contains('hunter2')));
  });
}
