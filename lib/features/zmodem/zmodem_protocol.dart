// ZMODEM (rz and sz in a terminal, 5.0): the frames of the protocol, as
// Chuck Forsberg's description of it and lrzsz (the rz and sz a host
// has) write and read them. What goes out is built here; what comes in is
// read by [ZmodemReader], a byte at a time, across however many pieces the
// connection cuts it into.
import 'dart:convert';
import 'dart:typed_data';

/// The bytes of the protocol.
abstract final class Zm {
  static const zpad = 0x2a; // '*', the start of a header
  static const zdle = 0x18; // the escape, and CAN
  static const zbin = 0x41; // 'A': a binary header with a 16-bit check
  static const zhex = 0x42; // 'B': a header in hexadecimal
  static const zbin32 = 0x43; // 'C': a binary header with a 32-bit check
  static const zbinr32 = 0x44; // 'D': run-length encoded, never asked for here

  static const xon = 0x11;
  static const xoff = 0x13;
  static const can = 0x18;
  static const bs = 0x08;

  // The kinds of header.
  static const zrqinit = 0;
  static const zrinit = 1;
  static const zsinit = 2;
  static const zack = 3;
  static const zfile = 4;
  static const zskip = 5;
  static const znak = 6;
  static const zabort = 7;
  static const zfin = 8;
  static const zrpos = 9;
  static const zdata = 10;
  static const zeof = 11;
  static const zferr = 12;
  static const zcrc = 13;
  static const zchallenge = 14;
  static const zcompl = 15;
  static const zcan = 16;
  static const zfreecnt = 17;
  static const zcommand = 18;
  static const zstderr = 19;

  // How a data subpacket ends.
  static const zcrce = 0x68; // 'h': the frame ends, a header follows
  static const zcrcg = 0x69; // 'i': more data follows, no answer wanted
  static const zcrcq = 0x6a; // 'j': more data follows, a ZACK wanted
  static const zcrcw = 0x6b; // 'k': the frame ends, a ZACK wanted
  static const zrub0 = 0x6c; // 'l': an escaped 0x7f
  static const zrub1 = 0x6d; // 'm': an escaped 0xff

  // What a receiver says it can do (the fourth byte of its ZRINIT).
  static const canfdx = 0x01;
  static const canovio = 0x02;
  static const canfc32 = 0x20;
  static const escctl = 0x40;
  static const esc8 = 0x80;

  /// A data subpacket's most bytes: the protocol's 8192, and room to spare
  /// for a sender that pads. Past this, what comes is no subpacket.
  static const maxSubpacket = 16384;

  /// The sequence that ends a transfer at once (lrzsz's own: ten CANs, then
  /// ten backspaces that take them off a line where nothing was listening).
  static final Uint8List abortSequence = Uint8List.fromList([
    for (var i = 0; i < 10; i++) can,
    for (var i = 0; i < 10; i++) bs,
  ]);

  /// The two letters a sender ends a session with, after the receiver's ZFIN.
  static final Uint8List overAndOut = Uint8List.fromList([0x4f, 0x4f]);

  /// The name of a header kind, for a report.
  static String name(int type) => switch (type) {
        zrqinit => 'ZRQINIT',
        zrinit => 'ZRINIT',
        zsinit => 'ZSINIT',
        zack => 'ZACK',
        zfile => 'ZFILE',
        zskip => 'ZSKIP',
        znak => 'ZNAK',
        zabort => 'ZABORT',
        zfin => 'ZFIN',
        zrpos => 'ZRPOS',
        zdata => 'ZDATA',
        zeof => 'ZEOF',
        zferr => 'ZFERR',
        zcrc => 'ZCRC',
        zchallenge => 'ZCHALLENGE',
        zcompl => 'ZCOMPL',
        zcan => 'ZCAN',
        zfreecnt => 'ZFREECNT',
        zcommand => 'ZCOMMAND',
        zstderr => 'ZSTDERR',
        _ => 'type $type',
      };
}

// â”€â”€ Checks â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€

final Uint16List _crc16Table = () {
  final t = Uint16List(256);
  for (var i = 0; i < 256; i++) {
    var c = i << 8;
    for (var j = 0; j < 8; j++) {
      c = (c & 0x8000) != 0 ? ((c << 1) ^ 0x1021) : (c << 1);
    }
    t[i] = c & 0xffff;
  }
  return t;
}();

final Uint32List _crc32Table = () {
  final t = Uint32List(256);
  for (var i = 0; i < 256; i++) {
    var c = i;
    for (var j = 0; j < 8; j++) {
      c = (c & 1) != 0 ? (0xedb88320 ^ (c >> 1)) : (c >> 1);
    }
    t[i] = c;
  }
  return t;
}();

/// The 16-bit check (CCITT, as XMODEM's) of [bytes], from [crc].
int zmCrc16(Iterable<int> bytes, [int crc = 0]) {
  for (final b in bytes) {
    crc = ((crc << 8) & 0xffff) ^ _crc16Table[((crc >> 8) ^ b) & 0xff];
  }
  return crc;
}

/// One byte more of a 16-bit check.
int zmCrc16Byte(int crc, int b) => ((crc << 8) & 0xffff) ^ _crc16Table[((crc >> 8) ^ b) & 0xff];

/// One byte more of a 32-bit check (begun at 0xffffffff, finished by ~).
int zmCrc32Byte(int crc, int b) => _crc32Table[(crc ^ b) & 0xff] ^ (crc >> 8);

/// The 32-bit check of [bytes], finished.
int zmCrc32(Iterable<int> bytes) {
  var crc = 0xffffffff;
  for (final b in bytes) {
    crc = zmCrc32Byte(crc, b);
  }
  return (~crc) & 0xffffffff;
}

// â”€â”€ A header â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€

/// One header: its kind and its four bytes. For a position the four bytes
/// are a number, the first the lowest; for flags the fourth is ZF0.
class ZmodemHeader {
  const ZmodemHeader(this.type, [this.p0 = 0, this.p1 = 0, this.p2 = 0, this.p3 = 0, this.format = Zm.zhex]);

  /// A header that carries a position (ZRPOS, ZACK, ZDATA, ZEOF).
  factory ZmodemHeader.at(int type, int position, {int format = Zm.zhex}) => ZmodemHeader(
      type, position & 0xff, (position >> 8) & 0xff, (position >> 16) & 0xff, (position >> 24) & 0xff, format);

  final int type;
  final int p0;
  final int p1;
  final int p2;
  final int p3;

  /// How it came or goes: [Zm.zhex], [Zm.zbin] or [Zm.zbin32].
  final int format;

  /// The four bytes as a position.
  int get position => p0 | (p1 << 8) | (p2 << 16) | (p3 << 24);

  /// ZF0, the flags of a ZRINIT or a ZFILE (the fourth byte).
  int get zf0 => p3;

  /// What a receiver's ZRINIT says of its buffer: 0 where it takes a stream
  /// of any length.
  int get bufferSize => p0 | (p1 << 8);

  List<int> get _five => [type, p0, p1, p2, p3];

  /// The header in hexadecimal: `**`, ZDLE, `B`, the kind, the four bytes and
  /// the check as hex digits, then CR and LF (with its high bit, as lrzsz
  /// writes it), and an XON but after ZACK and ZFIN.
  Uint8List hex() {
    final crc = zmCrc16(_five);
    final out = BytesBuilder(copy: false)
      ..add([Zm.zpad, Zm.zpad, Zm.zdle, Zm.zhex])
      ..add(_hexDigits([..._five, crc >> 8, crc & 0xff]))
      ..add([0x0d, 0x8a]);
    if (type != Zm.zack && type != Zm.zfin) out.addByte(Zm.xon);
    return out.takeBytes();
  }

  /// The header in binary with a 16-bit check, escaped for the line.
  Uint8List binary({bool escapeControls = false}) {
    final crc = zmCrc16(_five);
    final out = BytesBuilder(copy: false)..add([Zm.zpad, Zm.zdle, Zm.zbin]);
    final esc = ZmodemEscaper(escapeControls: escapeControls);
    for (final b in [..._five, crc >> 8, crc & 0xff]) {
      esc.add(out, b);
    }
    return out.takeBytes();
  }

  @override
  String toString() => '${Zm.name(type)}($position)';
}

List<int> _hexDigits(List<int> bytes) {
  const digits = '0123456789abcdef';
  return [
    for (final b in bytes) ...[digits.codeUnitAt((b >> 4) & 0xf), digits.codeUnitAt(b & 0xf)],
  ];
}

// â”€â”€ Escaping â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€

/// Escapes what goes out as lrzsz does: ZDLE, XON, XOFF and DLE with either
/// high bit, a CR after an @ (a Telnet line ends there), and every control
/// character where the receiver asks for that ([escapeControls]).
class ZmodemEscaper {
  ZmodemEscaper({this.escapeControls = false});

  final bool escapeControls;
  int _last = 0;

  void add(BytesBuilder out, int b) {
    b &= 0xff;
    var escape = false;
    switch (b) {
      case Zm.zdle:
      case 0x10:
      case 0x90:
      case 0x11:
      case 0x91:
      case 0x13:
      case 0x93:
        escape = true;
      case 0x0d:
      case 0x8d:
        escape = escapeControls || (_last & 0x7f) == 0x40;
      default:
        if (escapeControls && (b & 0x60) == 0) escape = true;
    }
    if (escapeControls && b == 0x7f) {
      out
        ..addByte(Zm.zdle)
        ..addByte(Zm.zrub0);
    } else if (escapeControls && b == 0xff) {
      out
        ..addByte(Zm.zdle)
        ..addByte(Zm.zrub1);
    } else if (escape) {
      out
        ..addByte(Zm.zdle)
        ..addByte(b ^ 0x40);
    } else {
      out.addByte(b);
    }
    _last = b;
  }
}

/// A data subpacket with a 16-bit check: [data] escaped, ZDLE and [end] (one
/// of [Zm.zcrce], [Zm.zcrcg], [Zm.zcrcq], [Zm.zcrcw]), the check escaped.
/// lrzsz writes an XON after one that ends with ZCRCW, and so does this.
Uint8List zmSubpacket(List<int> data, int end, {bool escapeControls = false}) {
  final out = BytesBuilder(copy: false);
  final esc = ZmodemEscaper(escapeControls: escapeControls);
  var crc = 0;
  for (final b in data) {
    esc.add(out, b);
    crc = zmCrc16Byte(crc, b);
  }
  crc = zmCrc16Byte(crc, end);
  out
    ..addByte(Zm.zdle)
    ..addByte(end);
  esc
    ..add(out, crc >> 8)
    ..add(out, crc & 0xff);
  if (end == Zm.zcrcw) out.addByte(Zm.xon);
  return out.takeBytes();
}

/// What a ZFILE's subpacket says of a file: its name, a NUL, then its length,
/// its time (seconds, octal), its mode (octal), a serial number of 0, the
/// files left and the bytes left, then a NUL.
Uint8List zmFileInfo(String name, int length,
    {DateTime? modified, int mode = 0x1a4, int filesLeft = 1, int bytesLeft = 0}) {
  final seconds = modified == null ? 0 : modified.millisecondsSinceEpoch ~/ 1000;
  final props = '$length ${seconds.toRadixString(8)} ${mode.toRadixString(8)} 0 $filesLeft $bytesLeft';
  return Uint8List.fromList([...utf8.encode(name), 0, ...props.codeUnits, 0]);
}

/// A file as a ZFILE's subpacket offers it.
class ZmodemFileOffer {
  const ZmodemFileOffer({required this.name, this.length, this.modified, this.filesLeft, this.bytesLeft});

  /// The name as the host gave it (its bytes read as UTF-8, a bad byte as a
  /// replacement character): nothing on this device is named by it before
  /// it is made safe.
  final String name;

  /// Its length, where the host said it.
  final int? length;
  final DateTime? modified;
  final int? filesLeft;
  final int? bytesLeft;

  /// Reads the subpacket; null where it holds no name.
  static ZmodemFileOffer? parse(Uint8List data) {
    final nul = data.indexOf(0);
    final nameBytes = nul < 0 ? data : Uint8List.sublistView(data, 0, nul);
    if (nameBytes.isEmpty) return null;
    final name = _decodeUtf8(nameBytes);
    var rest = '';
    if (nul >= 0 && nul + 1 < data.length) {
      final end = data.indexOf(0, nul + 1);
      rest = String.fromCharCodes(Uint8List.sublistView(data, nul + 1, end < 0 ? data.length : end));
    }
    final parts = rest.trim().split(RegExp(r'\s+')).where((p) => p.isNotEmpty).toList();
    int? dec(int i) => i < parts.length ? int.tryParse(parts[i]) : null;
    int? oct(int i) => i < parts.length ? int.tryParse(parts[i], radix: 8) : null;
    final length = dec(0);
    final seconds = oct(1);
    return ZmodemFileOffer(
      name: name,
      length: length != null && length >= 0 ? length : null,
      // A time a date can hold (up to the end of the year 9999), else none.
      modified: seconds != null && seconds > 0 && seconds <= _latestSeconds
          ? DateTime.fromMillisecondsSinceEpoch(seconds * 1000)
          : null,
      filesLeft: dec(4),
      bytesLeft: dec(5),
    );
  }
}

/// The last second of the year 9999, in seconds since 1970.
const _latestSeconds = 253402300799;

String _decodeUtf8(List<int> bytes) => utf8.decode(bytes, allowMalformed: true);

// â”€â”€ Reading what comes â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€

/// What [ZmodemReader] found.
sealed class ZmodemEvent {
  const ZmodemEvent();
}

/// A header, its check good.
class ZmodemHeaderEvent extends ZmodemEvent {
  const ZmodemHeaderEvent(this.header);
  final ZmodemHeader header;
  @override
  String toString() => 'header $header';
}

/// A data subpacket: its bytes, how it ended, and whether its check was good.
class ZmodemDataEvent extends ZmodemEvent {
  const ZmodemDataEvent(this.data, this.end, {required this.good});
  final Uint8List data;
  final int end;
  final bool good;
  @override
  String toString() => 'data ${data.length} ${String.fromCharCode(end)}${good ? '' : ' bad'}';
}

/// Five CANs in a row: the other side ended the transfer.
class ZmodemCancelEvent extends ZmodemEvent {
  const ZmodemCancelEvent();
  @override
  String toString() => 'cancel';
}

/// What came between frames: text of the host's own (a program printing,
/// the shell's prompt once the program ended), or noise of the line.
class ZmodemTextEvent extends ZmodemEvent {
  const ZmodemTextEvent(this.bytes);
  final Uint8List bytes;
  @override
  String toString() => 'text ${bytes.length}';
}

/// A header whose check failed, or something no frame can be: the line or
/// the peer is not speaking the protocol as it should.
class ZmodemGarbleEvent extends ZmodemEvent {
  const ZmodemGarbleEvent(this.what);
  final String what;
  @override
  String toString() => 'garble $what';
}

enum _R { seek, pad, padZdle, hex, bin, sub, subCrc }

/// Reads the protocol from what comes, a byte at a time and across pieces:
/// headers in any of the three forms, the data subpackets after the headers
/// that carry them (ZFILE, ZSINIT, ZDATA, ZCOMMAND), five CANs, and text
/// between frames. A subpacket's check is the one of the header before it.
///
/// [feed] gives what it found to [onEvent] as it finds it; [onEvent] may stop
/// it ([stop]), and [feed] then says how many bytes it took.
class ZmodemReader {
  ZmodemReader(this.onEvent);

  final void Function(ZmodemEvent event) onEvent;

  var _state = _R.seek;
  var _stopped = false;

  /// Whether a subpacket is read after the header now read (the reader knows
  /// which headers carry one; [huntHeaders] and [expectSubpacket] say so too).
  var _subpacketNext = false;
  var _crc32 = false;
  var _cans = 0;
  var _escaped = false;

  // A header being read.
  final _hex = <int>[];
  final _bin = <int>[];
  var _binFormat = Zm.zbin;

  // Bytes after a hex header that belong to it (CR, LF, XON).
  var _hexTail = 0;

  // A subpacket being read.
  final _sub = BytesBuilder(copy: false);
  var _subLength = 0;
  var _subEnd = 0;
  final _subCrc = <int>[];

  // Text being gathered.
  final _text = BytesBuilder(copy: false);
  final _held = <int>[];

  /// Stops [feed] after the event it is giving.
  void stop() => _stopped = true;

  /// From now on only headers are looked for: what a receiver does after it
  /// asked again for data at a position (a ZRPOS), until the sender's next
  /// header.
  void huntHeaders() {
    if (_state == _R.sub || _state == _R.subCrc) _state = _R.seek;
    _sub.clear();
    _subLength = 0;
    _subCrc.clear();
    _escaped = false;
  }

  /// Feeds [data]; the bytes taken (all of them, unless [stop] was called).
  int feed(Uint8List data, [int start = 0]) {
    _stopped = false;
    var i = start;
    while (i < data.length) {
      _byte(data[i]);
      i++;
      if (_stopped) {
        _flushText();
        return i - start;
      }
    }
    _flushText();
    return i - start;
  }

  void _emit(ZmodemEvent e) {
    _flushText();
    onEvent(e);
  }

  void _flushText() {
    if (_text.length > 0) {
      final bytes = _text.takeBytes();
      onEvent(ZmodemTextEvent(bytes));
    }
  }

  void _textByte(int b) {
    // XON and XOFF between frames are the line's, not text.
    if (b == Zm.xon || b == Zm.xoff || b == 0x91 || b == 0x93) return;
    _text.addByte(b);
  }

  /// Bytes taken as the start of a frame that was none: text after all.
  void _giveBackHeld() {
    for (final b in _held) {
      _textByte(b);
    }
    _held.clear();
  }

  bool _countCan(int b) {
    if (b == Zm.can) {
      _cans++;
      if (_cans >= 5) {
        _cans = 0;
        _held.clear();
        _state = _R.seek;
        _escaped = false;
        _emit(const ZmodemCancelEvent());
        return true;
      }
    } else {
      _cans = 0;
    }
    return false;
  }

  void _byte(int b) {
    if (_countCan(b)) return;
    switch (_state) {
      case _R.seek:
        if (_hexTail > 0) {
          _hexTail--;
          if (b == 0x0d || b == 0x0a || b == 0x8a || b == 0x8d || b == Zm.xon) return;
          _hexTail = 0;
        }
        if (b == Zm.zpad) {
          _held
            ..clear()
            ..add(b);
          _state = _R.pad;
        } else {
          _textByte(b);
        }
      case _R.pad:
        _held.add(b);
        if (b == Zm.zpad) {
          // (Several pads may come before the ZDLE.)
          if (_held.length > 8) {
            _held.removeAt(0);
            _textByte(Zm.zpad);
          }
        } else if (b == Zm.zdle) {
          _state = _R.padZdle;
        } else {
          _state = _R.seek;
          _giveBackHeld();
        }
      case _R.padZdle:
        _held.add(b);
        switch (b) {
          case Zm.zhex:
            _held.clear();
            _hex.clear();
            _state = _R.hex;
          case Zm.zbin:
          case Zm.zbin32:
            _held.clear();
            _bin.clear();
            _escaped = false;
            _binFormat = b;
            _state = _R.bin;
          case Zm.zbinr32:
            _held.clear();
            _state = _R.seek;
            _emit(const ZmodemGarbleEvent('run-length encoded header'));
          default:
            if (b == Zm.zdle) {
              // ZDLE twice: CANs are being counted.
              _held.removeLast();
              return;
            }
            _state = _R.seek;
            _giveBackHeld();
        }
      case _R.hex:
        final v = _hexValue(b);
        if (v < 0) {
          _state = _R.seek;
          _emit(const ZmodemGarbleEvent('a hex header with a character that is no hex digit'));
          if (b == Zm.zpad) _byte(b);
          return;
        }
        _hex.add(v);
        if (_hex.length == 14) {
          final bytes = [for (var k = 0; k < 14; k += 2) (_hex[k] << 4) | _hex[k + 1]];
          _state = _R.seek;
          _hexTail = 3;
          if (zmCrc16(bytes.sublist(0, 5)) != ((bytes[5] << 8) | bytes[6])) {
            _emit(const ZmodemGarbleEvent('a hex header whose check failed'));
            return;
          }
          _header(ZmodemHeader(bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], Zm.zhex));
        }
      case _R.bin:
        final v = _unescape(b);
        if (v == null) return;
        if (v >= 0x100) {
          _state = _R.seek;
          _emit(const ZmodemGarbleEvent('a binary header cut by a subpacket end'));
          return;
        }
        _bin.add(v);
        final need = _binFormat == Zm.zbin32 ? 9 : 7;
        if (_bin.length == need) {
          _state = _R.seek;
          final five = _bin.sublist(0, 5);
          final bool good;
          if (_binFormat == Zm.zbin32) {
            final got = _bin[5] | (_bin[6] << 8) | (_bin[7] << 16) | (_bin[8] << 24);
            good = zmCrc32(five) == got;
          } else {
            good = zmCrc16(five) == ((_bin[5] << 8) | _bin[6]);
          }
          if (!good) {
            _emit(const ZmodemGarbleEvent('a binary header whose check failed'));
            return;
          }
          _header(ZmodemHeader(five[0], five[1], five[2], five[3], five[4], _binFormat));
        }
      case _R.sub:
        final v = _unescape(b);
        if (v == null) return;
        if (v >= 0x100) {
          _subEnd = v & 0xff;
          _subCrc.clear();
          _state = _R.subCrc;
          return;
        }
        _sub.addByte(v);
        _subLength++;
        if (_subLength > Zm.maxSubpacket) {
          huntHeaders();
          _emit(const ZmodemGarbleEvent('a data subpacket longer than the protocol allows'));
        }
      case _R.subCrc:
        final v = _unescape(b);
        if (v == null) return;
        if (v >= 0x100) {
          huntHeaders();
          _emit(const ZmodemGarbleEvent('a subpacket end inside a check'));
          return;
        }
        _subCrc.add(v);
        if (_subCrc.length == (_crc32 ? 4 : 2)) {
          final data = _sub.takeBytes();
          _subLength = 0;
          final bool good;
          if (_crc32) {
            var crc = 0xffffffff;
            for (final d in data) {
              crc = zmCrc32Byte(crc, d);
            }
            crc = (~zmCrc32Byte(crc, _subEnd)) & 0xffffffff;
            good = crc == (_subCrc[0] | (_subCrc[1] << 8) | (_subCrc[2] << 16) | (_subCrc[3] << 24));
          } else {
            var crc = 0;
            for (final d in data) {
              crc = zmCrc16Byte(crc, d);
            }
            crc = zmCrc16Byte(crc, _subEnd);
            good = crc == ((_subCrc[0] << 8) | _subCrc[1]);
          }
          // After ZCRCG and ZCRCQ another subpacket follows; after ZCRCE and
          // ZCRCW, a header.
          final more = good && (_subEnd == Zm.zcrcg || _subEnd == Zm.zcrcq);
          _state = more ? _R.sub : _R.seek;
          _emit(ZmodemDataEvent(data, _subEnd, good: good));
        }
    }
  }

  void _header(ZmodemHeader h) {
    _crc32 = h.format == Zm.zbin32;
    _subpacketNext =
        h.type == Zm.zfile || h.type == Zm.zsinit || h.type == Zm.zdata || h.type == Zm.zcommand;
    if (_subpacketNext) {
      _state = _R.sub;
      _sub.clear();
      _subLength = 0;
      _escaped = false;
      // (A hex header's CR and LF never come before a subpacket: those
      // headers are sent in binary. Where one is hex all the same, its tail
      // bytes are taken by the subpacket's reader and fail its check.)
      _hexTail = 0;
    }
    _emit(ZmodemHeaderEvent(h));
  }

  /// One byte of an escaped stream: null while it is not complete (a ZDLE,
  /// or an XON that is the line's), the byte, or 0x100 plus a subpacket end.
  int? _unescape(int b) {
    if (!_escaped) {
      if (b == Zm.zdle) {
        _escaped = true;
        return null;
      }
      if (b == Zm.xon || b == Zm.xoff || b == 0x91 || b == 0x93) return null;
      return b;
    }
    if (b == Zm.xon || b == Zm.xoff || b == 0x91 || b == 0x93) return null;
    if (b == Zm.zdle) return null; // counted as a CAN
    _escaped = false;
    switch (b) {
      case Zm.zcrce:
      case Zm.zcrcg:
      case Zm.zcrcq:
      case Zm.zcrcw:
        return 0x100 | b;
      case Zm.zrub0:
        return 0x7f;
      case Zm.zrub1:
        return 0xff;
    }
    return b ^ 0x40;
  }

  static int _hexValue(int b) {
    if (b >= 0x30 && b <= 0x39) return b - 0x30;
    if (b >= 0x61 && b <= 0x66) return b - 0x61 + 10;
    if (b >= 0x41 && b <= 0x46) return b - 0x41 + 10;
    return -1;
  }
}
