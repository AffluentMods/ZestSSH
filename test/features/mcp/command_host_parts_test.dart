import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/features/mcp/command_host_parts.dart';
import 'package:zestssh/features/mcp/widgets/mcp_dialogs.dart' show mcpCommandSpans;

/// The parts of a command the host's shell fills in when it runs (5.5): what the question an AI
/// app's command waits on draws marked. Each row: the command, the parts found (as text), and
/// whether any is produced on the host as it runs (which turns the question to its warning).
void main() {
  /// The parts of [command] as their text, each with its kind's first letter (v: a value kept on
  /// the host, p: produced as it runs).
  List<String> parts(String command) => [
        for (final p in hostFilledParts(command))
          '${p.kind == HostFilledKind.value ? 'v' : 'p'}:${command.substring(p.start, p.end)}',
      ];

  const table = <(String, List<String>)>[
    // Nothing for the host to fill in.
    ('sudo systemctl restart nginx', []),
    ('uptime', []),
    ('', []),
    ('echo 5\$', []),
    ('echo \$ 5', []),
    ('test 1 != 2', []),
    ('[ ! -f /etc/x ] && echo no', []),
    // A value kept on the host.
    (r'tar czf /srv/backup/$STAMP.tgz /var/www', [r'v:$STAMP']),
    (r'echo $HOME/$USER', [r'v:$HOME', r'v:$USER']),
    (r'echo "$HOME"', [r'v:$HOME']),
    (r'echo ${HOME}', [r'v:${HOME}']),
    (r'echo ${NAME:-web}-01', [r'v:${NAME:-web}']),
    (r'kill $1 $? $$ $!', [r'v:$1', r'v:$?', r'v:$$', r'v:$!']),
    (r'echo $_x9y z', [r'v:$_x9y']),
    // Produced as it runs.
    (r'rm -rf $(cat /tmp/old-builds.txt)', [r'p:$(cat /tmp/old-builds.txt)']),
    (r'echo $((1 + 2))', [r'p:$((1 + 2))']),
    // Nested: one part, to the bracket that closes the first.
    (r'ls $(dirname $(which nginx)) -l', [r'p:$(dirname $(which nginx))']),
    (r'echo "$(echo ")")" x', [r'p:$(echo ")']),
    (r"echo $(echo ')') x", [r"p:$(echo ')')"]),
    (r'echo ${X:-$(id)}', [r'p:${X:-$(id)}']),
    ('rm `cat list`', ['p:`cat list`']),
    ('echo "`id`" and `whoami`', ['p:`id`', 'p:`whoami`']),
    (r'eval "$CMD"', ['p:eval', r'v:$CMD']),
    ("sh -c 'eval x'", ['p:eval']),
    ('mongosh --eval "db.stats()"', ['p:eval']),
    // The word alone: not inside another.
    ('cat retrieval.txt evaluate.sh my_eval', []),
    // In single quotes nothing is filled in; a backslash keeps the sign after it.
    (r"echo '$HOME' '$(id)' '`id`'", []),
    (r'echo \$HOME \`id\` \$(id)', []),
    (r"""echo 'it'"'"'s $HOME'""", []),
    (r"""echo "it's $HOME" '$USER'""", [r'v:$HOME']),
    // Never closed: marked to the end.
    (r'echo $(cat /etc/passwd', [r'p:$(cat /etc/passwd']),
    ('echo `id', ['p:`id']),
    (r'echo ${HOME', [r'v:${HOME']),
    // Codes that spell other text than is read, and an earlier command put in this one's place.
    (r"$'\x72\x6d' -rf /srv", [r"p:$'\x72\x6d'"]),
    ('sudo !!', ['p:!!']),
    (r'ls !$ && echo "!cat"', [r'p:!$', 'p:!cat']),
    (r"echo '!!' \!!", []),
  ];

  for (final (command, expected) in table) {
    test('"$command"', () {
      expect(parts(command), expected);
      expect(hostProducesPartOf(command), expected.any((p) => p.startsWith('p:')));
    });
  }

  test('the parts are in order, none inside another, each within the command', () {
    for (final (command, _) in table) {
      var from = 0;
      for (final p in hostFilledParts(command)) {
        expect(p.start, greaterThanOrEqualTo(from), reason: command);
        expect(p.end, greaterThan(p.start), reason: command);
        expect(p.end, lessThanOrEqualTo(command.length), reason: command);
        from = p.end;
      }
    }
  });

  test('a command of 4096 characters is read through', () {
    final command = '${'x' * 4000} \$HOME ${'y' * 80} \$(id)';
    expect(parts(command), [r'v:$HOME', r'p:$(id)']);
  });

  test('the box draws every character of the command once, marked or not, and a character that would show as '
      'nothing as its code inside a marked part too', () {
    const command = r'tar czf /srv/$STAMP.tgz $(ls /var)';
    final spans = mcpCommandSpans(command, marked: true);
    expect(spans.map((s) => s.text).join(), command);
    expect([for (final s in spans) if (s.filled) s.text], [r'$STAMP', r'$(ls /var)']);
    expect(mcpCommandSpans(command, marked: false).any((s) => s.filled), isFalse, reason: 'a script\'s own command');
    // A Hangul filler draws nothing: its code, and still marked.
    final unseen = mcpCommandSpans('echo \$(ls ㅤ)', marked: true);
    expect([for (final s in unseen) (s.text, s.code, s.filled)], [
      ('echo ', false, false),
      (r'$(ls ', false, true),
      ('U+3164', true, true),
      (')', false, true),
    ]);
  });
}
