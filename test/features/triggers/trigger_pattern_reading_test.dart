import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/features/triggers/trigger_engine.dart';
import 'package:zestssh/features/triggers/trigger_pattern_check.dart';

/// The check of a pattern's shape (trigger_pattern_check.dart) is only as good as
/// its reading of the pattern: where it takes an escape for another character than
/// the engine does, two alternatives that read the same text look apart, and a
/// pattern that goes through every way there is passes. Dart's RegExp, outside
/// unicode mode, reads the old escapes of JavaScript (`\040` is a space, `[\55]`
/// is `-`, `[\c1]` a control character), and `(\040| )+$` on thirty spaces and a
/// letter held the app for good. So the engine itself is asked here, character by
/// character, what each escape and each odd class reads, and the reader has to
/// say the same, or refuse to read it.
void main() {
  // The code units the engine is asked about: all of ASCII, a stretch past it,
  // and the odd ones (spaces past ASCII, letters whose case is an ASCII letter in
  // some tables, halves of a pair, the last one).
  final codes = <int>[
    for (var c = 0; c < 0x250; c++) c,
    0x390, 0x39c, 0x3a3, 0x3bc, 0x3c2, 0x3c3,
    0x1680, 0x1e9e, 0x2000, 0x2005, 0x200a, 0x200b, 0x2028, 0x2029, 0x202f, 0x205f, 0x212a, 0x212b, 0x3000, 0x9519,
    0xd83d, 0xde00, 0xfeff, 0xffff,
  ];

  /// Compares the reader's reading of [pattern] with the engine's. Returns false
  /// where there is nothing to compare: no pattern to the engine, or one the
  /// reader refuses or reads as more than characters in a row.
  bool compare(String pattern, {required bool ignoreCase}) {
    final RegExp whole;
    try {
      whole = RegExp('^(?:$pattern)\$', caseSensitive: !ignoreCase);
    } on FormatException {
      return false;
    }
    final reading = debugTriggerPatternCharacters(pattern, ignoreCase: ignoreCase);
    if (reading == null) return false;
    // A text the reader says it reads: the first ASCII character of each place.
    final text = <int>[];
    for (final holds in reading) {
      text.add(Iterable<int>.generate(128).firstWhere(holds, orElse: () => -1));
    }
    if (reading.length > 1 && text.contains(-1)) return false;
    final why = '${ignoreCase ? 'ignoring case, ' : ''}$pattern';
    if (reading.isEmpty) {
      expect(whole.hasMatch(''), isTrue, reason: '$why reads nothing');
      return true;
    }
    for (var at = 0; at < reading.length; at++) {
      for (final code in codes) {
        final engine = whole.hasMatch(String.fromCharCodes([...text]..[at] = code));
        if (code < 128) {
          expect(reading[at](code), engine, reason: '$why, place $at, character $code');
        } else if (engine) {
          // Past ASCII the reader may take a set for wider than it is, never narrower.
          expect(reading[at](code), isTrue, reason: '$why, place $at, character $code');
        }
      }
    }
    return true;
  }

  final printable = [for (var c = 0x20; c < 0x7f; c++) String.fromCharCode(c)];

  // Every run of one to three of these digits, and a few of four.
  List<String> digitRuns() {
    const digits = ['0', '1', '3', '4', '7', '8'];
    var runs = [...digits];
    final all = <String>['0000', '0377', '0400', '1234', '3777', '0089', '9', '19', '90', '99'];
    for (var length = 1; length <= 3; length++) {
      all.addAll(runs);
      runs = [for (final r in runs) for (final d in digits) '$r$d'];
    }
    return all;
  }

  test('every escape of one character is read as the engine reads it, in a class and outside one', () {
    final patterns = <String>{
      for (final c in printable) ...['\\$c', '[\\$c]', '[^\\$c]', '\\c$c', '[\\c$c]', '[a\\c$c]', '\\c${c}b'],
      for (final d in digitRuns()) ...['\\$d', '[\\$d]', '[^\\$d]', 'a\\${d}b', '[\\$d-\\x7e]'],
      for (final hex in ['', '4', '41', '413', 'g1', '4g', 'G', '-a', '{41}', '{4}'])
        for (final x in ['x', 'u', 'u00', 'u{', 'U', 'X'])
          for (final wrap in ['\\$x$hex', '[\\$x$hex]', 'a\\$x${hex}b']) wrap,
      r'\u0041', r'\u004', r'\u00413', r'\u017f', r'\u212a', r'\u0130', r'\u0131', r'\u00b5', r'\u03bc', r'\u039c', r'\u00df',
      r'[\u017f]', r'[\u212a]', r'[^\u017f]', r'[^\u212a]', r'[\u0130]', r'[\u0131]', r'[\u00b5]', r'[^\u00b5]',
      r'\ud83d\ude00', r'[\ud83d\ude00]', '\u{1f600}', '[\u{1f600}]', '\u00e9', '[\u00e9]', '[^\u00e9]', '\u9519', '[\u9519\u8bef]',
      r'\p{L}', r'\P{L}', r'[\p{L}]', r'\pL', r'\k', r'[\k]', r'\k<a', r'[\k<a>]', r'\e', r'\a', r'\h', r'\z', r'\Z', r'\A', r'\G', r'\R',
      r'\Qa\E', r'[\Q]', r'[\E]', r'[\b]', r'[\B]', r'[\-]', r'[a\-z]', r'[\]]', r'[\\]', r'[\[]', r'[\^]', r'[\/]', r'\/', r'\-',
      // Classes, plain and odd.
      '[]', '[^]', '[a]', '[^a]', '[a-]', '[-a]', '[a-c-e]', '[--/]', '[+--]', '[a-c]', '[^a-c]', '[Z-a]', '[A-z]', '[ -~]',
      r'[\d-a]', r'[a-\d]', r'[\w-\d]', r'[\d-\w]', r'[\s-a]', r'[\D]', r'[^\D]', r'[\D\d]', r'[\S\s]', r'[^\W]', r'[^\s]', r'[\w\s]',
      r'[^\d\s]', r'[\W\w]', '[[]', '[[a]', '[a&&b]', '[a&&[^b]]', '[a--b]', '[.]', '[*+?]', r'[$^]', '[^^]', '[(]', '[)]', '[|]', '[{}]',
      r'[\x41-\x43]', r'[\101-\103]', r'[\0-\7]', r'[\60-9]', r'[\u0041-C]', r'[\cA-\cC]', r'[\c0-\c9]', r'[\x00-\xff]', r'[\x00-\xff\s]',
      r'[\x00-\uffff]', r'[\x80-\uffff]', r'[\u0100-\uffff]', r'[^\u0100-\uffff]', r'[^\x00-\x7f]', r'[\s\x00-\x7f]', r'[k-s]', r'[K-S]',
      r'[^k-s]', r'[^K-S]', r'[\x00-k]', r'[\x00-\u017f]', r'[\u017f-\u212a]', r'[^\u017f-\u212a]',
      // A digit after a backslash is a back-reference only where the pattern has
      // that many groups, and `\k` only where one has a name.
      r'()\1', r'()\2', r'()\8', r'()\12', r'()\19', r'()()\2', r'()()\3', r'()()\12', r'(?:)\1', r'(?<n>)\1', r'(?<n>)\2',
      r'(?=)\1', r'(?!b)\1', r'(?<=)\1', r'(?<!b)\1', r'\(\1', r'[(]\1', r'[\](]\1', r'\1()', r'\2()', r'()\k<n>', r'(?:)\k<n>',
      r'\k<n>', r'\k<n>(?=)', r'a\101\60\8', r'\1\2\3',
      // Single characters, and what is one outside a class only by the old rules.
      'a', 'A', 'k', 'K', 's', 'S', 'i', 'I', '.', ']', '}', '{', 'a{', '{a}', '{1', '{,2}', 'a{,2}', '-', '/', '"', "'", ' ', '\t', '#',
      r'\d', r'\D', r'\w', r'\W', r'\s', r'\S', 'ab', r'a\.b', r'\x41\102c',
    };
    var compared = 0;
    for (final pattern in patterns) {
      for (final ignoreCase in const [false, true]) {
        if (compare(pattern, ignoreCase: ignoreCase)) compared++;
      }
    }
    expect(compared, greaterThan(4000), reason: 'most of them are patterns, read as characters in a row');
  });

  test('ignoring case, a letter past ASCII is read with every letter the engine takes it for', () {
    var pairs = 0;
    for (var code = 128; code <= 0xffff; code++) {
      if (code >= 0xd800 && code <= 0xdfff) continue;
      final letter = String.fromCharCode(code);
      final others = {letter.toUpperCase(), letter.toLowerCase(), letter.toUpperCase().toLowerCase()}
        ..removeWhere((o) => o.length != 1 || o == letter);
      if (others.isEmpty) continue;
      final RegExp engine;
      try {
        engine = RegExp('^(?:$letter)\$', caseSensitive: false);
      } on FormatException {
        continue;
      }
      final reading = debugTriggerPatternCharacters(letter, ignoreCase: true)!.single;
      for (final other in others) {
        final same = engine.hasMatch(other);
        if (other.codeUnitAt(0) < 128) {
          expect(reading(other.codeUnitAt(0)), same, reason: 'U+${code.toRadixString(16)} and $other');
        } else if (same) {
          pairs++;
          expect(reading(other.codeUnitAt(0)), isTrue, reason: 'U+${code.toRadixString(16)} and U+${other.codeUnitAt(0).toRadixString(16)}');
        }
      }
    }
    expect(pairs, greaterThan(1000));
    // Three letters one capital stands for, each read with both others.
    for (final (a, b) in const [('\u03c3', '\u03c2'), ('\u03c2', '\u03c3'), ('\u00b5', '\u03bc'), ('\u03bc', '\u00b5')]) {
      expect(RegExp('^$a\$', caseSensitive: false).hasMatch(b), isTrue);
      expect(debugTriggerPatternCharacters(a, ignoreCase: true)!.single(b.codeUnitAt(0)), isTrue);
      expect(checkTriggerPattern('(?:$a|$b)+\$', ignoreCase: true).refused, isTrue);
    }
  });

  test('the octal escapes are read as the characters they are', () {
    List<int>? asciiOf(String pattern) {
      final reading = debugTriggerPatternCharacters(pattern, ignoreCase: false);
      if (reading == null || reading.length != 1) return null;
      return [for (var c = 0; c < 128; c++) if (reading.single(c)) c];
    }

    expect(asciiOf(r'\040'), [0x20]);
    expect(asciiOf(r'[\040]'), [0x20]);
    expect(asciiOf(r'[\40]'), [0x20]);
    expect(asciiOf(r'\060'), [0x30]);
    expect(asciiOf(r'[\055]'), [0x2d]);
    expect(asciiOf(r'[\75]'), [0x3d]);
    expect(asciiOf(r'[\141]'), [0x61]);
    expect(asciiOf(r'[\43]'), [0x23]);
    expect(asciiOf(r'\07'), [0x07]);
    expect(asciiOf(r'\0'), [0x00]);
    expect(asciiOf(r'[\8]'), [0x38], reason: 'no octal digit: itself');
    expect(asciiOf(r'[\c_]'), [0x1f]);
    expect(asciiOf(r'[\c1]'), [0x11]);
    expect(asciiOf(r'[\cJ]'), [0x0a]);
    expect(asciiOf(r'\cj'), [0x0a]);
  });

  test('what the reader has no reading for is refused, never guessed at', () {
    bool refused(String pattern) => checkTriggerPattern(pattern, ignoreCase: false).refused;
    // The engine reads the backslash as itself and goes on from the c.
    expect(RegExp(r'^\c1$').hasMatch(r'\c1'), isTrue);
    expect(refused(r'\c1'), isTrue);
    expect(refused(r'\c'), isTrue);
    expect(refused(r'\c_'), isTrue);
    expect(refused(r'[\c-]'), isTrue);
    expect(refused(r'(\c1|\\c1)+$'), isTrue);
    // A group that starts with a ? this reader does not know. (The engine knows no
    // other today, so there is no such pattern to run.)
    expect(refused(r'(?i:a)'), isTrue);
    expect(refused(r'(?>a+)b'), isTrue);
    expect(refused(r'(?#note)a'), isTrue);
    expect(refused(r'(?:a)(?=b)(?!c)(?<=d)(?<!e)(?<n>f)'), isFalse);
    // And what is read goes on working.
    expect(refused(r'\cJ'), isFalse);
    expect(refused(r'[\x00-\x1f]'), isFalse);
    expect(refused(r'\0'), isFalse);
    expect(refused(r'a\040b'), isFalse);
    expect(refused(r'\e\[\d+m'), isFalse, reason: 'a letter as itself, as the engine has it');
  });

  group('one character written two ways, under a repeat, is the same character twice', () {
    // (character, each way to write it)
    final written = <(String, List<String>)>[
      (' ', [' ', r'\040', r'\x20', r'\u0020', '[ ]', r'[\40]', r'[\040]', r'[\x20]', r'\s', r'[\40-\50]']),
      ('0', ['0', r'\060', r'\x30', '[0]', r'[\60]', r'[\060]', r'\d', r'[\60-9]']),
      ('-', ['-', r'\055', r'\-', r'\x2d', '[-]', r'[\55]', r'[\055]', r'[\-]']),
      ('=', ['=', r'\075', r'\x3d', '[=]', r'[\75]', r'[\075]']),
      ('#', ['#', r'\043', r'\x23', '[#]', r'[\43]']),
      ('a', ['a', r'\x61', r'\u0061', '[a]', r'[\141]', r'\w', r'[\141-\172]']),
      ('A', ['A', r'\x41', '[A]', r'[\101]', r'[\101-\132]']),
      ('\t', [r'\t', r'\011', r'\x09', r'\cI', r'\ci', r'[\11]', r'[\cI]', r'[\t]', r'\s']),
    ];
    for (final (character, ways) in written) {
      test('"${character == '\t' ? r'\t' : character}"', () {
        for (final a in ways) {
          // Each way is that character to the engine.
          expect(RegExp('^(?:$a)\$').hasMatch(character), isTrue, reason: a);
          for (final b in ways) {
            if (identical(a, b)) continue;
            for (final pattern in ['($a|$b)+\$', '(?:$a|$b)*x', '^(?:$a|$b)+!']) {
              expect(checkTriggerPattern(pattern, ignoreCase: false).refused, isTrue, reason: pattern);
              expect(triggerRegExp(pattern, caseSensitive: true), isNull, reason: pattern);
            }
          }
        }
      });
    }
  });

  group('a class that is not all a line can hold is no . before a final \$', () {
    test('the reader says a set holds whatever a line holds only where the engine reads every character with it', () {
      final all = [
        for (var c = 0; c <= 0xffff; c++)
          if (c != 0x0a && c != 0x0d && c != 0x2028 && c != 0x2029) String.fromCharCode(c),
      ];
      var whole = 0;
      for (final pattern in const [
        '.', '[^]', r'[\s\S]', r'[\d\D]', r'[\w\W]', r'[^\n]', r'[^\r\n]', r'[\x00-\uffff]', '[^\u00e9]', r'[\x00-\xff\s]', r'[^\u0100-\uffff]',
        r'[\s\x00-\xff\u0100-\uffff]', '[^a]', r'[\S ]', r'[\S\t ]', r'\D', r'\W', r'\S', r'[^\x00]', r'[\D0-9]', r'[\W\w]', r'[^\u017f]',
        r'[\x00-\x7f\S]', r'[^\s]', r'[\s\x21-\uffff]', r'[\x00-\u2027\u202a-\uffff]', r'[^\u2028]',
      ]) {
        for (final ignoreCase in const [false, true]) {
          final holdsAll = debugTriggerPatternHoldsAnyLine(pattern, ignoreCase: ignoreCase);
          expect(holdsAll, isNotNull, reason: pattern);
          if (!holdsAll!) continue;
          whole++;
          final engine = RegExp('^(?:$pattern)\$', caseSensitive: !ignoreCase);
          expect(all.where((c) => !engine.hasMatch(c)).map((c) => c.codeUnitAt(0)), isEmpty, reason: pattern);
        }
      }
      expect(whole, greaterThanOrEqualTo(12), reason: 'what people write for any character is still known as such');
      for (final pattern in const ['.', '[^]', r'[\s\S]', r'[\d\D]', r'[\w\W]', r'[^\n]', r'[^\r\n]', r'[\x00-\uffff]']) {
        expect(debugTriggerPatternHoldsAnyLine(pattern, ignoreCase: false), isTrue, reason: pattern);
      }
      expect(debugTriggerPatternHoldsAnyLine('[^\u00e9]', ignoreCase: false), isFalse);
      expect(debugTriggerPatternHoldsAnyLine(r'[\x00-\xff\s]', ignoreCase: false), isFalse);
    });

    // Each of these doubled its time with a character or two more of the line: the
    // set was taken to read on to the end of any line, where the `$` holds, and a
    // line with one character it does not read made every way through it fail.
    for (final (pattern, line) in [
      ('([^\u00e9]*)*\$', '${'a' * 26}\u00e9'),
      (r'([\x00-\xff\s]*)*$', '${'a' * 26}\u0100'),
      ('(?:[^\u00e9]+)+\$', '${'a' * 26}\u00e9'),
      ('([^\u9519]*)*\$', '${'a' * 26}\u9519'),
    ]) {
      test('refused: $pattern', () {
        expect(checkTriggerPattern(pattern, ignoreCase: false).refused, isTrue);
        expect(triggerRegExp(pattern, caseSensitive: true), isNull);
        expect(line, hasLength(27));
      });
    }

    test('and a real . before a final \$ still costs nothing', () {
      for (final pattern in const [r'(.*)*$', r'([\s\S]*)*$', r'([^\n]*)*$', r'^(.*?),(.*?),(.*?),(.*?)$']) {
        expect(checkTriggerPattern(pattern, ignoreCase: false).refused, isFalse, reason: pattern);
      }
    });
  });

  test('whatever of these the check lets through comes back in good time on the line that would hold it', () {
    // (pattern, the line it went through every way on)
    final risky = <(String, String)>[
      for (final (pattern, character) in const [
        (r'(\040| )+$', ' '),
        (r'([\040]| )+$', ' '),
        (r'(\060|0)+$', '0'),
        (r'([\055]|-)+$', '-'),
        (r'(\075|=)+$', '='),
        (r'([\75]|=)+$', '='),
        (r'([\43]|#)+$', '#'),
        (r'(?:[\40]|\s)+$', ' '),
        (r'([\40-\50]| )+$', ' '),
        (r'([\141]|a)+$', 'a'),
        (r'(\101|A)+$', 'A'),
        (r'(\c1|\\c1)+$', r'\c1'),
      ])
        (pattern, '${character * 26}!'),
      // An octal escape taken for a back-reference to no group read as nothing,
      // and thirty of them in a row as one way through.
      ('${r'\101?' * 30}B', '${'A' * 30}!'),
      ('${r'k<a>?\k<a>?' * 12}!', '${'k<a>' * 24}?'),
      ('([^\u00e9]*)*\$', '${'a' * 26}\u00e9'),
      (r'([\x00-\xff\s]*)*$', '${'a' * 26}\u0100'),
    ];
    for (final (pattern, line) in risky) {
      final check = triggerPatternCheck(pattern, caseSensitive: true);
      final regex = triggerRegExp(pattern, caseSensitive: true);
      expect(regex == null, check.refused, reason: pattern);
      if (regex == null) continue;
      final took = Stopwatch()..start();
      regex.firstMatch(check.bound(line));
      // (Generous for a busy machine: one that goes through every way takes ten
      // seconds and more on these lines, and twice that with each character more.)
      expect(took.elapsed, lessThan(const Duration(seconds: 3)), reason: pattern);
    }
  });
}
