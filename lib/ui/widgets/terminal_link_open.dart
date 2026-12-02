import 'package:flutter/widgets.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/ui/widgets/top_snackbar.dart';
import 'package:zestssh/ui/widgets/zest_dialog.dart';
import 'package:zestssh/utils/hidden_characters.dart';
import 'package:zestssh/utils/host_address.dart';

/// The schemes a link in a terminal may open with: what a program printed is
/// the host's text, and `javascript:`, `data:`, `file:`, `blob:`,
/// `vbscript:` and the rest could run code or reach this device's files.
const terminalLinkSchemes = {'http', 'https', 'ssh', 'sftp', 'ftp'};

/// Whether [url] is one a terminal's link may open ([terminalLinkSchemes]).
/// A link a program named for its text (OSC 8) with any other address is no
/// link in a terminal: not underlined, nothing to open. Nor is an address
/// that names no host (`https:x`, `https:///x`): where it goes is whatever
/// the program that opens it makes of it, which the question could not say.
bool terminalLinkOpens(String url) {
  final uri = Uri.tryParse(url);
  return uri != null && terminalLinkSchemes.contains(uri.scheme.toLowerCase()) && uri.host.isNotEmpty;
}

/// Where a link really goes, for the question before it opens: an address is
/// read from its start, and what it starts with need not be where it goes.
class TerminalLinkTarget {
  const TerminalLinkTarget({required this.host, this.userPart, this.writtenName});

  /// The host that is opened, in plain letters: a name with letters outside
  /// ASCII in the form the network uses for it (`xn--`), an IPv6 address in
  /// its brackets, the port after it where the address names one.
  final String host;

  /// The sign-in name before the `@` of a web address, where there is one:
  /// `https://accounts.example.com@203.0.113.7/` reads as the first name and
  /// opens the second. Null for the other schemes, where a user before the
  /// host is the usual way to write an address (`ssh://alex@host`).
  final String? userPart;

  /// The host's name as it was written, where it has letters outside ASCII
  /// (which can look like other letters: a Cyrillic letter for a Latin one).
  /// Null for a name in plain letters.
  final String? writtenName;

  /// Whether the address reads as going somewhere other than [host].
  bool get misleading => userPart != null || writtenName != null;

  /// [url]'s target, or null where it is not an address a terminal opens
  /// ([terminalLinkOpens]).
  static TerminalLinkTarget? of(String url) {
    if (!terminalLinkOpens(url)) return null;
    final uri = Uri.parse(url);
    // (The host as the address has it: letters outside ASCII are written
    // as their bytes there.)
    String written;
    try {
      written = Uri.decodeComponent(uri.host);
    } on ArgumentError {
      written = uri.host;
    }
    written = written.toLowerCase();
    final plain = written.runes.every((r) => r < 0x80);
    var host = plain ? written : written.split('.').map(_asciiLabel).join('.');
    // An IPv6 address between brackets, before its port too.
    host = uri.hasPort ? hostWithPort(host, uri.port) : bracketIpv6(host);
    final scheme = uri.scheme.toLowerCase();
    String? userPart;
    if ((scheme == 'http' || scheme == 'https') && uri.userInfo.isNotEmpty) {
      var user = uri.userInfo;
      // The name only: what follows a colon would be a password.
      final colon = user.indexOf(':');
      if (colon >= 0) user = user.substring(0, colon);
      try {
        user = Uri.decodeComponent(user);
      } on ArgumentError {
        // As it is written.
      }
      userPart = _shortened(withHiddenCharactersShown(user));
    }
    return TerminalLinkTarget(
      host: withHiddenCharactersShown(host),
      userPart: userPart,
      writtenName: plain ? null : _shortened(withHiddenCharactersShown(written)),
    );
  }

  static String _shortened(String text) {
    final letters = text.characters;
    return letters.length <= 80 ? text : '${letters.take(80)}…';
  }

  /// A label of a host name in the form the network uses: as it is in plain
  /// letters, `xn--` and its Punycode otherwise.
  static String _asciiLabel(String label) =>
      label.runes.every((r) => r < 0x80) ? label : 'xn--${punycode(label)}';

  /// [label] in Punycode (RFC 3492), without the `xn--` before it.
  @visibleForTesting
  static String punycode(String label) {
    const base = 36, tMin = 1, tMax = 26, skew = 38, damp = 700;
    int digit(int d) => d < 26 ? 0x61 + d : 0x30 + d - 26;
    int adapt(int delta, int points, bool first) {
      delta = first ? delta ~/ damp : delta ~/ 2;
      delta += delta ~/ points;
      var k = 0;
      while (delta > ((base - tMin) * tMax) ~/ 2) {
        delta ~/= base - tMin;
        k += base;
      }
      return k + (base - tMin + 1) * delta ~/ (delta + skew);
    }

    final input = label.runes.toList();
    final out = StringBuffer();
    for (final c in input) {
      if (c < 0x80) out.writeCharCode(c);
    }
    final basic = out.length;
    if (basic > 0) out.write('-');
    var handled = basic;
    var n = 0x80;
    var delta = 0;
    var bias = 72;
    while (handled < input.length) {
      var next = 0x110000;
      for (final c in input) {
        if (c >= n && c < next) next = c;
      }
      delta += (next - n) * (handled + 1);
      n = next;
      for (final c in input) {
        if (c < n) delta++;
        if (c != n) continue;
        var q = delta;
        for (var k = base;; k += base) {
          final t = k <= bias ? tMin : (k >= bias + tMax ? tMax : k - bias);
          if (q < t) break;
          out.writeCharCode(digit(t + (q - t) % (base - t)));
          q = (q - t) ~/ (base - t);
        }
        out.writeCharCode(digit(q));
        bias = adapt(delta, handled + 1, handled == basic);
        delta = 0;
        handled++;
      }
      delta++;
      n++;
    }
    return out.toString();
  }
}

/// The address of a link as it is shown beside the pointer that rests on
/// it: as it is, hidden characters shown. Where it reads as going somewhere
/// other than it does ([TerminalLinkTarget.misleading]), the host that is
/// opened comes first, on a line of its own: the tip shows three lines, and
/// a long sign-in name would push the real host past them.
String terminalLinkShown(String url) {
  final shown = withHiddenCharactersShown(url);
  final target = TerminalLinkTarget.of(url);
  return target == null || !target.misleading ? shown : '${target.host}\n$shown';
}

/// What the question before a link opens says under its first sentence:
/// where the link goes ([TerminalLinkTarget]), what to check where the
/// address reads as going elsewhere, and then the address as it is, hidden
/// characters shown.
String terminalLinkQuestion(AppLocalizations l10n, String url) {
  final shown = withHiddenCharactersShown(url);
  final target = TerminalLinkTarget.of(url);
  if (target == null) return shown;
  final lines = [
    l10n.terminalLinkGoesTo(target.host),
    if (target.userPart != null) l10n.terminalLinkUserPartWarning(target.userPart!, target.host),
    if (target.writtenName != null) l10n.terminalLinkOtherLettersWarning(target.writtenName!, target.host),
  ];
  return '${lines.join('\n')}\n\n$shown';
}

/// Opens [url], a link a terminal showed (Ctrl+click, Command+click on a
/// Mac, or a long press or tap on a touch screen), after its person says yes
/// to a question that names the host it goes to and shows the address as it
/// is, hidden characters shown: a direction override in it drew it as
/// another address, and a sign-in name before an `@`, or a letter that looks
/// like another, made it read as another site. A scheme not in
/// [terminalLinkSchemes] opens nothing and asks nothing. The address is the
/// one the link goes to: for a link a program named for its text (OSC 8)
/// that is the address it named, never the text, which can say anything
/// (another address, too).
///
/// One for every terminal that shows links (a session's on a computer and
/// on a phone, a tmux pane's, a window of its own), so each opens them under
/// the same rules. A link that could not be opened is said, with the reason
/// behind Copy details where there is one.
Future<void> openTerminalLink(
  BuildContext context,
  String url, {
  @visibleForTesting Future<bool> Function(Uri uri)? launch,
}) async {
  if (!terminalLinkOpens(url)) return;
  final uri = Uri.parse(url);
  final l10n = AppLocalizations.of(context)!;
  final confirmed = await ZestConfirmDialog.show(
    context,
    tone: ZestDialogTone.neutral,
    title: l10n.desktopTerminalAreaOpenUrlTitle,
    body: l10n.desktopTerminalAreaUrlDetectedBody(terminalLinkQuestion(l10n, url)),
    confirmLabel: l10n.desktopTerminalAreaOpen,
  );
  if (confirmed != true) return;
  try {
    final launched = await (launch ?? (u) => launchUrl(u, mode: LaunchMode.externalApplication))(uri);
    if (!launched && context.mounted) {
      showTopSnackBar(context, l10n.terminalCouldNotOpenUrl(withHiddenCharactersShown(url)));
    }
  } catch (e) {
    if (context.mounted) {
      showTopSnackBar(context, l10n.terminalOpenUrlFailed, isError: true, details: '$e');
    }
  }
}
