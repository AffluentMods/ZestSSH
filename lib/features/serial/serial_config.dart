import 'dart:convert';

/// Supported standard UART baud rates for Local Serial Console (6.0 plan item A10).
const List<int> kStandardBaudRates = [
  1200,
  2400,
  4800,
  9600,
  19200,
  38400,
  57600,
  115200,
  230400,
  460800,
  921600,
];

enum SerialParity {
  none('none', 'None', 0),
  odd('odd', 'Odd', 1),
  even('even', 'Even', 2),
  mark('mark', 'Mark', 3),
  space('space', 'Space', 4);

  const SerialParity(this.id, this.label, this.wireCode);
  final String id;
  final String label;
  final int wireCode;

  static SerialParity fromString(String? raw) => switch (raw?.trim().toLowerCase()) {
        'odd' || 'o' || '1' => SerialParity.odd,
        'even' || 'e' || '2' => SerialParity.even,
        'mark' || 'm' || '3' => SerialParity.mark,
        'space' || 's' || '4' => SerialParity.space,
        _ => SerialParity.none,
      };
}

enum SerialStopBits {
  one('1', '1', 0),
  onePointFive('1.5', '1.5', 1),
  two('2', '2', 2);

  const SerialStopBits(this.id, this.label, this.wireCode);
  final String id;
  final String label;
  final int wireCode;

  static SerialStopBits fromString(String? raw) => switch (raw?.trim()) {
        '1.5' || '1' => raw?.trim() == '1.5' ? SerialStopBits.onePointFive : SerialStopBits.one,
        '2' => SerialStopBits.two,
        _ => SerialStopBits.one,
      };
}

enum SerialFlowControl {
  none('none', 'None', 0),
  rtsCts('rts_cts', 'RTS/CTS (Hardware)', 1),
  xonXoff('xon_xoff', 'XON/XOFF (Software)', 2);

  const SerialFlowControl(this.id, this.label, this.wireCode);
  final String id;
  final String label;
  final int wireCode;

  static SerialFlowControl fromString(String? raw) => switch (raw?.trim().toLowerCase()) {
        'rts_cts' || 'rts/cts' || 'hardware' || 'hw' => SerialFlowControl.rtsCts,
        'xon_xoff' || 'xon/xoff' || 'software' || 'sw' => SerialFlowControl.xonXoff,
        _ => SerialFlowControl.none,
      };
}

/// What keeps a [SerialPortConfig] from being opened.
enum SerialConfigProblem { port, speed, dataBits, stopBits }

/// Complete UART configuration for a Local Serial Console connection (A10).
class SerialPortConfig {
  const SerialPortConfig({
    required this.portName,
    this.baudRate = 9600,
    this.dataBits = 8,
    this.parity = SerialParity.none,
    this.stopBits = SerialStopBits.one,
    this.flowControl = SerialFlowControl.none,
  });

  final String portName;
  final int baudRate;
  final int dataBits;
  final SerialParity parity;
  final SerialStopBits stopBits;
  final SerialFlowControl flowControl;

  /// The slowest and the fastest line speed taken.
  static const minBaudRate = 300;
  static const maxBaudRate = 4000000;

  /// The longest port name kept (a path under /dev/serial/by-id is long).
  static const maxPortName = 255;

  /// What is wrong with it, or null where a port can be opened with it.
  SerialConfigProblem? get problem {
    final name = portName.trim();
    if (name.isEmpty || name.length > maxPortName || _control.hasMatch(name)) return SerialConfigProblem.port;
    if (baudRate < minBaudRate || baudRate > maxBaudRate) return SerialConfigProblem.speed;
    if (dataBits < 5 || dataBits > 8) return SerialConfigProblem.dataBits;
    if (!stopBitsFit(dataBits, stopBits)) return SerialConfigProblem.stopBits;
    return null;
  }

  static final _control = RegExp(r'[\x00-\x1f\x7f]');

  /// Whether a UART sends [stopBits] with [dataBits]: 1.5 exists for 5 data
  /// bits only, 2 for 6 to 8 only (the one setting bit means either).
  static bool stopBitsFit(int dataBits, SerialStopBits stopBits) => switch (stopBits) {
        SerialStopBits.one => true,
        SerialStopBits.onePointFive => dataBits == 5,
        SerialStopBits.two => dataBits != 5,
      };

  /// [problem] in English, for a log.
  String? validate() => switch (problem) {
        null => null,
        SerialConfigProblem.port => 'Serial port name is required (e.g. COM3 or /dev/ttyUSB0).',
        SerialConfigProblem.speed => 'Baud rate must be between $minBaudRate and $maxBaudRate.',
        SerialConfigProblem.dataBits => 'Data bits must be 5, 6, 7, or 8.',
        SerialConfigProblem.stopBits => '1.5 stop bits need 5 data bits, and 2 need 6, 7 or 8.',
      };

  /// Short human summary such as `9600 8N1`.
  String get shortSummary {
    final p = switch (parity) {
      SerialParity.none => 'N',
      SerialParity.odd => 'O',
      SerialParity.even => 'E',
      SerialParity.mark => 'M',
      SerialParity.space => 'S',
    };
    return '$baudRate $dataBits$p${stopBits.id}';
  }

  Map<String, Object?> toJson() => {
        'portName': portName,
        'baudRate': baudRate,
        'dataBits': dataBits,
        'parity': parity.id,
        'stopBits': stopBits.id,
        'flowControl': flowControl.id,
      };

  String encode() => jsonEncode(toJson());

  SerialPortConfig copyWith({String? portName, int? baudRate}) => SerialPortConfig(
        portName: portName ?? this.portName,
        baudRate: baudRate ?? this.baudRate,
        dataBits: dataBits,
        parity: parity,
        stopBits: stopBits,
        flowControl: flowControl,
      );

  /// What a host of the kind [ConnectionProtocol.local_serial] opens. The
  /// port is its address and the speed its port number; the rest of the line
  /// is in its [localProgram]. A record 6.0.0 made has the whole of it in
  /// its [envVars] (a console opened from the sheet) or its [note] (an
  /// imported one), and is read from there.
  static SerialPortConfig ofHost({
    required String host,
    required int port,
    String? localProgram,
    String? envVars,
    String? note,
  }) {
    final kept = tryDecode(localProgram);
    final config = kept ?? tryDecode(envVars) ?? _inNote(note);
    final address = host.trim();
    final speed = port >= minBaudRate && port <= maxBaudRate ? port : null;
    if (config == null) return SerialPortConfig(portName: address, baudRate: speed ?? 9600);
    return config.copyWith(
      portName: address.isEmpty ? config.portName : address,
      baudRate: kept == null ? config.baudRate : speed ?? config.baudRate,
    );
  }

  static final _noteConfig = RegExp(r'(?:Serial: [^\n(]*)?\((\{[^\n]+\})\)');

  static SerialPortConfig? _inNote(String? note) =>
      note == null ? null : tryDecode(_noteConfig.firstMatch(note)?.group(1));

  /// [note] without the settings 6.0.0's import wrote into it, or null where
  /// nothing else is in it.
  static String? noteWithoutConfig(String? note) {
    if (note == null || _inNote(note) == null) return note;
    final left = note.replaceFirst(_noteConfig, '').split('\n').where((l) => l.trim().isNotEmpty).join('\n').trim();
    return left.isEmpty ? null : left;
  }

  /// What came from outside (a backup, an older record) as this app writes
  /// it, for the port [host] at the speed [port]; the plain settings (8N1)
  /// where it says nothing that reads as some.
  static String sanitizeFor(Object? raw, {required String host, required int port}) {
    final config = ofHost(host: host, port: port, localProgram: raw is String && raw.length <= 4096 ? raw : null);
    return (config.problem == null ? config : SerialPortConfig(portName: config.portName, baudRate: config.baudRate)).encode();
  }

  static SerialPortConfig? tryDecode(String? raw) {
    if (raw == null || raw.trim().isEmpty) return null;
    try {
      final m = jsonDecode(raw);
      if (m is! Map<String, Object?>) return null;
      final port = (m['portName'] as String?)?.trim() ?? '';
      if (port.isEmpty) return null;
      return SerialPortConfig(
        portName: port,
        baudRate: (m['baudRate'] as num?)?.toInt() ?? 9600,
        dataBits: (m['dataBits'] as num?)?.toInt() ?? 8,
        parity: SerialParity.fromString(m['parity'] as String?),
        stopBits: SerialStopBits.fromString(m['stopBits'] as String?),
        flowControl: SerialFlowControl.fromString(m['flowControl'] as String?),
      );
    } catch (_) {
      return null;
    }
  }

  @override
  bool operator ==(Object other) =>
      other is SerialPortConfig &&
      other.portName == portName &&
      other.baudRate == baudRate &&
      other.dataBits == dataBits &&
      other.parity == parity &&
      other.stopBits == stopBits &&
      other.flowControl == flowControl;

  @override
  int get hashCode => Object.hash(portName, baudRate, dataBits, parity, stopBits, flowControl);
}

/// Discovered local serial port on Windows (COM*), macOS (/dev/cu.*), or Linux (/dev/ttyUSB*, /dev/ttyACM*).
class SerialPortInfo {
  const SerialPortInfo({
    required this.portName,
    this.description = '',
  });

  final String portName;
  final String description;
}

/// Platform availability and guidance for Local Serial Console.
class SerialPlatformStatus {
  const SerialPlatformStatus({
    required this.supported,
    this.isMacAppStoreSandbox = false,
    this.reason,
    this.linuxPermissionHint,
  });

  final bool supported;
  final bool isMacAppStoreSandbox;
  final String? reason;
  final String? linuxPermissionHint;
}
