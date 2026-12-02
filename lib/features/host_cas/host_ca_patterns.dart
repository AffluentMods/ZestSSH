/// Host patterns of a trusted host certificate authority, as OpenSSH reads
/// those of an `@cert-authority` line in a known_hosts file (match.c):
/// patterns separated by commas, `*` for any run of characters and `?` for
/// any one, `!` before a pattern that must not match. A host is covered
/// where a pattern matches it and no negated one does. Letters match either
/// case. A host on another port than 22 is matched as `[name]:port`, as
/// OpenSSH looks it up, so `*.corp.example` covers port 22 alone and
/// `[*.corp.example]:2222` port 2222.
library;

/// The name a host is matched by: [host] (lower case, no trailing dot, no
/// brackets around an IPv6 address), and `[host]:port` on another port than
/// 22.
String hostCaLookupName(String host, int port) {
  final name = normalizeHostCaName(host);
  return port == 22 ? name : '[$name]:$port';
}

/// [host] as a host certificate's principals and the patterns are matched
/// against: trimmed, lower case, with no trailing dot and no brackets
/// around an IPv6 address.
String normalizeHostCaName(String host) {
  var h = host.trim().toLowerCase();
  if (h.endsWith('.') && h.length > 1) h = h.substring(0, h.length - 1);
  if (h.startsWith('[') && h.endsWith(']') && h.length > 2) h = h.substring(1, h.length - 1);
  return h;
}

/// Whether [patterns] cover [host] reached at [port].
bool hostCaPatternsCover(String patterns, String host, int port) {
  final name = hostCaLookupName(host, port);
  var covered = false;
  for (final raw in splitHostCaPatterns(patterns)) {
    final negated = raw.startsWith('!');
    final pattern = (negated ? raw.substring(1) : raw).toLowerCase();
    if (pattern.isEmpty) continue;
    if (globMatches(name, pattern)) {
      if (negated) return false;
      covered = true;
    }
  }
  return covered;
}

/// The patterns of [patterns], each trimmed, empty ones left out.
List<String> splitHostCaPatterns(String patterns) => [
      for (final p in patterns.split(','))
        if (p.trim().isNotEmpty) p.trim(),
    ];

/// Why [patterns] cannot be saved, or null where they can.
enum HostCaPatternsProblem {
  /// There is no pattern.
  empty,

  /// A pattern has a space or another blank in it, which no host name has.
  blank,

  /// Every pattern is negated: they would cover no host.
  onlyNegated,
}

HostCaPatternsProblem? hostCaPatternsProblem(String patterns) {
  final list = splitHostCaPatterns(patterns);
  if (list.isEmpty) return HostCaPatternsProblem.empty;
  if (list.any((p) => RegExp(r'\s').hasMatch(p))) return HostCaPatternsProblem.blank;
  if (list.every((p) => p.startsWith('!') || p == '!')) return HostCaPatternsProblem.onlyNegated;
  return null;
}

/// [patterns] as they are kept: trimmed, empty ones left out, joined with
/// commas.
String tidyHostCaPatterns(String patterns) => splitHostCaPatterns(patterns).join(',');

/// Whether [text] matches [pattern] whole, `*` matching any run of
/// characters (none too) and `?` any one character, as OpenSSH's
/// match_pattern does.
bool globMatches(String text, String pattern) {
  var t = 0;
  var p = 0;
  var starP = -1;
  var starT = 0;
  while (t < text.length) {
    if (p < pattern.length && (pattern[p] == '?' || pattern[p] == text[t])) {
      t++;
      p++;
    } else if (p < pattern.length && pattern[p] == '*') {
      starP = p++;
      starT = t;
    } else if (starP >= 0) {
      p = starP + 1;
      t = ++starT;
    } else {
      return false;
    }
  }
  while (p < pattern.length && pattern[p] == '*') {
    p++;
  }
  return p == pattern.length;
}
