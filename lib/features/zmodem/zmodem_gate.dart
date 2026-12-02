// Where a terminal's output meets ZMODEM (5.0): every byte from the host
// passes here before the terminal draws it. Outside a transfer that costs one
// look for a CAN byte (0x18) per piece of output, which ordinary output hardly
// ever has; a transfer starts only at a whole, checked header that asks for
// one (lrzsz's sz sends ZRQINIT, its rz ZRINIT), and from then on nothing
// reaches the terminal until it is over.
import 'dart:async';
import 'dart:typed_data';

import 'package:zestssh/features/zmodem/zmodem_protocol.dart';
import 'package:zestssh/features/zmodem/zmodem_session.dart';

/// A header that starts a transfer, found in output.
class ZmodemStart {
  const ZmodemStart(this.at, this.direction, {this.padsBefore = false});

  /// Where it begins: the first `*` (or the ZDLE, where the two `*` before it
  /// were in the piece before, already shown).
  final int at;
  final ZmodemDirection direction;

  /// Whether the two `*` were in the piece before.
  final bool padsBefore;
}

/// What [findZmodemStart] found.
sealed class ZmodemScan {
  const ZmodemScan();
}

/// No start, and nothing to keep back.
class ZmodemScanNone extends ZmodemScan {
  const ZmodemScanNone();
}

/// A start may begin at [from], and the piece ends before it can be told:
/// what is from there is kept back until more comes.
class ZmodemScanPartial extends ZmodemScan {
  const ZmodemScanPartial(this.from);
  final int from;
}

/// A start.
class ZmodemScanFound extends ZmodemScan {
  const ZmodemScanFound(this.start);
  final ZmodemStart start;
}

/// Looks in [data] for a hex ZRQINIT or ZRINIT header: `**`, ZDLE, `B`, the
/// kind (`00` or `01`), four bytes and a check that is right. [lastTwo] are
/// the last two bytes of the piece before (already shown), for a header cut
/// after its `**`.
ZmodemScan findZmodemStart(Uint8List data, {List<int> lastTwo = const []}) {
  var i = data.indexOf(Zm.zdle);
  while (i >= 0) {
    int at;
    var padsBefore = false;
    bool pads;
    if (i >= 2) {
      pads = data[i - 1] == Zm.zpad && data[i - 2] == Zm.zpad;
      at = i - 2;
    } else if (i == 1) {
      pads = data[0] == Zm.zpad && lastTwo.isNotEmpty && lastTwo.last == Zm.zpad;
      at = 0;
      padsBefore = true;
    } else {
      pads = lastTwo.length == 2 && lastTwo[0] == Zm.zpad && lastTwo[1] == Zm.zpad;
      at = 0;
      padsBefore = true;
    }
    if (pads) {
      // ZDLE, B, then 14 hex digits.
      final have = data.length - i;
      final need = 16;
      var ok = true;
      for (var k = 1; k < need && k < have; k++) {
        final b = data[i + k];
        if (k == 1) {
          ok = b == Zm.zhex;
        } else if (k == 2) {
          ok = b == 0x30;
        } else if (k == 3) {
          ok = b == 0x30 || b == 0x31;
        } else {
          ok = _isHex(b);
        }
        if (!ok) break;
      }
      if (ok) {
        if (have < need) {
          // (Where the `*` were shown already, only what is from the ZDLE is kept.)
          return ZmodemScanPartial(padsBefore ? i : at);
        }
        final bytes = [for (var k = 0; k < 14; k += 2) (_hex(data[i + 2 + k]) << 4) | _hex(data[i + 3 + k])];
        if (zmCrc16(bytes.sublist(0, 5)) == ((bytes[5] << 8) | bytes[6])) {
          final direction = bytes[0] == Zm.zrqinit ? ZmodemDirection.download : ZmodemDirection.upload;
          return ZmodemScanFound(ZmodemStart(padsBefore ? i : at, direction, padsBefore: padsBefore));
        }
      }
    }
    i = data.indexOf(Zm.zdle, i + 1);
  }
  return const ZmodemScanNone();
}

bool _isHex(int b) => (b >= 0x30 && b <= 0x39) || (b >= 0x61 && b <= 0x66) || (b >= 0x41 && b <= 0x46);

int _hex(int b) => b <= 0x39 ? b - 0x30 : (b | 0x20) - 0x61 + 10;

/// The output path of one terminal: [addBytes] gets what the host sends,
/// gives the terminal ([passthrough]) all of it but a transfer, and hands a
/// transfer's start to [onStart], which makes its session (or null, to let
/// it pass to the terminal as it is).
class ZmodemGate {
  ZmodemGate({
    required this.passthrough,
    required this.enabled,
    required this.onStart,
    this.holdFor = const Duration(milliseconds: 250),
  });

  final void Function(Uint8List data) passthrough;

  /// Whether a start is looked for now (the setting, and what the session
  /// is: tmux's control mode reads the same line).
  final bool Function() enabled;

  /// Makes the session for a start; null to show it as output.
  final ZmodemSession? Function(ZmodemDirection direction) onStart;

  /// How long the beginning of a possible header is kept back while the rest
  /// of it has not come.
  final Duration holdFor;

  ZmodemSession? _session;
  Uint8List? _held;
  Timer? _holdTimer;
  final _lastTwo = <int>[];

  /// The transfer under way (its question, its files, or the end of it).
  ZmodemSession? get session => _session;

  /// Whether a transfer has the line: what is typed is not the host's now.
  bool get active => _session != null;

  /// What the host sent.
  void addBytes(Uint8List data) {
    final session = _session;
    if (session != null) {
      final taken = session.receive(data);
      if (taken < data.length && _session == null) {
        addBytes(Uint8List.sublistView(data, taken));
      }
      return;
    }
    var bytes = data;
    final held = _held;
    if (held != null) {
      _held = null;
      _holdTimer?.cancel();
      bytes = Uint8List(held.length + data.length)
        ..setRange(0, held.length, held)
        ..setRange(held.length, held.length + data.length, data);
    }
    if (bytes.isEmpty) return;
    if (!enabled()) {
      _pass(bytes);
      return;
    }
    switch (findZmodemStart(bytes, lastTwo: _lastTwo)) {
      case ZmodemScanNone():
        _pass(bytes);
      case ZmodemScanPartial(:final from):
        if (from > 0) _pass(Uint8List.sublistView(bytes, 0, from));
        _held = Uint8List.fromList(Uint8List.sublistView(bytes, from));
        _holdTimer = Timer(holdFor, _flushHeld);
      case ZmodemScanFound(:final start):
        if (start.at > 0) _pass(Uint8List.sublistView(bytes, 0, start.at));
        _lastTwo.clear();
        final made = onStart(start.direction);
        final rest = Uint8List.sublistView(bytes, start.at);
        if (made == null) {
          _pass(rest);
          return;
        }
        _session = made;
        made.start();
        // (The reader needs the header whole: where its `*` were shown in
        // the piece before, they are given again.)
        final fed = start.padsBefore
            ? (Uint8List(rest.length + 2)
              ..[0] = Zm.zpad
              ..[1] = Zm.zpad
              ..setRange(2, rest.length + 2, rest))
            : rest;
        if (identical(_session, made)) {
          final taken = made.receive(fed);
          final left = start.padsBefore ? taken - 2 : taken;
          if (_session == null && left < rest.length) addBytes(Uint8List.sublistView(rest, left < 0 ? 0 : left));
        }
    }
  }

  /// The session ended: [text] is what the terminal shows of what came
  /// meanwhile. Called by the session's onOver.
  void released(ZmodemSession session, Uint8List text) {
    if (!identical(_session, session)) return;
    _session = null;
    if (text.isNotEmpty) _pass(text);
  }

  /// The connection ended: a transfer under way ends with it, and what was
  /// kept back is shown.
  void connectionEnded() {
    _session?.connectionLost();
    _flushHeld();
  }

  /// The person stops the transfer.
  void cancel() => _session?.cancel();

  void _flushHeld() {
    _holdTimer?.cancel();
    final held = _held;
    _held = null;
    if (held != null && held.isNotEmpty) _pass(held);
  }

  void _pass(Uint8List bytes) {
    if (bytes.isEmpty) return;
    if (bytes.length >= 2) {
      _lastTwo
        ..clear()
        ..addAll([bytes[bytes.length - 2], bytes[bytes.length - 1]]);
    } else {
      _lastTwo.add(bytes[0]);
      if (_lastTwo.length > 2) _lastTwo.removeAt(0);
    }
    passthrough(bytes);
  }

  /// Ends it all: a transfer under way is stopped as the connection would.
  void dispose() {
    _holdTimer?.cancel();
    _session?.connectionLost();
    _session = null;
  }
}
