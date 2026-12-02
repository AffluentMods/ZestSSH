import 'package:xterm/src/core/cell.dart';

/// The addresses of a terminal's links (OSC 8): a program in the terminal
/// names an address for the text it writes next, and that text is a link to
/// it, whatever the text says. Each address is kept under a number of the
/// terminal's own, which the link's cells keep with them ([CellLink]).
///
/// What a host sends is bounded here: an address too long, or with a space
/// or a control character in it, is no link; a terminal keeps at most
/// [maxLinks] addresses and [maxCharacters] characters of them, the oldest
/// going first (their text stays, as plain text: a cell whose address has
/// gone is no link, never a link to another address); and a number is given
/// once and never again to another address.
class TerminalLinks {
  /// The longest address kept, as the longest a browser's address bar takes.
  static const maxAddressLength = 2083;

  /// The most addresses kept at once.
  static const maxLinks = 16384;

  /// The most characters all kept addresses hold together.
  static const maxCharacters = 2 * 1024 * 1024;

  final _byId = <int, String>{};
  final _byAddress = <String, int>{};
  int _next = 1;
  int _characters = 0;

  /// How many addresses are kept now.
  int get length => _byId.length;

  /// Whether [address] can be a link's: not empty, not too long, and with no
  /// space, control character or line end in it (an address is written
  /// without them; one that has any is not what it looks like).
  static bool acceptable(String address) {
    if (address.isEmpty || address.length > maxAddressLength) return false;
    for (final unit in address.codeUnits) {
      if (unit <= 0x20 || (unit >= 0x7f && unit <= 0x9f)) return false;
    }
    return true;
  }

  /// The number [address] is kept under, given now where it has none yet; 0
  /// where it is no link ([acceptable]) or every number is used up.
  int idOf(String address) {
    if (!acceptable(address)) return 0;
    final known = _byAddress[address];
    if (known != null) return known;
    if (_next > CellLink.maxId) return 0;
    final id = _next++;
    _byId[id] = address;
    _byAddress[address] = id;
    _characters += address.length;
    while (_byId.length > maxLinks || _characters > maxCharacters) {
      final oldest = _byId.keys.first;
      if (oldest == id) break;
      final gone = _byId.remove(oldest)!;
      _byAddress.remove(gone);
      _characters -= gone.length;
    }
    return id;
  }

  /// The address kept under [id]; null for 0 and for one no longer kept.
  String? addressOf(int id) => id == 0 ? null : _byId[id];
}
