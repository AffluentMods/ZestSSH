/// `ssh://` links (5.0): a host named on a wiki, in a ticket or on a web
/// page, `ssh://[user@]host[:port]`, opens Quick connect with it typed in,
/// exactly as `zestssh://connect?host=&user=&port=` does
/// ([quickConnectLinkOf], lib/features/hosts/connect_link.dart). Nothing
/// connects by itself: any web page can open such a link.
///
/// An ssh:// link is read into that form here, and only here (every link
/// the app is handed goes through DeepLinkService's one reader, which calls
/// [connectLinkOfSshLink]), so the checks a quick connect link gets hold for
/// both: the user (no @, no control or spoofing character, 64 characters at
/// most), the host (a name or an address Quick connect reads, an IPv6 one in
/// brackets), the port (1 to 65535), and the link's length.
///
/// Only the host, the user and the port are read. A password
/// (`ssh://user:secret@host`) is never taken: it is dropped here, and the
/// link is never logged. Anything else a link carries (a path, a query, a
/// fragment, the ssh URI draft's `;fingerprint=...` parameters) is not used,
/// and the person is told so ([sshLinkIgnoredKey]).
library;

/// Whether [raw] is an ssh:// link: the scheme only, in any case.
bool isSshLink(String raw) => raw.length >= 6 && raw.substring(0, 6).toLowerCase() == 'ssh://';

/// The longest ssh:// link read, as for any link but a host's share link
/// (DeepLinkService holds every other link to 2048 characters).
const sshLinkMaxChars = 2048;

/// The query key that marks a quick connect link read from an ssh:// one
/// (its value is [sshLinkFromValue]): one that names no host is then said
/// to, as it was opened from outside.
const sshLinkFromKey = 'from';
const sshLinkFromValue = 'ssh';

/// The query key that marks an ssh:// link that carried more than its host,
/// user and port (a password, a path, a query, a fragment): only those three
/// are used, and the person is told so. Its value is `1`.
const sshLinkIgnoredKey = 'ignored';

/// [raw] as the app's own quick connect link,
/// `zestssh://connect?host=&user=&port=`, where it is an ssh:// link; null
/// where it is none. An ssh:// link that cannot be read (longer than
/// [sshLinkMaxChars], brackets that do not close, a part that cannot be
/// decoded) comes back as one that names no host, which the app says.
Uri? connectLinkOfSshLink(String raw) {
  if (!isSshLink(raw)) return null;
  final none = Uri(scheme: 'zestssh', host: 'connect', queryParameters: {sshLinkFromKey: sshLinkFromValue});
  if (raw.length > sshLinkMaxChars) return none;
  var rest = raw.substring(6);
  var ignored = false;
  // The host, user and port end where a path, a query or a fragment
  // starts; none of those is used (a lone `/` is nothing).
  final end = rest.indexOf(RegExp('[/?#]'));
  if (end >= 0) {
    if (rest.substring(end) != '/') ignored = true;
    rest = rest.substring(0, end);
  }
  String? user;
  final at = rest.lastIndexOf('@');
  if (at >= 0) {
    var info = rest.substring(0, at);
    rest = rest.substring(at + 1);
    // The ssh URI draft's connection parameters (`;fingerprint=...`).
    final semi = info.indexOf(';');
    if (semi >= 0) {
      info = info.substring(0, semi);
      ignored = true;
    }
    // A password is never taken.
    final colon = info.indexOf(':');
    if (colon >= 0) {
      info = info.substring(0, colon);
      ignored = true;
    }
    user = info;
  }
  String host;
  String? port;
  if (rest.startsWith('[')) {
    // An IPv6 address, in brackets as a URL writes it.
    final close = rest.indexOf(']');
    if (close < 0) return none;
    host = rest.substring(1, close);
    if (!host.contains(':')) return none;
    final after = rest.substring(close + 1);
    if (after.isNotEmpty) {
      if (!after.startsWith(':')) return none;
      port = after.substring(1);
    }
  } else if (':'.allMatches(rest).length > 1) {
    // An IPv6 address written bare, as Quick connect reads one: port 22.
    host = rest;
  } else {
    final colon = rest.indexOf(':');
    host = colon < 0 ? rest : rest.substring(0, colon);
    if (colon >= 0) port = rest.substring(colon + 1);
  }
  try {
    host = Uri.decodeComponent(host);
    if (user != null) user = Uri.decodeComponent(user);
  } on ArgumentError {
    return none;
  } on FormatException {
    return none;
  }
  // As the app's own link carries them; Quick connect's link reader checks
  // each as it checks that link's.
  return Uri(scheme: 'zestssh', host: 'connect', queryParameters: {
    'host': host,
    if (user != null && user.isNotEmpty) 'user': user,
    if (port != null && port.isNotEmpty) 'port': port,
    sshLinkFromKey: sshLinkFromValue,
    if (ignored) sshLinkIgnoredKey: '1',
  });
}
