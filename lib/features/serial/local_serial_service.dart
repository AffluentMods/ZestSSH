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
  const SerialPortException(this.code, this.message, {this.hint});

  final String code;
  final String message;
  final String? hint;

  @override
  String get typeName => 'SerialPortException';

  @override
  String toString() => hint == null ? 'SerialPortException($code): $message' : 'SerialPortException($code): $message ($hint)';
}

/// Low-level open serial port handle.
abstract interface class SerialPortHandle {
  Stream<Uint8List> get incoming;
  bool get isOpen;
  void writeBytes(Uint8List data);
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

  @override
  SerialPlatformStatus platformStatus() => statusOverride ?? detectSerialPlatformStatus();

  @override
  Future<List<SerialPortInfo>> listPorts() async {
    final st = platformStatus();
    if (!st.supported) return const [];
    try {
      final names = native_serial.zestSerialListPorts()..sort(compareSerialPortNames);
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

    final req = jsonEncode({
      'port_name': config.portName.trim(),
      'baud_rate': config.baudRate,
      'data_bits': config.dataBits,
      'parity': config.parity.index,
      'stop_bits': config.stopBits.index,
      'flow_control': config.flowControl.index,
    });
    final res = native_serial.zestSerialOpenJson(req);
    final errMap = res['error'];
    if (errMap is Map<String, Object?>) {
      final kind = '${errMap['kind'] ?? 'io_error'}';
      final msg = '${errMap['message'] ?? 'Failed to open serial port.'}';
      final hint = (kind == 'permission_denied' && Platform.isLinux) ? st.linuxPermissionHint : null;
      throw SerialPortException(kind, msg, hint: hint);
    }
    final handle = (res['handle'] as num?)?.toInt() ?? 0;
    if (handle <= 0) {
      throw const SerialPortException('io_error', 'Native serial driver returned an invalid handle.');
    }
    return _NativeSerialHandle(handle);
  }
}

class _NativeSerialHandle implements SerialPortHandle {
  _NativeSerialHandle(this._handle) {
    _pollTimer = Timer.periodic(const Duration(milliseconds: 25), (_) {
      if (!_open) return;
      final bytes = native_serial.zestSerialRead(_handle, maxBytes: 4096);
      if (bytes == null) {
        unawaited(close());
        return;
      }
      if (bytes.isNotEmpty && !_incoming.isClosed) {
        _incoming.add(bytes);
      }
    });
  }

  final int _handle;
  final _incoming = StreamController<Uint8List>.broadcast();
  Timer? _pollTimer;
  var _open = true;

  @override
  Stream<Uint8List> get incoming => _incoming.stream;

  @override
  bool get isOpen => _open;

  @override
  void writeBytes(Uint8List data) {
    if (!_open || data.isEmpty) return;
    final n = native_serial.zestSerialWrite(_handle, data);
    if (n < 0) {
      unawaited(close());
    }
  }

  @override
  Future<void> close() async {
    if (!_open) return;
    _open = false;
    _pollTimer?.cancel();
    _pollTimer = null;
    native_serial.zestSerialClose(_handle);
    if (!_incoming.isClosed) {
      await _incoming.close();
    }
  }
}

/// Default OS serial port enumerator (read-only fallback when native FFI discovery is unavailable).
class OsSerialPortDiscovery {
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
          : RegExp(r'^(?:ttyUSB\d+|ttyACM\d+|ttyS\d+)$');
      for (final entity in dev.listSync(followLinks: false)) {
        final name = entity.path.split('/').last;
        if (pattern.hasMatch(name)) {
          out.add(SerialPortInfo(portName: entity.path, description: name));
        }
      }
      out.sort((a, b) => compareSerialPortNames(a.portName, b.portName));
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
  });

  final List<SerialPortInfo> ports;
  final SerialPlatformStatus status;

  /// Optional custom responder (e.g. simulating a switch console over serial); when null, echoes
  /// written bytes directly back to [incoming] (hardware loopback).
  final void Function(Uint8List written, void Function(Uint8List reply) emit)? onOpenHandler;

  SerialPortConfig? lastOpenedConfig;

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
    lastOpenedConfig = config;
    return _LoopbackSerialHandle(onWrite: onOpenHandler);
  }
}

class _LoopbackSerialHandle implements SerialPortHandle {
  _LoopbackSerialHandle({this.onWrite});

  final void Function(Uint8List written, void Function(Uint8List reply) emit)? onWrite;
  final _incoming = StreamController<Uint8List>.broadcast();
  var _open = true;

  @override
  Stream<Uint8List> get incoming => _incoming.stream;

  @override
  bool get isOpen => _open;

  @override
  void writeBytes(Uint8List data) {
    if (!_open) return;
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
  Future<void> close() async {
    if (!_open) return;
    _open = false;
    if (!_incoming.isClosed) await _incoming.close();
  }
}

/// Adapts a local serial port connection to ZestSSH's [ShellService] interface so serial consoles
/// automatically inherit ZestSSH's terminal view, session logging, button bars, and `crt.*` / `zest.*`
/// scripting with zero duplicated plumbing.
class SerialShellService implements ShellService {
  SerialShellService({
    required this.config,
    required this.transport,
  });

  final SerialPortConfig config;
  final SerialTransport transport;

  final _stdout = StreamController<Uint8List>.broadcast();
  final _state = StreamController<bool>.broadcast();
  SerialPortHandle? _handle;
  StreamSubscription<Uint8List>? _sub;
  var _connected = false;
  var _exitedCleanly = false;

  @override
  Future<void> connect() async {
    final err = config.validate();
    if (err != null) throw SerialPortException('bad_config', err);
    final handle = await transport.open(config);
    _handle = handle;
    _connected = true;
    _exitedCleanly = false;
    _state.add(true);
    _sub = handle.incoming.listen(
      (chunk) {
        if (!_stdout.isClosed) _stdout.add(chunk);
      },
      onDone: () {
        _connected = false;
        _state.add(false);
        if (!_stdout.isClosed) _stdout.close();
      },
      onError: (_) {
        _connected = false;
        _state.add(false);
        if (!_stdout.isClosed) _stdout.close();
      },
    );
  }

  @override
  Future<void> disconnect() async {
    _exitedCleanly = true;
    _connected = false;
    _state.add(false);
    await _sub?.cancel();
    _sub = null;
    await _handle?.close();
    _handle = null;
    if (!_stdout.isClosed) await _stdout.close();
  }

  @override
  Stream<Uint8List> get stdout => _stdout.stream;

  @override
  Stream<Uint8List> get stderr => const Stream.empty();

  @override
  void write(Uint8List data) {
    final h = _handle;
    if (h == null || !h.isOpen) return;
    h.writeBytes(data);
  }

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
