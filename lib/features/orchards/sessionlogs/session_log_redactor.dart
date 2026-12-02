/// What a team session log leaves out (3.0), before it is sealed
/// and sent. Known credentials and sensitive fields are redacted; terminal
/// output may still contain sensitive information this does not recognize.
///
/// It recognizes:
///   * values this device knows are secret in the session, wherever they
///     appear (four characters or longer): the value of every masked snippet
///     variable (`${VAR:secret}`, `${VAR:password}`) typed into it, a saved
///     password the app typed for its person (Type a saved password, a
///     host's logon actions), the password and the key's passphrase the
///     session signed in with, and a sudo password typed for the files or
///     the editor. A host shows none of them at a prompt that hides what is
///     typed; at one that does not (a shell's own prompt, where sudo did not
///     ask this time) it prints them back, and that is output. They are kept
///     for this only while a log is open, and forgotten with the last;
///   * private key blocks (`-----BEGIN ... PRIVATE KEY-----` to the matching
///     END line), whole;
///   * passwords inside URLs (`scheme://user:password@host`);
///   * `Authorization: Bearer ...` and `Authorization: Basic ...` values;
///   * well-known token formats: GitHub (`ghp_`, `gho_`, `ghu_`, `ghs_`,
///     `ghr_`, `github_pat_`), GitLab (`glpat-`), AWS access key ids
///     (`AKIA`, `ASIA`), Slack (`xoxa-`, `xoxb-`, `xoxp-`, `xoxr-`,
///     `xoxs-`), Stripe secret and restricted keys (`sk_live_`, `sk_test_`,
///     `rk_live_`, `rk_test_`), Google API keys (`AIza`), OpenAI and
///     Anthropic keys (`sk-...`, `sk-ant-...`), npm tokens (`npm_`), and JSON
///     Web Tokens (`eyJ...` in three parts);
///   * values after a name ending in `password`, `passwd`, `pwd`, `secret`,
///     `token`, `api_key`, `apikey`, `access_key`, `secret_key` or
///     `private_key` (so `DB_PASSWORD` and `GITHUB_TOKEN` too) followed by
///     `=` or `:` on the same line.
///
/// Every pattern runs in time linear in the text: a pattern that could scan
/// ahead from every position of a long run (`a-a-a-...`) starts only where
/// such a run starts, and what it scans for is bounded, so output crafted to
/// make it slow cannot hold the app up.
///
/// Pure Dart, no Flutter or app imports, so it is testable on its own.
library;

/// What replaces what is left out.
const String kRedacted = '[redacted]';

/// What replaces a private key block.
const String kRedactedPrivateKey = '[redacted private key]';

/// Secrets shorter than this are not looked for: they would hide ordinary
/// text.
const int kMinSecretLength = 4;

// A private key block runs from a BEGIN line to the first END line after
// it; the two are found separately and paired in one pass (a single pattern
// across the block would scan to the end of the text from every BEGIN that
// has no END).
final RegExp _privateKeyBegin = RegExp(r'-----BEGIN (?:[A-Z0-9]+ )*PRIVATE KEY-----');
final RegExp _privateKeyEnd = RegExp(r'-----END (?:[A-Z0-9]+ )*PRIVATE KEY-----');

/// Each pattern keeps its group 1 (a label or prefix) and redacts the rest of
/// the match.
final List<RegExp> _labelled = [
  // scheme://user:password@host
  RegExp(r'(?<![A-Za-z0-9+.-])([A-Za-z][A-Za-z0-9+.-]{0,31}://[^\s/:@]{1,128}:)[^\s/@]{1,256}(?=@)'),
  // Authorization headers.
  RegExp(r'(\bAuthorization:\s*(?:Bearer|Basic|Token)\s+)[A-Za-z0-9._~+/=-]+', caseSensitive: false),
  // key = value / key: value for names that hold secrets.
  RegExp(
    r'''(?<![A-Za-z0-9_-])([A-Za-z0-9_-]{0,64}?(?:password|passwd|pwd|secret|token|api[_-]?key|access[_-]?key|secret[_-]?key|private[_-]?key)\b["']?\s*[:=]\s*["']?)[^\s"',;]{3,}''',
    caseSensitive: false,
  ),
];

/// Whole-match patterns: well-known token formats.
final List<RegExp> _tokens = [
  RegExp(r'\bgh[pousr]_[A-Za-z0-9]{30,}\b'),
  RegExp(r'\bgithub_pat_[A-Za-z0-9_]{40,}\b'),
  RegExp(r'\bglpat-[A-Za-z0-9_-]{20,}\b'),
  RegExp(r'\b(?:AKIA|ASIA)[0-9A-Z]{16}\b'),
  RegExp(r'\bxox[abprs]-[A-Za-z0-9-]{10,}\b'),
  RegExp(r'\b(?:sk|rk)_(?:live|test)_[A-Za-z0-9]{16,}\b'),
  RegExp(r'\bAIza[0-9A-Za-z_-]{35}\b'),
  RegExp(r'\bsk-(?:ant-|proj-)?[A-Za-z0-9_-]{20,}\b'),
  RegExp(r'\bnpm_[A-Za-z0-9]{30,}\b'),
  RegExp(r'(?<![A-Za-z0-9_-])eyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\b'),
];

class SessionLogRedactor {
  final _secrets = <String>{};

  /// The values this redactor looks for, longest first (so a secret that
  /// contains another is left out whole).
  List<String> get secrets => _secrets.toList()..sort((a, b) => b.length.compareTo(a.length));

  /// Leaves [value] out of the log wherever it appears: a password,
  /// passphrase or masked snippet value used in this session. Values shorter
  /// than [kMinSecretLength] are ignored.
  void addSecret(String value) {
    if (value.length >= kMinSecretLength) _secrets.add(value);
  }

  /// How much of the end of [text] may be the start of a value this
  /// redactor looks for, the rest of which has not come yet: text cut there
  /// keeps a value whole for the next look.
  int startedAtEnd(String text) => secretStartedAtEnd(text, _secrets);

  /// [text] with everything this redactor recognizes replaced.
  String redact(String text) {
    var out = _withoutPrivateKeys(text);
    for (final s in secrets) {
      out = out.replaceAll(s, kRedacted);
    }
    for (final re in _labelled) {
      out = out.replaceAllMapped(re, (m) => '${m.group(1)}$kRedacted');
    }
    for (final re in _tokens) {
      out = out.replaceAll(re, kRedacted);
    }
    return out;
  }

  /// Where a private key block starts in [text] without ending there: text
  /// from here on waits until its END line arrives. Null when none is open.
  static int? openPrivateKeyAt(String text) {
    final last = _privateKeyBegin.allMatches(text).lastOrNull;
    if (last == null) return null;
    final end = _privateKeyEnd.allMatches(text).lastOrNull;
    return end != null && end.start >= last.end ? null : last.start;
  }

  /// [text] with every whole private key block replaced by
  /// [kRedactedPrivateKey]: each BEGIN line with the first END line after
  /// it. A BEGIN with no END after it stays (the writer holds it back).
  static String _withoutPrivateKeys(String text) {
    final ends = _privateKeyEnd.allMatches(text).toList();
    if (ends.isEmpty) return text;
    final out = StringBuffer();
    var from = 0;
    var e = 0;
    for (final begin in _privateKeyBegin.allMatches(text)) {
      // Inside a block already left out.
      if (begin.start < from) continue;
      while (e < ends.length && ends[e].start < begin.end) {
        e++;
      }
      if (e == ends.length) break;
      out
        ..write(text.substring(from, begin.start))
        ..write(kRedactedPrivateKey);
      from = ends[e].end;
      e++;
    }
    out.write(text.substring(from));
    return out.toString();
  }
}

/// How many characters at the end of [text] are the start of one of
/// [secrets] and not all of it (the longest such start): what may become a
/// secret with what comes next.
int secretStartedAtEnd(String text, Iterable<String> secrets) {
  var most = 0;
  for (final s in secrets) {
    final longest = s.length - 1 < text.length ? s.length - 1 : text.length;
    for (var n = longest; n > most; n--) {
      if (text.startsWith(s.substring(0, n), text.length - n)) {
        most = n;
        break;
      }
    }
  }
  return most;
}

/// Leaves known values out of text that comes in pieces, as a session's
/// output does: a value cut in two by the pieces is still left out whole.
/// The end of a piece that may be the start of a value is held back until
/// what follows shows whether it is one ([finish] gives it up where nothing
/// follows).
class SecretStreamFilter {
  String _held = '';

  /// Whether the end of what came is held back.
  bool get holds => _held.isNotEmpty;

  /// [text], after what was held back, with every one of [secrets] in it
  /// replaced by [kRedacted] (the first to start; of two that start at one
  /// place, the first in [secrets], which lists the longest first). What may
  /// be the start of one is held back.
  String feed(String text, List<String> secrets) {
    final all = _held.isEmpty ? text : '$_held$text';
    _held = '';
    if (secrets.isEmpty || all.isEmpty) return all;
    final out = StringBuffer();
    var from = 0;
    while (true) {
      final (at, length) = _firstSecret(all, from, secrets);
      if (at < 0) break;
      // A longer value may have started here or before here, its rest not
      // come yet (a shorter one found here may be the start of it): what is
      // left waits for it.
      final started = secretStartedAtEnd(all.substring(from), secrets);
      final startedAt = all.length - started;
      if (started > 0 && startedAt <= at) {
        out.write(all.substring(from, startedAt));
        _held = all.substring(startedAt);
        return out.toString();
      }
      out
        ..write(all.substring(from, at))
        ..write(kRedacted);
      from = at + length;
    }
    final rest = all.substring(from);
    final keep = secretStartedAtEnd(rest, secrets);
    out.write(rest.substring(0, rest.length - keep));
    _held = rest.substring(rest.length - keep);
    return out.toString();
  }

  /// Where the first of [secrets] in [text] from [from] starts, and its
  /// length (of two that start at one place, the first in [secrets]); -1
  /// where none is there.
  static (int, int) _firstSecret(String text, int from, List<String> secrets) {
    var at = -1;
    var length = 0;
    for (final s in secrets) {
      final i = text.indexOf(s, from);
      if (i >= 0 && (at < 0 || i < at)) {
        at = i;
        length = s.length;
      }
    }
    return (at, length);
  }

  /// What was held back, with every one of [secrets] that is whole in it
  /// replaced: nothing follows it that could make it a longer one. (What was
  /// held as the start of a longer value can itself be a shorter value, or
  /// hold one: given up as it was, it wrote that value into the log.)
  String finish(List<String> secrets) {
    final held = _held;
    _held = '';
    if (held.isEmpty || secrets.isEmpty) return held;
    final out = StringBuffer();
    var from = 0;
    while (true) {
      final (at, length) = _firstSecret(held, from, secrets);
      if (at < 0) break;
      out
        ..write(held.substring(from, at))
        ..write(kRedacted);
      from = at + length;
    }
    out.write(held.substring(from));
    return out.toString();
  }
}
