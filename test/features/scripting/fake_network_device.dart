import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:zestssh/services/ssh_service.dart';

/// Scenario modes for [FakeNetworkDevice], covering normal and bad-path network-device behavior
/// for testing SecureCRT scripts, blocking waits, Python, JScript, and converted VBScript runs
/// (6.0 plan item A7).
enum FakeDeviceScenario {
  /// Standard Cisco IOS-like CLI: user prompt (>), enable -> password -> privileged prompt (#),
  /// "show version" / "show running-config" / "configure terminal" / "exit".
  normalRouter,

  /// Never prints anything after connecting (for timeout and Stop responsiveness tests).
  silent,

  /// Prints a different prompt ("unexpected-banner%% ") instead of expected ">" or "#".
  wrongPrompt,

  /// Drops the connection mid-output after receiving the first command.
  disconnectMidWait,

  /// Pages long output with "--More--" until space is sent, then returns to prompt.
  pagedMore,

  /// Splits every prompt and response across arbitrary 1-3 byte chunks with tiny async gaps.
  packetSplit,

  /// Wraps output in heavy ANSI CSI/OSC color and cursor-movement escape codes.
  ansiHeavy,
}

/// A deterministic fake network device implementing [ShellService] with byte-for-byte transcript
/// recording so tests can verify normal flows, bad paths, and replay equivalence (A7, A13).
class FakeNetworkDevice implements ShellService {
  FakeNetworkDevice({
    this.hostname = 'core-sw-01',
    this.enablePassword = 'enable-secret-demo',
    this.scenario = FakeDeviceScenario.normalRouter,
    this.initialBanner = 'Welcome to core-sw-01\r\n',
    this.chunkDelay = Duration.zero,
    this.customResponses = const {},
  });

  final String hostname;
  final String enablePassword;
  final FakeDeviceScenario scenario;
  final String initialBanner;
  final Duration chunkDelay;
  final Map<String, String> customResponses;

  final _out = StreamController<Uint8List>.broadcast();
  final _state = StreamController<bool>.broadcast();

  /// Every exact string written by the script/host to this device, in order.
  final sentLog = <String>[];

  /// Every parsed line received by the device (split on CR/LF).
  final commandLog = <String>[];

  /// Every string emitted by the device to stdout.
  final emittedLog = <String>[];

  var _connected = false;
  var _disconnected = false;
  var _inEnable = false;
  var _awaitingEnablePassword = false;
  var _inConfig = false;
  var _inPaging = false;
  var _lineBuf = '';
  final _pendingPages = <String>[];

  /// Something listens to what it prints.
  bool get listened => _out.hasListener;

  String get currentPrompt {
    if (scenario == FakeDeviceScenario.wrongPrompt) {
      return 'unexpected-banner%% ';
    }
    if (_inConfig) return '$hostname(config)#';
    if (_inEnable) return '$hostname#';
    return '$hostname>';
  }

  @override
  Future<void> connect() async {
    _connected = true;
    _disconnected = false;
    _state.add(true);
    if (scenario == FakeDeviceScenario.silent) return;
    await _emit('$initialBanner$currentPrompt');
  }

  /// Emits text directly (e.g. for custom test scripts pushing asynchronous output).
  Future<void> pushOutput(String text) => _emit(text);

  /// Forces an abrupt mid-session disconnect (as if the TCP link dropped).
  Future<void> dropConnection() async {
    if (_disconnected) return;
    _disconnected = true;
    _connected = false;
    _state.add(false);
    if (!_out.isClosed) {
      await _out.close();
    }
  }

  @override
  Future<void> disconnect() async {
    await dropConnection();
  }

  @override
  Stream<Uint8List> get stdout => _out.stream;

  @override
  Stream<Uint8List> get stderr => const Stream.empty();

  @override
  void write(Uint8List data) {
    if (_disconnected) return;
    final text = utf8.decode(data, allowMalformed: true);
    sentLog.add(text);
    for (var i = 0; i < text.length; i++) {
      final ch = text[i];
      if (_inPaging) {
        if (ch == ' ') {
          unawaited(_emitNextPage());
          continue;
        }
        if (ch == 'q' || ch == 'Q' || ch == '\x03') {
          _inPaging = false;
          _pendingPages.clear();
          unawaited(_emit('\r\n$currentPrompt'));
          continue;
        }
      }
      if (ch == '\r' || ch == '\n') {
        // Ignore LF immediately following CR if caller sent CRLF.
        if (ch == '\n' && i > 0 && text[i - 1] == '\r') continue;
        final line = _lineBuf;
        _lineBuf = '';
        commandLog.add(line);
        if (!_awaitingEnablePassword && scenario != FakeDeviceScenario.silent) {
          unawaited(_emit('\r\n'));
        } else if (_awaitingEnablePassword && scenario != FakeDeviceScenario.silent) {
          unawaited(_emit('\r\n'));
        }
        unawaited(_handleLine(line));
      } else {
        _lineBuf += ch;
        if (!_awaitingEnablePassword && scenario != FakeDeviceScenario.silent) {
          unawaited(_emit(ch));
        }
      }
    }
  }

  Future<void> _handleLine(String rawLine) async {
    if (scenario == FakeDeviceScenario.silent) return;
    if (scenario == FakeDeviceScenario.disconnectMidWait) {
      await _emit('Building configuration...\r\n');
      await dropConnection();
      return;
    }

    final line = rawLine.trim();
    if (_awaitingEnablePassword) {
      _awaitingEnablePassword = false;
      if (line == enablePassword) {
        _inEnable = true;
        await _emit(currentPrompt);
      } else {
        await _emit('% Access denied\r\n$currentPrompt');
      }
      return;
    }

    if (customResponses.containsKey(line)) {
      await _emit('${customResponses[line]!}\r\n$currentPrompt');
      return;
    }

    if (line.isEmpty) {
      await _emit(currentPrompt);
      return;
    }

    if (line == 'enable' || line == 'en') {
      if (_inEnable) {
        await _emit(currentPrompt);
      } else {
        _awaitingEnablePassword = true;
        await _emit('Password: ');
      }
      return;
    }

    if (line == 'configure terminal' || line == 'conf t') {
      if (!_inEnable) {
        await _emit('% Invalid input detected.\r\n$currentPrompt');
      } else {
        _inConfig = true;
        await _emit('Enter configuration commands, one per line.\r\n$currentPrompt');
      }
      return;
    }

    if (line == 'end' || line == 'exit') {
      if (_inConfig) {
        _inConfig = false;
        await _emit(currentPrompt);
      } else if (_inEnable) {
        _inEnable = false;
        await _emit(currentPrompt);
      } else {
        await _emit('Connection closed by foreign host.\r\n');
        await dropConnection();
      }
      return;
    }

    if (line == 'show version' || line == 'sh ver') {
      const body = 'ZestOS Software (C9300-UNIVERSALK9), Version 17.9.4a\r\n'
          'Uptime is 42 days, 3 hours, 18 minutes\r\n'
          'System serial number: FCW2240DEMO\r\n';
      if (scenario == FakeDeviceScenario.pagedMore) {
        await _startPaging([
          'ZestOS Software (C9300-UNIVERSALK9), Version 17.9.4a\r\n',
          'Uptime is 42 days, 3 hours, 18 minutes\r\n',
          'System serial number: FCW2240DEMO\r\n',
        ]);
      } else {
        await _emit('$body$currentPrompt');
      }
      return;
    }

    if (line == 'show running-config' || line == 'sh run') {
      final pages = [
        '!\r\nhostname $hostname\r\n!\r\ninterface GigabitEthernet1/0/1\r\n description Uplink\r\n!\r\n',
        'interface GigabitEthernet1/0/2\r\n description Access\r\n!\r\n',
        'ip route 0.0.0.0 0.0.0.0 192.168.10.1\r\nend\r\n',
      ];
      if (scenario == FakeDeviceScenario.pagedMore) {
        await _startPaging(pages);
      } else {
        await _emit('${pages.join()}$currentPrompt');
      }
      return;
    }

    if (line.startsWith('echo ')) {
      final arg = line.substring(5);
      await _emit('$arg\r\n$currentPrompt');
      return;
    }

    await _emit('% Unknown command: $line\r\n$currentPrompt');
  }

  Future<void> _startPaging(List<String> pages) async {
    _pendingPages
      ..clear()
      ..addAll(pages);
    _inPaging = true;
    await _emitNextPage();
  }

  Future<void> _emitNextPage() async {
    if (_pendingPages.isEmpty) {
      _inPaging = false;
      await _emit('\r\n$currentPrompt');
      return;
    }
    final next = _pendingPages.removeAt(0);
    if (_pendingPages.isNotEmpty) {
      await _emit('$next --More-- ');
    } else {
      _inPaging = false;
      await _emit('$next$currentPrompt');
    }
  }

  Future<void> _emit(String rawText) async {
    if (_disconnected || _out.isClosed) return;
    final text = scenario == FakeDeviceScenario.ansiHeavy
        ? '\x1b[32m\x1b[1m$rawText\x1b[0m'
        : rawText;
    emittedLog.add(text);

    final bytes = utf8.encode(text);
    if (scenario == FakeDeviceScenario.packetSplit) {
      // Split into tiny 1-3 byte fragments across microtasks/timers to stress chunk boundary matching.
      var i = 0;
      var step = 1;
      while (i < bytes.length && !_disconnected && !_out.isClosed) {
        final end = (i + step <= bytes.length) ? i + step : bytes.length;
        _out.add(Uint8List.fromList(bytes.sublist(i, end)));
        i = end;
        step = (step % 3) + 1;
        if (chunkDelay > Duration.zero) {
          await Future<void>.delayed(chunkDelay);
        } else {
          await Future<void>.delayed(Duration.zero);
        }
      }
      return;
    }

    if (chunkDelay > Duration.zero) {
      await Future<void>.delayed(chunkDelay);
    }
    if (!_disconnected && !_out.isClosed) {
      _out.add(Uint8List.fromList(bytes));
    }
  }

  @override
  void resize(int width, int height) {}

  @override
  bool get isConnected => _connected && !_disconnected;

  @override
  Stream<bool> get connectionState => _state.stream;

  @override
  bool get exitedCleanly => _disconnected;

  @override
  bool get isEncryptedSsh => true;
}
