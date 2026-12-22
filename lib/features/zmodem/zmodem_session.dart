// One ZMODEM transfer in a terminal (5.0): the host ran sz (its files come
// to this device) or rz (files of this device go to it). The protocol's side
// of it: what is answered and sent, in which order, and when it is over.
// What a file becomes here, what the person is asked and what is shown is
// the [ZmodemDelegate]'s.
import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:zestssh/features/zmodem/zmodem_protocol.dart';

/// Which way the files go.
enum ZmodemDirection {
  /// The host runs sz: its files come to this device.
  download,

  /// The host runs rz: files of this device go to it.
  upload,
}

/// How a transfer ended.
enum ZmodemEnd {
  /// Every file went as agreed (a file skipped by either side included).
  done,

  /// The person said no.
  declined,

  /// The person stopped it.
  cancelled,

  /// The program on the host ended it (it was stopped there, or failed).
  hostCancelled,

  /// The program on the host stopped waiting before the person answered.
  hostGaveUp,

  /// The host stopped answering in the middle of it.
  hostSilent,

  /// The connection ended in the middle of it.
  connectionLost,

  /// Refused, as the app is locked and nobody can answer.
  locked,

  /// Refused: this session takes no files (a team's host with files turned
  /// off, a watched session).
  notAllowed,

  /// What the host sent did not follow the protocol.
  protocol,

  /// The host asked this device to run a command (ZCOMMAND): never done.
  commandRefused,

  /// A file could not be written or read on this device.
  localError,

  /// The files are larger than a transfer may be.
  tooLarge,

  /// The host offered more files than a transfer may bring
  /// ([zmodemMostFiles]).
  tooMany,
}

/// The most files a transfer from the host may offer, taken or not: a host's
/// sz could otherwise offer empty files without end, each made in the folder
/// and each a row of the transfer list.
const int zmodemMostFiles = 10000;

/// What the person answered when a transfer was asked for.
enum ZmodemAnswer { accept, decline, locked, notAllowed }

/// Where the bytes of a file that comes go.
abstract class ZmodemSink {
  /// The next bytes of the file, in order. False where they may not be
  /// written (the transfer has passed its limit); the transfer then ends.
  bool add(Uint8List data);

  /// Every byte came: the file is put in place.
  Future<void> finish();

  /// The file did not come whole: what was written of it goes.
  Future<void> discard();
}

/// A file of this device that goes to the host.
abstract class ZmodemSource {
  /// The name the host is given: a file name, no folder.
  String get name;
  int get length;
  DateTime? get modified;

  /// [count] bytes from [offset] (fewer at the end).
  Future<Uint8List> read(int offset, int count);

  Future<void> close();
}

/// What a transfer asks of the app, and tells it.
abstract class ZmodemDelegate {
  /// The host's sz offers files: whether to take them.
  Future<ZmodemAnswer> downloadAsked();

  /// The host's rz waits for files: the files, or null for none (with the
  /// answer that says why).
  Future<({ZmodemAnswer answer, List<ZmodemSource>? files})> uploadAsked();

  /// A file the host offers: where it goes, or null where it is not taken
  /// (the delegate says why to the person).
  Future<ZmodemSink?> offered(ZmodemFileOffer offer);

  /// A file starts: the number of it (from 0), its name, and its length
  /// where it is known.
  void fileStarted(int index, String name, int? length);

  /// Bytes of the file that is going: [done] of it so far.
  void fileProgress(int done);

  /// The file is done: put in place or received whole by the host, or
  /// skipped by the host ([skippedByHost]).
  void fileFinished({bool skippedByHost = false});

  /// The transfer ended; [detail] says what happened in English, for a
  /// report (never a file's name).
  void ended(ZmodemEnd end, {String? detail});
}

enum _Phase { asking, running, finishing, draining, over }

/// What this device answers as a receiver: it takes a stream (full duplex,
/// writes while it reads) and 32-bit checks.
const _rinit = ZmodemHeader(Zm.zrinit, 0, 0, 0, Zm.canfdx | Zm.canovio | Zm.canfc32);

enum _Rx { ready, offerPending, waitData, data, closing }

enum _Tx { idle, offered, sending, eofSent, fin }

/// One transfer, from the header that started it until the line is the
/// terminal's again.
///
/// Every byte from the host goes to [receive] while it lasts, and none of
/// them to the terminal: binary frames never draw on the screen. [write]
/// sends to the host. When it is over, [onOver] gets what the terminal is
/// to show after all (the shell's prompt that came while the person was
/// asked, say), and the session takes no more bytes.
class ZmodemSession {
  ZmodemSession({
    required this.direction,
    required this.write,
    required this.delegate,
    required this.onOver,
    this.hostQuietLimit,
    this.silenceLimit = const Duration(seconds: 30),
    this.window = 256 * 1024,
    this.ackEvery = 32 * 1024,
  }) {
    _reader = ZmodemReader(_event);
  }

  final ZmodemDirection direction;
  final void Function(Uint8List bytes) write;
  final ZmodemDelegate delegate;
  final void Function(Uint8List text) onOver;

  /// How long the host may say nothing while the person is asked before it
  /// is taken to have stopped waiting: lrzsz's sz asks again every 20
  /// seconds (and gives up after 30), its rz every 10 (and gives up after
  /// 50). Null for those defaults.
  final Duration? hostQuietLimit;

  /// How long the host may say nothing in the middle of a transfer.
  final Duration silenceLimit;

  /// How many bytes an upload sends ahead of what the host acknowledged.
  final int window;

  /// How often an upload asks the host to acknowledge (ZCRCQ).
  final int ackEvery;

  late final ZmodemReader _reader;
  var _phase = _Phase.asking;
  ZmodemEnd? _end;

  /// Whether it is over: the line is the terminal's again.
  bool get isOver => _phase == _Phase.over;

  /// Whether the transfer itself has ended (it may still be taking what the
  /// host sends after it was stopped).
  bool get hasEnded => _end != null;

  /// How it ended, once it has.
  ZmodemEnd? get end => _end;

  // While the person is asked: whether the host still waits.
  Timer? _quiet;
  var _hostMayBeGone = false;
  final _pending = BytesBuilder(copy: false);
  static const _pendingMost = 64 * 1024;

  // In the middle of a transfer.
  Timer? _silence;
  var _errors = 0;
  static const _errorsMost = 10;
  ZmodemHeader? _lastSent;

  // Draining after a stop.
  Timer? _drainIdle;
  Timer? _drainCap;
  final _tail = <int>[];
  static const _tailMost = 8192;

  Timer? _finishTimer;

  // Download.
  var _rx = _Rx.ready;
  ZmodemSink? _sink;
  var _rxOffset = 0;
  var _rxIndex = 0;
  var _rxOffers = 0;
  var _rxGen = 0;

  // Upload.
  var _tx = _Tx.idle;
  List<ZmodemSource> _sources = const [];
  var _txIndex = 0;
  var _txGen = 0;
  var _acked = 0;

  /// How far into the file has been sent: the host acknowledges no more.
  var _sentTo = 0;
  var _rxFlags = 0;
  var _rxBuffer = 0;
  var _zfileTries = 0;
  Completer<void>? _ackWaiter;

  bool get _escctl => (_rxFlags & Zm.escctl) != 0;

  /// Takes [data] from the host; the bytes it took (fewer than all only
  /// where it ended inside them: the rest is the terminal's).
  int receive(Uint8List data) {
    if (_phase == _Phase.over) return 0;
    if (_phase == _Phase.draining) {
      _drainBytes(data);
      return data.length;
    }
    if (_phase == _Phase.running || _phase == _Phase.finishing) _touchSilence();
    final taken = _reader.feed(data);
    return taken;
  }

  /// Starts it: the header that began it is in what [receive] gets first.
  /// The person is asked here.
  void start() {
    _armQuiet();
    if (direction == ZmodemDirection.download) {
      unawaited(_askDownload());
    } else {
      unawaited(_askUpload());
    }
  }

  /// The person stops it: the host's program is told (the abort sequence)
  /// and the terminal is the line's again once the host has stopped sending.
  void cancel() {
    if (_end != null) return;
    if (_phase == _Phase.asking) {
      _declined(ZmodemEnd.cancelled);
      return;
    }
    _abort(ZmodemEnd.cancelled, 'stopped by the person');
  }

  /// The connection ended: nothing can be sent or come any more.
  void connectionLost() {
    if (_phase == _Phase.over) return;
    if (_end == null) {
      _finishEnd(ZmodemEnd.connectionLost, 'the connection ended');
    }
    _over();
  }

  // ── Asking ─────────────────────────────────────────────────────────

  Duration get _quietLimit =>
      hostQuietLimit ??
      (direction == ZmodemDirection.download
          ? const Duration(seconds: 21)
          : const Duration(milliseconds: 11500));

  void _armQuiet() {
    _quiet?.cancel();
    _quiet = Timer(_quietLimit, () {
      _hostMayBeGone = true;
      // Still asked: the question goes, as there is nobody to answer to.
      if (_phase == _Phase.asking) _gaveUp();
    });
  }

  Future<void> _askDownload() async {
    final ZmodemAnswer answer;
    try {
      answer = await delegate.downloadAsked();
    } catch (e) {
      if (_phase == _Phase.asking) _declined(ZmodemEnd.localError, '$e');
      return;
    }
    if (_phase != _Phase.asking) return;
    if (answer != ZmodemAnswer.accept) {
      _declined(_endOf(answer));
      return;
    }
    if (_hostMayBeGone) {
      _gaveUp();
      return;
    }
    _running();
    _send(_rinit);
  }

  Future<void> _askUpload() async {
    final ({ZmodemAnswer answer, List<ZmodemSource>? files}) asked;
    try {
      asked = await delegate.uploadAsked();
    } catch (e) {
      if (_phase == _Phase.asking) _declined(ZmodemEnd.localError, '$e');
      return;
    }
    final files = asked.files;
    if (_phase != _Phase.asking) {
      for (final f in files ?? const <ZmodemSource>[]) {
        unawaited(f.close());
      }
      return;
    }
    if (asked.answer != ZmodemAnswer.accept || files == null || files.isEmpty) {
      _declined(asked.answer == ZmodemAnswer.accept ? ZmodemEnd.declined : _endOf(asked.answer));
      return;
    }
    if (_hostMayBeGone) {
      for (final f in files) {
        unawaited(f.close());
      }
      _gaveUp();
      return;
    }
    _sources = files;
    _running();
    _offerNext();
  }

  ZmodemEnd _endOf(ZmodemAnswer a) => switch (a) {
        ZmodemAnswer.locked => ZmodemEnd.locked,
        ZmodemAnswer.notAllowed => ZmodemEnd.notAllowed,
        _ => ZmodemEnd.declined,
      };

  void _running() {
    _quiet?.cancel();
    _phase = _Phase.running;
    // What came while the person was asked was the line's noise.
    _pending.clear();
    _touchSilence();
  }

  /// Not taken: the host's program is told where it still waits; where it
  /// has stopped waiting already, nothing is sent (it would be typed into the
  /// shell), and what came meanwhile is shown.
  void _declined(ZmodemEnd end, [String? detail]) {
    if (_hostMayBeGone) {
      _finishEnd(end, detail ?? 'the host had stopped waiting');
      _over();
      return;
    }
    _abort(end, detail ?? end.name);
  }

  void _gaveUp() {
    _finishEnd(ZmodemEnd.hostGaveUp, 'the host stopped waiting before the answer');
    _over();
  }

  // ── Events ─────────────────────────────────────────────────────────

  void _event(ZmodemEvent e) {
    switch (_phase) {
      case _Phase.asking:
        _askingEvent(e);
      case _Phase.running:
        if (direction == ZmodemDirection.download) {
          _downloadEvent(e);
        } else {
          _uploadEvent(e);
        }
      case _Phase.finishing:
        _finishingEvent(e);
      case _Phase.draining:
      case _Phase.over:
        break;
    }
  }

  void _askingEvent(ZmodemEvent e) {
    switch (e) {
      case ZmodemHeaderEvent(:final header):
        // The host asks again: it still waits.
        if (header.type == Zm.zrqinit || header.type == Zm.zrinit) {
          if (header.type == Zm.zrinit) _noteReceiver(header);
          _armQuiet();
        }
      case ZmodemCancelEvent():
        _hostMayBeGone = true;
        _finishEnd(ZmodemEnd.hostCancelled, 'the host ended it before the answer');
        _over();
      case ZmodemTextEvent(:final bytes):
        if (_pending.length < _pendingMost) _pending.add(bytes);
        // Text of the host's own after its last header: its program has
        // ended (the shell's prompt), whatever the clock says.
        if (bytes.any((b) => b > 0x20 && b != 0x7f && b != Zm.xon)) {
          _hostMayBeGone = true;
          _gaveUp();
        }
      case ZmodemDataEvent():
      case ZmodemGarbleEvent():
        break;
    }
  }

  void _noteReceiver(ZmodemHeader h) {
    _rxFlags = h.zf0;
    _rxBuffer = h.bufferSize;
  }

  // ── Download (the host's sz) ───────────────────────────────────────

  void _downloadEvent(ZmodemEvent e) {
    switch (e) {
      case ZmodemCancelEvent():
        _hostEnded('the host sent the abort sequence');
      case ZmodemTextEvent():
        break;
      case ZmodemGarbleEvent(:final what):
        _garbled(what);
      case ZmodemHeaderEvent(:final header):
        _downloadHeader(header);
      case ZmodemDataEvent():
        _downloadData(e);
    }
  }

  void _downloadHeader(ZmodemHeader h) {
    switch (h.type) {
      case Zm.zrqinit:
        if (_rx == _Rx.ready) _send(_rinit);
      case Zm.zsinit:
      case Zm.zfile:
        // Their subpackets follow (_downloadData).
        _lastHeaderType = h.type;
      case Zm.zdata:
        _lastHeaderType = h.type;
        if (_rx != _Rx.waitData && _rx != _Rx.data) {
          _reader.huntHeaders();
          return;
        }
        if (h.position != _rxOffset) {
          _askAgain();
          return;
        }
        _rx = _Rx.data;
      case Zm.zeof:
        if ((_rx == _Rx.data || _rx == _Rx.waitData) && h.position == _rxOffset) {
          unawaited(_fileCame());
        }
      // (A ZEOF at another position is one sent before a ZRPOS was read.)
      case Zm.zfin:
        if (_rx == _Rx.offerPending || _rx == _Rx.closing) return;
        _send(const ZmodemHeader(Zm.zfin));
        _phase = _Phase.finishing;
        _silence?.cancel();
        _overAndOut = 0;
        _finishTimer = Timer(const Duration(seconds: 1), () => _done());
      case Zm.zcommand:
        _abort(ZmodemEnd.commandRefused, 'the host asked this device to run a command');
      case Zm.zabort:
      case Zm.zferr:
      case Zm.zcan:
        _hostEnded('the host sent ${Zm.name(h.type)}');
      case Zm.znak:
        final last = _lastSent;
        if (last != null) _send(last);
      case Zm.zfreecnt:
        _send(ZmodemHeader.at(Zm.zack, 0));
      default:
        break;
    }
  }

  var _lastHeaderType = -1;

  void _downloadData(ZmodemDataEvent e) {
    switch (_lastHeaderType) {
      case Zm.zsinit:
        _lastHeaderType = -1;
        if (e.good) _send(ZmodemHeader.at(Zm.zack, 1));
      case Zm.zfile:
        _lastHeaderType = -1;
        if (!e.good) {
          _send(const ZmodemHeader(Zm.znak));
          return;
        }
        // A ZFILE sent again while the last is answered is the same file.
        if (_rx != _Rx.ready) return;
        if (++_rxOffers > zmodemMostFiles) {
          _abort(ZmodemEnd.tooMany, 'the host offered more files than a transfer brings');
          return;
        }
        // Whatever the host wrote: an offer that cannot be read is skipped,
        // never an error out of the terminal's output.
        ZmodemFileOffer? offer;
        try {
          offer = ZmodemFileOffer.parse(e.data);
        } catch (_) {
          offer = null;
        }
        if (offer == null) {
          _send(const ZmodemHeader(Zm.zskip));
          return;
        }
        unawaited(_offer(offer));
      case Zm.zdata:
        if (_rx != _Rx.data) return;
        if (!e.good) {
          _askAgain();
          return;
        }
        final sink = _sink;
        if (sink == null) return;
        if (e.data.isNotEmpty) {
          if (!sink.add(e.data)) {
            _abort(ZmodemEnd.tooLarge, 'the files passed the limit of a transfer');
            return;
          }
          _rxOffset += e.data.length;
          delegate.fileProgress(_rxOffset);
        }
        if (e.end == Zm.zcrcq || e.end == Zm.zcrcw) _send(ZmodemHeader.at(Zm.zack, _rxOffset));
      default:
        break;
    }
  }

  /// A subpacket was damaged, or a frame began at the wrong place: the host
  /// is asked for the data again from where this device has it.
  void _askAgain() {
    _errors++;
    if (_errors > _errorsMost) {
      _abort(ZmodemEnd.protocol, 'too many damaged packets');
      return;
    }
    _rx = _Rx.waitData;
    _reader.huntHeaders();
    _send(ZmodemHeader.at(Zm.zrpos, _rxOffset));
  }

  Future<void> _offer(ZmodemFileOffer offer) async {
    _rx = _Rx.offerPending;
    final gen = ++_rxGen;
    ZmodemSink? sink;
    try {
      sink = await delegate.offered(offer);
    } catch (e) {
      if (_rxGen == gen && _end == null) _abort(ZmodemEnd.localError, 'the file could not be made: $e');
      return;
    }
    if (_rxGen != gen || _phase != _Phase.running) {
      await sink?.discard();
      return;
    }
    if (sink == null) {
      _rx = _Rx.ready;
      _send(const ZmodemHeader(Zm.zskip));
      return;
    }
    _sink = sink;
    _rxOffset = 0;
    _errors = 0;
    delegate.fileStarted(_rxIndex, offer.name, offer.length);
    _rx = _Rx.waitData;
    _send(ZmodemHeader.at(Zm.zrpos, 0));
  }

  Future<void> _fileCame() async {
    final sink = _sink;
    if (sink == null) return;
    _rx = _Rx.closing;
    final gen = _rxGen;
    try {
      await sink.finish();
    } catch (e) {
      if (_end == null) _abort(ZmodemEnd.localError, 'the file could not be put in place: $e');
      return;
    }
    if (_rxGen != gen || _phase != _Phase.running) return;
    _sink = null;
    _rxIndex++;
    delegate.fileFinished();
    _rx = _Rx.ready;
    _send(_rinit);
  }

  var _overAndOut = 0;

  void _finishingEvent(ZmodemEvent e) {
    if (direction == ZmodemDirection.download) {
      // After the ZFIN: "OO", then the host's program has ended. Anything
      // else is the terminal's.
      if (e is ZmodemTextEvent) {
        // (The reader gives text a piece at a time; an O or two at its
        // start is the protocol's.)
        var k = 0;
        while (k < e.bytes.length && _overAndOut < 2 && e.bytes[k] == 0x4f) {
          k++;
          _overAndOut++;
        }
        if (k < e.bytes.length) {
          _pending.add(Uint8List.sublistView(e.bytes, k));
          _done();
          _reader.stop();
          return;
        }
        if (_overAndOut >= 2) {
          _done();
          _reader.stop();
        }
      } else if (e is ZmodemHeaderEvent && e.header.type == Zm.zfin) {
        // (It asked again: our ZFIN was not read.)
        _send(const ZmodemHeader(Zm.zfin));
      }
      return;
    }
    // Upload: the host's ZFIN closes it; "OO" is ours to send.
    if (e is ZmodemHeaderEvent && e.header.type == Zm.zfin) {
      write(Zm.overAndOut);
      _done();
      _reader.stop();
    } else if (e is ZmodemCancelEvent) {
      _done();
      _reader.stop();
    }
  }

  void _done() {
    if (_end != null) return;
    _finishTimer?.cancel();
    _finishEnd(ZmodemEnd.done, null);
    _over();
  }

  // ── Upload (the host's rz) ─────────────────────────────────────────

  void _uploadEvent(ZmodemEvent e) {
    switch (e) {
      case ZmodemCancelEvent():
        _hostEnded('the host sent the abort sequence');
      case ZmodemTextEvent():
      case ZmodemDataEvent():
        break;
      case ZmodemGarbleEvent(:final what):
        _garbled(what);
      case ZmodemHeaderEvent(:final header):
        _uploadHeader(header);
    }
  }

  void _uploadHeader(ZmodemHeader h) {
    switch (h.type) {
      case Zm.zrinit:
        _noteReceiver(h);
        if (_tx == _Tx.offered) {
          // It did not read the ZFILE: sent again, a few times.
          if (++_zfileTries > 5) {
            _abort(ZmodemEnd.protocol, 'the host did not take the file offer');
          } else {
            _sendZfile();
          }
        } else if (_tx == _Tx.eofSent) {
          _fileSent();
        }
      case Zm.zrpos:
        if (_tx == _Tx.offered || _tx == _Tx.sending || _tx == _Tx.eofSent) {
          if (_tx != _Tx.offered) _errors++;
          if (_errors > _errorsMost) {
            _abort(ZmodemEnd.protocol, 'the host asked for the data again too often');
            return;
          }
          final pos = h.position;
          final source = _sources[_txIndex];
          if (pos < 0 || pos > source.length) {
            _abort(ZmodemEnd.protocol, 'the host asked for a position outside the file');
            return;
          }
          if (_tx == _Tx.offered) delegate.fileStarted(_txIndex, source.name, source.length);
          unawaited(_pump(pos));
        }
      case Zm.zack:
        if (_tx == _Tx.sending) {
          // One for more than was sent is not one: taken, it would end the
          // waiting, and the rest of the file would be read into memory.
          if (h.position <= _sentTo) _acked = math.max(_acked, h.position);
          final w = _ackWaiter;
          _ackWaiter = null;
          w?.complete();
        }
      case Zm.zskip:
        if (_tx == _Tx.offered || _tx == _Tx.sending || _tx == _Tx.eofSent) {
          _txGen++;
          _wakeAck();
          delegate.fileFinished(skippedByHost: true);
          _nextSource();
        }
      case Zm.znak:
        final last = _lastSent;
        if (_tx == _Tx.offered) {
          _sendZfile();
        } else if (last != null) {
          _send(last);
        }
      case Zm.zcrc:
        _abort(ZmodemEnd.protocol, 'the host asked for a check of the file, which is not offered');
      case Zm.zfin:
        // A ZFIN before ours: the host ends it.
        write(Zm.overAndOut);
        _done();
        _reader.stop();
      case Zm.zabort:
      case Zm.zferr:
      case Zm.zcan:
        _hostEnded('the host sent ${Zm.name(h.type)}');
      default:
        break;
    }
  }

  void _offerNext() {
    if (_txIndex >= _sources.length) {
      _tx = _Tx.fin;
      _send(const ZmodemHeader(Zm.zfin));
      _phase = _Phase.finishing;
      _finishTimer = Timer(const Duration(seconds: 5), _done);
      return;
    }
    _zfileTries = 0;
    _errors = 0;
    _acked = 0;
    _tx = _Tx.offered;
    _sendZfile();
  }

  void _sendZfile() {
    final s = _sources[_txIndex];
    var bytesLeft = 0;
    for (var k = _txIndex; k < _sources.length; k++) {
      bytesLeft += _sources[k].length;
    }
    // ZF0 = ZCBIN (1): the bytes as they are.
    const header = ZmodemHeader(Zm.zfile, 0, 0, 0, 1, Zm.zbin);
    _lastSent = header;
    write(header.binary(escapeControls: _escctl));
    write(zmSubpacket(
      zmFileInfo(s.name, s.length,
          modified: s.modified, filesLeft: _sources.length - _txIndex, bytesLeft: bytesLeft),
      Zm.zcrcw,
      escapeControls: _escctl,
    ));
    _touchSilence();
  }

  void _nextSource() {
    unawaited(_sources[_txIndex].close());
    _txIndex++;
    _offerNext();
  }

  void _fileSent() {
    _tx = _Tx.idle;
    delegate.fileFinished();
    _nextSource();
  }

  void _wakeAck() {
    final w = _ackWaiter;
    _ackWaiter = null;
    w?.complete();
  }

  /// Sends the file in front from [from]: a ZDATA header, then subpackets of
  /// 1024 bytes as a stream, asking for a ZACK every [ackEvery] bytes and
  /// waiting where [window] bytes are not acknowledged yet. A host that
  /// takes no stream (its buffer is not 0) gets frames of its buffer's
  /// length, each acknowledged before the next. A ZRPOS while it runs starts
  /// it again from there (a new generation).
  Future<void> _pump(int from) async {
    final gen = ++_txGen;
    _wakeAck();
    final source = _sources[_txIndex];
    _tx = _Tx.sending;
    var offset = from;
    _acked = from;
    _sentTo = from;
    var askedAt = from;
    final framed = _rxBuffer > 0 || (_rxFlags & Zm.canfdx) == 0;
    final frameLength = _rxBuffer > 0 ? math.max(_rxBuffer, 1024) : 32 * 1024;
    var frameStart = offset;
    _sendData(ZmodemHeader.at(Zm.zdata, offset, format: Zm.zbin));
    const block = 64 * 1024;
    try {
      while (true) {
        if (gen != _txGen || _end != null) return;
        final Uint8List chunk = offset < source.length
            ? await source.read(offset, math.min(block, source.length - offset))
            : Uint8List(0);
        if (gen != _txGen || _end != null) return;
        if (offset < source.length && chunk.isEmpty) {
          throw StateError('the file ended before its length');
        }
        var k = 0;
        do {
          final n = math.min(1024, chunk.length - k);
          final piece = Uint8List.sublistView(chunk, k, k + n);
          k += n;
          offset += n;
          _sentTo = offset;
          final last = offset >= source.length;
          int end;
          if (last) {
            end = Zm.zcrce;
          } else if (framed && offset - frameStart >= frameLength) {
            end = Zm.zcrcw;
          } else if (!framed && offset - askedAt >= ackEvery) {
            end = Zm.zcrcq;
            askedAt = offset;
          } else {
            end = Zm.zcrcg;
          }
          write(zmSubpacket(piece, end, escapeControls: _escctl));
          _touchSilence();
          delegate.fileProgress(offset);
          if (last) {
            _tx = _Tx.eofSent;
            _sendData(ZmodemHeader.at(Zm.zeof, offset, format: Zm.zbin));
            return;
          }
          if (end == Zm.zcrcw) {
            // Wait for its ZACK, then a new frame.
            while (_acked < offset) {
              await _waitAck();
              if (gen != _txGen || _end != null) return;
            }
            frameStart = offset;
            _sendData(ZmodemHeader.at(Zm.zdata, offset, format: Zm.zbin));
          } else {
            while (offset - _acked > window) {
              await _waitAck();
              if (gen != _txGen || _end != null) return;
            }
          }
        } while (k < chunk.length);
      }
    } catch (e) {
      if (gen == _txGen && _end == null) _abort(ZmodemEnd.localError, 'the file could not be read: $e');
    }
  }

  Future<void> _waitAck() {
    final w = _ackWaiter ??= Completer<void>();
    return w.future;
  }

  void _sendData(ZmodemHeader h) {
    _lastSent = h;
    write(h.binary(escapeControls: _escctl));
  }

  // ── Ending ─────────────────────────────────────────────────────────

  void _send(ZmodemHeader h) {
    _lastSent = h;
    write(h.hex());
  }

  void _touchSilence() {
    if (_phase != _Phase.running && _phase != _Phase.finishing) return;
    _silence?.cancel();
    _silence = Timer(silenceLimit, () {
      if (_end == null && _phase == _Phase.running) _abort(ZmodemEnd.hostSilent, 'the host stopped answering');
    });
  }

  void _garbled(String what) {
    _errors++;
    if (_errors > _errorsMost) {
      _abort(ZmodemEnd.protocol, 'what the host sent did not follow the protocol: $what');
    } else if (direction == ZmodemDirection.download && (_rx == _Rx.data || _rx == _Rx.waitData)) {
      _askAgain();
    }
  }

  /// The host's program ended it: nothing is sent back.
  void _hostEnded(String detail) {
    if (_end != null) return;
    _finishEnd(ZmodemEnd.hostCancelled, detail);
    _drain();
  }

  /// Ends it here: the host's program is sent the abort sequence, and what
  /// it still sends is taken until it has stopped.
  void _abort(ZmodemEnd end, String detail) {
    if (_end != null) return;
    write(Zm.abortSequence);
    _finishEnd(end, detail);
    _drain();
  }

  void _finishEnd(ZmodemEnd end, String? detail) {
    if (_end != null) return;
    _end = end;
    _quiet?.cancel();
    _silence?.cancel();
    _finishTimer?.cancel();
    _txGen++;
    _rxGen++;
    _wakeAck();
    final sink = _sink;
    _sink = null;
    if (sink != null && end != ZmodemEnd.done) unawaited(sink.discard());
    for (var k = _txIndex; k < _sources.length; k++) {
      unawaited(_sources[k].close());
    }
    _txIndex = _sources.length;
    delegate.ended(end, detail: detail);
  }

  /// After a stop the host may still send what was on the way (data of a
  /// file, its own abort): taken until it has been quiet for half a second
  /// (five seconds at most). What follows the last of the protocol's bytes
  /// in it (the shell's prompt) is shown, where it reads as text.
  void _drain() {
    _phase = _Phase.draining;
    _tail
      ..clear()
      ..addAll(_pending.takeBytes());
    _drainIdle = Timer(const Duration(milliseconds: 500), _drained);
    _drainCap = Timer(const Duration(seconds: 5), _drained);
  }

  void _drainBytes(Uint8List data) {
    _tail.addAll(data);
    if (_tail.length > _tailMost) _tail.removeRange(0, _tail.length - _tailMost);
    _drainIdle?.cancel();
    _drainIdle = Timer(const Duration(milliseconds: 500), _drained);
  }

  void _drained() {
    if (_phase != _Phase.draining) return;
    _drainIdle?.cancel();
    _drainCap?.cancel();
    final shown = zmodemTextAfterStop(_tail);
    _tail.clear();
    _phase = _Phase.over;
    onOver(shown);
  }

  void _over() {
    _drainIdle?.cancel();
    if (_phase == _Phase.draining) {
      // (The connection ended while it drained.)
      _drained();
      return;
    }
    _quiet?.cancel();
    _silence?.cancel();
    _finishTimer?.cancel();
    _drainIdle?.cancel();
    _drainCap?.cancel();
    if (_phase == _Phase.over) return;
    _phase = _Phase.over;
    // (What follows in the piece being read is the terminal's.)
    _reader.stop();
    onOver(_pending.takeBytes());
  }
}

/// What of [tail] (what the host sent after a transfer was stopped) the
/// terminal shows: the text it ends with (what the program printed as it
/// ended, the shell's prompt). That is the longest end of it that reads as
/// text: UTF-8, and no control character but those of a prompt (CR, LF,
/// tab, escape, bell). A program stopped in the middle of a file ends its
/// bytes anywhere, and what the shell prints next follows on the same line,
/// so a character or two of the file's last bytes may stand before it;
/// nothing of the rest is drawn as garbage.
Uint8List zmodemTextAfterStop(List<int> tail) {
  bool allowed(int b) =>
      (b >= 0x20 && b != 0x7f) || b == 0x0d || b == 0x0a || b == 0x09 || b == 0x1b || b == 0x07;
  var from = tail.length;
  while (from > 0 && allowed(tail[from - 1])) {
    from--;
  }
  // From the first place that is whole UTF-8 to the end (a few bytes on at
  // most: a character is four at the longest).
  for (var s = from; s < tail.length && s <= from + 8; s++) {
    final b = tail[s];
    if (b >= 0x80 && b < 0xc0) continue; // the middle of a character
    final shown = Uint8List.fromList(tail.sublist(s));
    try {
      utf8.decode(shown);
      return shown;
    } on FormatException {
      continue;
    }
  }
  return Uint8List(0);
}
