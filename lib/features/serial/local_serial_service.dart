import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:zest_native/serial.dart' as native_serial;
import 'package:zestssh/features/serial/serial_config.dart';
import 'package:zestssh/services/ssh_service.dart';
import 'package:zestssh/utils/type_name.dart';
import 'package:zestssh/utils/windows_programs.dart';

/// Error thrown when opening or operating a local serial port fails.
class SerialPortException implements Exception, HasTypeName {
  const SerialPortException(this.code, this.message, {this.hint, this.port = ''});

  /// The port it is about, where that is known (what a person is told).
  final String port;

  /// What kind it is (rust/src/serial/mod.rs `SerialError`): `bad_config`,
  /// `bad_settings`, `not_found`, `busy`, `permission_denied`, `unplugged`,
  /// `io_error`, `unsupported`.
  final String code;
  final String message;
  final String? hint;

  @override
  String get typeName => 'SerialPortException';

  @override
  String toString() => hint == null ? 'SerialPortException($code): $message' : 'SerialPortException($code): $message ($hint)';
}

/// What a [SerialShellService] says of a port that ended by itself, as
/// [ShellEndReason.endReason]: read back by [serialEndCode].
const _serialEnded = 'The serial port ended (';

/// The [SerialPortException.code] a session's port ended with, where
/// [endReason] is a serial port's; null for any other.
String? serialEndCode(String? endReason) {
  if (endReason == null || !endReason.startsWith(_serialEnded)) return null;
  final end = endReason.indexOf(')', _serialEnded.length);
  return end < 0 ? null : endReason.substring(_serialEnded.length, end);
}

/// Low-level open serial port handle.
abstract interface class SerialPortHandle {
  Stream<Uint8List> get incoming;
  bool get isOpen;

  /// Queues [data] and returns at once: a slow device takes it as it can.
  /// All of it or none: see [refused].
  void writeBytes(Uint8List data);

  /// Says that a write was not taken, for far too much waits already: it is
  /// dropped, and so is what follows it until what waits has gone out (the
  /// device never gets the end of a paste without its middle).
  Stream<void> get refused;

  /// True when what was written is not going out (flow control, a device
  /// that is off), false when it goes out again. What waits is not lost.
  Stream<bool> get stalled;

  /// Completes once the port is closed: with why where it ended by itself
  /// (unplugged), with null where [close] closed it.
  Future<SerialPortException?> get ended;

  /// Closes the port; completes when the system has it back, so it can be
  /// opened again at once.
  Future<void> close();
}

/// Platform transport for discovering and opening serial ports (native FFI or test loopback).
abstract interface class SerialTransport {
  SerialPlatformStatus platformStatus();
  Future<List<SerialPortInfo>> listPorts();
  Future<SerialPortHandle> open(SerialPortConfig config);
}

/// Evaluates whether local serial ports are available on this platform/build, handling
/// Mac App Store sandbox graceful degradation and Linux `dialout` guidance.
SerialPlatformStatus detectSerialPlatformStatus({
  bool? isWindowsOverride,
  bool? isMacOsOverride,
  bool? isLinuxOverride,
  Map<String, String>? envOverride,
}) {
  final isWin = isWindowsOverride ?? Platform.isWindows;
  final isMac = isMacOsOverride ?? Platform.isMacOS;
  final isLin = isLinuxOverride ?? Platform.isLinux;
  final env = envOverride ?? Platform.environment;

  if (isMac) {
    final sandboxed = (env['APP_SANDBOX_CONTAINER_ID'] ?? '').isNotEmpty;
    if (sandboxed) {
      return const SerialPlatformStatus(
        supported: false,
        isMacAppStoreSandbox: true,
        reason: 'Local serial ports are unavailable in the Mac App Store sandboxed build. '
            'Use the direct-download macOS build from zestssh.com for USB serial console access.',
      );
    }
    return const SerialPlatformStatus(supported: true);
  }
  if (isWin) {
    return const SerialPlatformStatus(supported: true);
  }
  if (isLin) {
    return const SerialPlatformStatus(
      supported: true,
      linuxPermissionHint: r'If permission is denied opening /dev/ttyUSB* or /dev/ttyACM*, add your user to the '
          r'dialout group (sudo usermod -aG dialout $USER) and sign back in.',
    );
  }
  return const SerialPlatformStatus(
    supported: false,
    reason: 'Local serial console is available on Windows, macOS (direct build), and Linux desktop.',
  );
}

/// Natural numeric comparator so COM2 sorts before COM10 and ttyUSB2 before ttyUSB10.
int compareSerialPortNames(String a, String b) {
  final ma = RegExp(r'^(.*?)(\d+)$').firstMatch(a);
  final mb = RegExp(r'^(.*?)(\d+)$').firstMatch(b);
  if (ma != null && mb != null) {
    final pCmp = ma.group(1)!.toLowerCase().compareTo(mb.group(1)!.toLowerCase());
    if (pCmp != 0) return pCmp;
    final na = int.tryParse(ma.group(2)!) ?? 0;
    final nb = int.tryParse(mb.group(2)!) ?? 0;
    if (na != nb) return na.compareTo(nb);
  }
  return a.toLowerCase().compareTo(b.toLowerCase());
}

/// Real OS-backed serial transport calling the Rust Win32 / POSIX termios backend in `zest_native`.
class NativeSerialTransport implements SerialTransport {
  NativeSerialTransport({this.statusOverride});

  final SerialPlatformStatus? statusOverride;

  /// The ports being closed, each until the system has it back.
  static final _closing = <String, Future<void>>{};

  static String _portKey(String portName) => portName.trim().toLowerCase();

  @override
  SerialPlatformStatus platformStatus() => statusOverride ?? detectSerialPlatformStatus();

  @override
  Future<List<SerialPortInfo>> listPorts() async {
    final st = platformStatus();
    if (!st.supported) return const [];
    try {
      // (In the order the native side gives: USB adapters first.)
      final names = native_serial.zestSerialListPorts();
      return [for (final n in names) SerialPortInfo(portName: n, description: n)];
    } catch (_) {
      return OsSerialPortDiscovery.listPorts();
    }
  }

  @override
  Future<SerialPortHandle> open(SerialPortConfig config) async {
    final st = platformStatus();
    if (!st.supported) {
      throw SerialPortException('unsupported', st.reason ?? 'Serial ports are unavailable on this platform.');
    }
    final err = config.validate();
    if (err != null) throw SerialPortException('bad_config', err);

    // A session that takes another's place (Reconnect) opens the port the
    // other is still letting go of.
    await _closing[_portKey(config.portName)];
    final handle = _NativeSerialHandle(config, linuxHint: Platform.isLinux ? st.linuxPermissionHint : null);
    await handle.opened;
    return handle;
  }
}

/// A port open on a native thread of its own (rust/src/serial): what it
/// reads and how its writes go come as events, and nothing here waits.
class _NativeSerialHandle implements SerialPortHandle {
  _NativeSerialHandle(SerialPortConfig config, {this.linuxHint}) : port = config.portName.trim() {
    _handle = native_serial.zestSerialStart(
      jsonEncode({
        'port_name': config.portName.trim(),
        'baud_rate': config.baudRate,
        'data_bits': config.dataBits,
        'parity': config.parity.wireCode,
        'stop_bits': config.stopBits.wireCode,
        'flow_control': config.flowControl.wireCode,
      }),
      _event,
    );
    if (_handle == 0) _closed(const SerialPortException('io_error', 'No thread could be started for the serial port.'));
  }

  final String port;
  final String? linuxHint;
  late final int _handle;
  final _incoming = StreamController<Uint8List>.broadcast();
  final _stalled = StreamController<bool>.broadcast();
  final _refused = StreamController<void>.broadcast();
  final _opened = Completer<void>();
  final _ended = Completer<SerialPortException?>();
  var _closing = false;

  /// Completes when the port is open, or fails with why it is not.
  Future<void> get opened => _opened.future;

  void _event(int kind, Uint8List? data) {
    switch (kind) {
      case native_serial.SerialEventKind.opened:
        if (!_opened.isCompleted) _opened.complete();
      case native_serial.SerialEventKind.data:
        if (data != null && !_incoming.isClosed) _incoming.add(data);
      case native_serial.SerialEventKind.writeStalled:
        if (!_stalled.isClosed) _stalled.add(true);
      case native_serial.SerialEventKind.writeResumed:
        if (!_stalled.isClosed) _stalled.add(false);
      case native_serial.SerialEventKind.closed:
        _closed(_whyClosed(data));
    }
  }

  SerialPortException _whyClosed(Uint8List? data) {
    var kind = 'io_error';
    var message = 'The serial port closed.';
    try {
      final said = jsonDecode(utf8.decode(data ?? const [], allowMalformed: true));
      if (said is Map) {
        kind = '${said['kind'] ?? kind}';
        message = '${said['message'] ?? message}';
      }
    } on FormatException {
      // Said as it stands above.
    }
    return SerialPortException(kind, message, port: port, hint: kind == 'permission_denied' ? linuxHint : null);
  }

  void _closed(SerialPortException why) {
    if (_ended.isCompleted) return;
    if (!_opened.isCompleted) _opened.completeError(why);
    _ended.complete(_closing ? null : why);
    unawaited(_incoming.close());
    unawaited(_stalled.close());
    unawaited(_refused.close());
  }

  @override
  Stream<Uint8List> get incoming => _incoming.stream;

  @override
  Stream<bool> get stalled => _stalled.stream;

  @override
  Stream<void> get refused => _refused.stream;

  @override
  Future<SerialPortException?> get ended => _ended.future;

  @override
  bool get isOpen => _opened.isCompleted && !_ended.isCompleted && !_closing;

  @override
  void writeBytes(Uint8List data) {
    if (!isOpen || data.isEmpty) return;
    if (!native_serial.zestSerialWrite(_handle, data) && !_refused.isClosed) _refused.add(null);
  }

  @override
  Future<void> close() {
    if (_ended.isCompleted) return Future.value();
    if (!_closing) {
      _closing = true;
      native_serial.zestSerialClose(_handle);
    }
    // (The system can keep a driver's port for a moment. No longer than
    // this: a session that ends does not wait on a broken adapter.)
    final key = NativeSerialTransport._portKey(port);
    late final Future<void> closed;
    closed = _ended.future.timeout(const Duration(seconds: 2), onTimeout: () => null).then((_) {
      if (identical(NativeSerialTransport._closing[key], closed)) NativeSerialTransport._closing.remove(key);
    });
    return NativeSerialTransport._closing[key] = closed;
  }
}

/// Default OS serial port enumerator (read-only fallback when native FFI discovery is unavailable).
class OsSerialPortDiscovery {
  /// What macOS lists that is no adapter.
  static final _macNoAdapter = RegExp(r'^cu\.(?:Bluetooth|debug-console|wlan-debug)');

  static Future<List<SerialPortInfo>> listPorts() async {
    final status = detectSerialPlatformStatus();
    if (!status.supported) return const [];

    if (Platform.isWindows) {
      // Probe standard COM ports via registry query (read-only) without opening devices.
      try {
        final res = await Process.run(windowsSystemProgram('reg.exe'), ['query', r'HKLM\HARDWARE\DEVICEMAP\SERIALCOMM']);
        if (res.exitCode == 0) {
          final ports = <SerialPortInfo>[];
          final regex = RegExp(r'^\s*(\S+)\s+REG_SZ\s+(COM\d+)\s*$', multiLine: true, caseSensitive: false);
          for (final m in regex.allMatches('${res.stdout}')) {
            ports.add(SerialPortInfo(portName: m.group(2)!.toUpperCase(), description: m.group(1)!));
          }
          ports.sort((a, b) => compareSerialPortNames(a.portName, b.portName));
          return ports;
        }
      } catch (_) {}
      return const [];
    }

    if (Platform.isMacOS || Platform.isLinux) {
      final dev = Directory('/dev');
      if (!dev.existsSync()) return const [];
      final out = <SerialPortInfo>[];
      final pattern = Platform.isMacOS
          ? RegExp(r'^cu\..+$')
          : RegExp(r'^tty(?:USB|ACM|AMA|XRUSB|S)\d+$');
      for (final entity in dev.listSync(followLinks: false)) {
        final name = entity.path.split('/').last;
        if (pattern.hasMatch(name) && !(Platform.isMacOS && _macNoAdapter.hasMatch(name))) {
          out.add(SerialPortInfo(portName: entity.path, description: name));
        }
      }
      // A board's own ports last: most have nothing behind them.
      int builtIn(SerialPortInfo p) => p.portName.contains('/ttyS') ? 1 : 0;
      out.sort((a, b) {
        final byKind = builtIn(a).compareTo(builtIn(b));
        return byKind != 0 ? byKind : compareSerialPortNames(a.portName, b.portName);
      });
      return out;
    }

    return const [];
  }
}

/// Deterministic in-memory loopback serial transport for testing UART config validation,
/// streaming, disconnect handling, and running SecureCRT `crt.*` scripts over serial (A10).
class LoopbackSerialTransport implements SerialTransport {
  LoopbackSerialTransport({
    this.ports = const [SerialPortInfo(portName: 'COM3', description: 'USB-Serial Loopback')],
    this.status = const SerialPlatformStatus(supported: true),
    this.onOpenHandler,
    this.refuseWith,
  });

  final List<SerialPortInfo> ports;
  final SerialPlatformStatus status;

  /// Optional custom responder (e.g. simulating a switch console over serial); when null, echoes
  /// written bytes directly back to [incoming] (hardware loopback).
  final void Function(Uint8List written, void Function(Uint8List reply) emit)? onOpenHandler;

  /// What opening a port fails with, while set.
  SerialPortException? refuseWith;

  SerialPortConfig? lastOpenedConfig;

  /// How often a port was opened, and the one opened last.
  int opens = 0;
  LoopbackSerialHandle? lastHandle;

  @override
  SerialPlatformStatus platformStatus() => status;

  @override
  Future<List<SerialPortInfo>> listPorts() async => status.supported ? ports : const [];

  @override
  Future<SerialPortHandle> open(SerialPortConfig config) async {
    if (!status.supported) {
      throw SerialPortException('unsupported', status.reason ?? 'Serial ports are unavailable on this platform.');
    }
    final err = config.validate();
    if (err != null) throw SerialPortException('bad_config', err);
    if (refuseWith case final why?) throw why;
    lastOpenedConfig = config;
    opens++;
    return lastHandle = LoopbackSerialHandle(onWrite: onOpenHandler);
  }
}

/// The port of a [LoopbackSerialTransport].
class LoopbackSerialHandle implements SerialPortHandle {
  LoopbackSerialHandle({this.onWrite});

  final void Function(Uint8List written, void Function(Uint8List reply) emit)? onWrite;
  final _incoming = StreamController<Uint8List>.broadcast();
  final _stalled = StreamController<bool>.broadcast();
  final _refused = StreamController<void>.broadcast();
  final _ended = Completer<SerialPortException?>();
  var _open = true;

  /// While set, no write is taken ([refused]).
  var full = false;

  /// All that was written to it.
  final written = <int>[];

  /// The device goes away, as an adapter that is unplugged does.
  void unplug() => _end(const SerialPortException('unplugged', 'The serial adapter was unplugged.'));

  /// The device sends [data] of its own accord.
  void receive(Uint8List data) => _incoming.add(data);

  /// Whether the device takes what is written.
  void sayStalled(bool stalled) => _stalled.add(stalled);

  void _end(SerialPortException? why) {
    if (!_open) return;
    _open = false;
    _ended.complete(why);
    unawaited(_incoming.close());
    unawaited(_stalled.close());
    unawaited(_refused.close());
  }

  @override
  Stream<Uint8List> get incoming => _incoming.stream;

  @override
  Stream<bool> get stalled => _stalled.stream;

  @override
  Stream<void> get refused => _refused.stream;

  @override
  Future<SerialPortException?> get ended => _ended.future;

  @override
  bool get isOpen => _open;

  @override
  void writeBytes(Uint8List data) {
    if (!_open) return;
    if (full) return _refused.add(null);
    written.addAll(data);
    if (onWrite != null) {
      onWrite!(data, (reply) {
        if (_open && !_incoming.isClosed) _incoming.add(reply);
      });
    } else {
      // Pure wire loopback: echo bytes right back.
      if (!_incoming.isClosed) _incoming.add(Uint8List.fromList(data));
    }
  }

  @override
  Future<void> close() async => _end(null);
}

/// Adapts a local serial port connection to ZestSSH's [ShellService] interface so serial consoles
/// automatically inherit ZestSSH's terminal view, session logging, button bars, and `crt.*` / `zest.*`
/// scripting with zero duplicated plumbing.
class SerialShellService implements ShellService, ShellEndReason {
  SerialShellService({
    required this.config,
    required this.transport,
  });

  final SerialPortConfig config;
  final SerialTransport transport;

  late final _stdout = StreamController<Uint8List>.broadcast(onListen: _giveEarly);
  final _state = StreamController<bool>.broadcast();
  final _endReason = Completer<String?>();

  /// What the device sent before anybody listened: a board's first lines
  /// come the moment its port opens. The newest [_earlyMost] bytes of it, and
  /// none once somebody has listened: what comes while nobody does later is
  /// passed over, as in every other kind of session.
  final _early = <Uint8List>[];
  static const _earlyMost = 1 << 20;
  var _earlyBytes = 0;
  var _heard = false;
  SerialPortHandle? _handle;
  StreamSubscription<Uint8List>? _sub;
  var _connected = false;
  var _exitedCleanly = false;

  /// Whether what is written goes out ([SerialPortHandle.stalled]).
  Stream<bool> get stalled => _handle?.stalled ?? const Stream.empty();

  /// Says that something written was dropped ([SerialPortHandle.refused]).
  Stream<void> get refused => _handle?.refused ?? const Stream.empty();

  @override
  Future<String?> get endReason => _endReason.future;

  void _giveEarly() {
    if (_heard) return;
    _heard = true;
    scheduleMicrotask(() {
      final waiting = List.of(_early);
      _early.clear();
      for (final chunk in waiting) {
        if (!_stdout.isClosed) _stdout.add(chunk);
      }
    });
  }

  void _keepEarly(Uint8List chunk) {
    final kept = chunk.length > _earlyMost ? chunk.sublist(chunk.length - _earlyMost) : chunk;
    _early.add(kept);
    _earlyBytes += kept.length;
    while (_earlyBytes > _earlyMost && _early.length > 1) {
      _earlyBytes -= _early.removeAt(0).length;
    }
  }

  @override
  Future<void> connect() async {
    final err = config.validate();
    if (err != null) throw SerialPortException('bad_config', err, port: config.portName);
    final SerialPortHandle handle;
    try {
      handle = await transport.open(config);
    } on SerialPortException catch (e) {
      throw e.port.isNotEmpty ? e : SerialPortException(e.code, e.message, hint: e.hint, port: config.portName);
    }
    if (_exitedCleanly) {
      // Ended while the port was opening.
      await handle.close();
      return;
    }
    _handle = handle;
    _connected = true;
    _state.add(true);
    _sub = handle.incoming.listen((chunk) {
      if (_stdout.isClosed) return;
      // (Heard, with some of it left: about to be given, and this after it.)
      if (_heard && _early.isEmpty) {
        _stdout.add(chunk);
      } else {
        _keepEarly(chunk);
      }
    });
    unawaited(handle.ended.then((why) {
      if (!_endReason.isCompleted) {
        _endReason.complete(why == null ? null : '$_serialEnded${why.code}): ${why.message}');
      }
      if (!_connected) return;
      _connected = false;
      _state.add(false);
      if (!_stdout.isClosed) unawaited(_stdout.close());
    }));
  }

  @override
  Future<void> disconnect() async {
    _exitedCleanly = true;
    if (_connected) {
      _connected = false;
      _state.add(false);
    }
    if (!_endReason.isCompleted) _endReason.complete(null);
    final handle = _handle;
    _handle = null;
    // (Asked for before anything is waited for: a session that takes this
    // one's place opens the same port.)
    final closed = handle?.close();
    await _sub?.cancel();
    _sub = null;
    await closed;
    if (!_stdout.isClosed) unawaited(_stdout.close());
  }

  @override
  Stream<Uint8List> get stdout => _stdout.stream;

  @override
  Stream<Uint8List> get stderr => const Stream.empty();

  @override
  void write(Uint8List data) => _handle?.writeBytes(data);

  @override
  void resize(int width, int height) {
    // UART serial lines do not carry an out-of-band window size packet.
  }

  @override
  bool get isConnected => _connected && (_handle?.isOpen ?? false);

  @override
  Stream<bool> get connectionState => _state.stream;

  @override
  bool get exitedCleanly => _exitedCleanly;

  @override
  bool get isEncryptedSsh => false;
}
