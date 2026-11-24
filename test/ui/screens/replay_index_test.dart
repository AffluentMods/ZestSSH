import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/providers/desktop_providers.dart' show RecordingEntry;
import 'package:zestssh/ui/screens/replay/replay_index.dart';

/// A replay's chapters are the commands typed at a prompt, read from the
/// recorded output (as the shell echoed them), with the shell's own marks
/// where it sends them; a command whose output looks like an error is marked,
/// by its exit code where the shell says one. Find maps a match to the piece
/// of output where its line ended.
void main() {
  RecordingEntry at(int seconds, String data) => RecordingEntry(timestamp: Duration(seconds: seconds), data: data);
  const g = '\x1b[32m', o = '\x1b[0m';
  const prompt = '${g}deploy@web-01$o:~\$ ';

  test('commands typed at a prompt, echoed a key at a time, are chapters; errors are marked', () {
    final frames = [
      at(0, 'Welcome to Ubuntu 24.04.3 LTS\r\n\r\n'),
      at(1, prompt),
      // Typed one key at a time, with a slip mended by backspace.
      at(2, 'd'), at(2, 'f'), at(3, '\b \b'), at(3, 'o'), at(3, 'c'), at(4, 'k'), at(4, 'e'), at(4, 'r'),
      at(5, ' ps\r\n'),
      at(5, 'CONTAINER ID   IMAGE\r\n'),
      at(6, prompt),
      at(20, 'cat /etc/shadow\r\n'),
      at(20, 'cat: /etc/shadow: Permission denied\r\n'),
      at(21, prompt),
      // Enter on an empty prompt is no command.
      at(30, '\r\n'),
      at(30, prompt),
      at(40, 'npm test\r\n'),
      at(45, 'Tests: 12 passed, 0 failed\r\n'),
      at(46, prompt),
      at(50, 'ls nothere\r\n'),
      at(50, "ls: cannot access 'nothere': No such file or directory\r\n"),
      at(51, prompt),
    ];
    final index = ReplayIndex.build(frames);
    expect([for (final c in index.chapters) c.command], ['docker ps', 'cat /etc/shadow', 'npm test', 'ls nothere']);
    expect([for (final c in index.chapters) c.at.inSeconds], [5, 20, 40, 50]);
    expect([for (final c in index.chapters) c.failed], [false, true, false, true]);
    expect(index.chapters[1].errorLine, 'cat: /etc/shadow: Permission denied');
    expect(index.chapters[0].frame, 10, reason: 'the piece in which the line ended');
  });

  test('other prompts: [user@host dir]#, zsh on a Mac, PowerShell, cmd.exe', () {
    final frames = [
      at(0, '[root@db-primary ~]# systemctl status nginx\r\n'),
      at(1, 'alex@laptop ~ % brew update\r\n'),
      at(2, 'PS C:\\Users\\alex> Get-Process\r\n'),
      at(3, 'C:\\Users\\alex>dir\r\n'),
      at(4, '(venv) deploy@web-01:~/app\$ python manage.py migrate\r\n'),
    ];
    expect([for (final c in ReplayIndex.build(frames).chapters) c.command],
        ['systemctl status nginx', 'brew update', 'Get-Process', 'dir', 'python manage.py migrate']);
  });

  test("the shell's own marks: the command after OSC 133;B, its result from 133;D, over what its output reads like",
      () {
    const a = '\x1b]133;A\x07', bMark = '\x1b]133;B\x07';
    final frames = [
      at(0, '$a~/app ❯ $bMark'),
      at(1, 'make build\r\n'),
      at(2, 'error: nothing to do, but this exits 0\r\n'),
      at(2, '\x1b]133;D;0\x07'),
      at(3, '$a~/app ❯ $bMark'),
      at(4, 'make deploy\r\n'),
      at(5, 'deploying...\r\n'),
      // The mark split across two pieces of output.
      at(6, '\x1b]133;'),
      at(6, 'D;2\x1b\\'),
      at(7, '$a~/app ❯ $bMark'),
    ];
    final chapters = ReplayIndex.build(frames).chapters;
    expect([for (final c in chapters) c.command], ['make build', 'make deploy']);
    expect(chapters[0].exitCode, 0);
    expect(chapters[0].failed, isFalse, reason: 'the shell said 0; an error-like line does not overrule it');
    expect(chapters[1].exitCode, 2);
    expect(chapters[1].failed, isTrue);
  });

  test('a line drawn over (a carriage return and an erase) reads as it was shown', () {
    final frames = [
      at(0, prompt),
      at(1, 'git sttaus'),
      // The line editor redraws the line after a correction.
      at(2, '\r\x1b[K${prompt}git status\r\n'),
      at(2, 'On branch main\r\n'),
      at(3, prompt),
    ];
    expect([for (final c in ReplayIndex.build(frames).chapters) c.command], ['git status']);
  });

  test('find: every match, any case, as the piece where its line ended', () {
    final frames = [
      at(0, prompt),
      at(1, 'redis-cli ping\r\n'),
      at(2, 'Could not connect to Redis\r\n'),
      at(3, prompt),
      at(4, 'echo done\r\n'),
    ];
    final index = ReplayIndex.build(frames);
    expect(index.find('redis'), [1, 2]);
    expect(index.find('REDIS-CLI'), [1]);
    expect(index.find('nowhere'), isEmpty);
    expect(index.find('  '), isEmpty);
    // The last line, which ended in the last piece.
    expect(index.find('echo'), [4]);
  });

  test('an empty recording has no chapters and finds nothing', () {
    final index = ReplayIndex.build(const []);
    expect(index.chapters, isEmpty);
    expect(index.find('x'), isEmpty);
  });
}
