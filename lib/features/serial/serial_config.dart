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

  /// Validates UART parameters and returns an error description, or null if valid.
  String? validate() {
    if (portName.trim().isEmpty) return 'Serial port name is required (e.g. COM3 or /dev/ttyUSB0).';
    if (baudRate < 300 || baudRate > 4000000) return 'Baud rate must be between 300 and 4000000.';
    if (dataBits < 5 || dataBits > 8) return 'Data bits must be 5, 6, 7, or 8.';
    return null;
  }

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
