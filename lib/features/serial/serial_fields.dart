import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show FilteringTextInputFormatter;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:zestssh/features/serial/local_serial_service.dart';
import 'package:zestssh/features/serial/serial_config.dart';
import 'package:zestssh/features/serial/serial_texts.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/theme/zest_tokens.dart';
import 'package:zestssh/ui/widgets/zest_field.dart';
import 'package:zestssh/ui/widgets/zest_select.dart';

/// How this device finds and opens its serial ports; a test gives its own.
final serialTransportProvider = Provider<SerialTransport>((ref) => NativeSerialTransport());

/// A serial port and how its line is set: the port (with the ones found on
/// this computer to tap), its speed, data bits, parity, stop bits and flow
/// control. The same in the sheet that opens a console and in the host
/// editor. [onChanged] gets every change, a port or speed that is none yet
/// included ([SerialPortConfig.problem] says so).
class SerialFields extends StatefulWidget {
  const SerialFields({
    super.key,
    required this.transport,
    required this.config,
    required this.onChanged,
    this.suggestPort = false,
  });

  final SerialTransport transport;

  /// What they start with, and take on where it is changed from outside.
  final SerialPortConfig config;
  final ValueChanged<SerialPortConfig> onChanged;

  /// Fills in the first port found while none is named.
  final bool suggestPort;

  @override
  State<SerialFields> createState() => _SerialFieldsState();
}

class _SerialFieldsState extends State<SerialFields> {
  late final _port = TextEditingController(text: widget.config.portName);
  late final _speed = TextEditingController(text: '${widget.config.baudRate}');
  late var _config = widget.config;
  late var _otherSpeed = !kStandardBaudRates.contains(widget.config.baudRate);
  var _found = const <SerialPortInfo>[];
  var _looking = true;

  /// The speed list's last choice: any other number.
  static const _other = 0;

  @override
  void initState() {
    super.initState();
    _look();
  }

  @override
  void didUpdateWidget(SerialFields old) {
    super.didUpdateWidget(old);
    if (widget.config == _config) return;
    _config = widget.config;
    if (_port.text.trim() != _config.portName.trim()) _port.text = _config.portName;
    if (int.tryParse(_speed.text) != _config.baudRate && _config.baudRate > 0) {
      _speed.text = '${_config.baudRate}';
      _otherSpeed = !kStandardBaudRates.contains(_config.baudRate);
    }
  }

  @override
  void dispose() {
    _port.dispose();
    _speed.dispose();
    super.dispose();
  }

  Future<void> _look() async {
    if (!_looking) setState(() => _looking = true);
    final found = await widget.transport.listPorts();
    if (!mounted) return;
    setState(() {
      _found = found;
      _looking = false;
    });
    if (widget.suggestPort && _port.text.trim().isEmpty && found.isNotEmpty) _pickPort(found.first.portName);
  }

  void _pickPort(String name) {
    _port.text = name;
    _set(portName: name);
  }

  void _set({
    String? portName,
    int? baudRate,
    int? dataBits,
    SerialParity? parity,
    SerialStopBits? stopBits,
    SerialFlowControl? flowControl,
  }) {
    final data = dataBits ?? _config.dataBits;
    final stop = stopBits ?? _config.stopBits;
    setState(() => _config = SerialPortConfig(
          portName: portName ?? _config.portName,
          baudRate: baudRate ?? _config.baudRate,
          dataBits: data,
          parity: parity ?? _config.parity,
          // What the data bits do not go with is not offered, nor kept.
          stopBits: SerialPortConfig.stopBitsFit(data, stop) ? stop : SerialStopBits.one,
          flowControl: flowControl ?? _config.flowControl,
        ));
    widget.onChanged(_config);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final mono = TextStyle(fontSize: 13, fontFamily: 'JetBrainsMono', height: 1.25, color: ZestTokens.textPrimary);
    const gap = SizedBox(height: 7);
    Widget select<T>(String key, String label, T value, List<ZestSelectItem<T>> items, ValueChanged<T> onChanged) =>
        ZestSelect<T>(
          key: ValueKey(key),
          value: value,
          items: items,
          onChanged: onChanged,
          frame: (shown) => ZestField.custom(label: label, child: shown),
        );
    return ZestFieldLabels(
      labels: [
        l10n.serialPortLabel,
        l10n.serialSpeedLabel,
        l10n.serialDataBitsLabel,
        l10n.serialParityLabel,
        l10n.serialStopBitsLabel,
        l10n.serialFlowLabel,
      ],
      child: Column(
        key: const ValueKey('serial-fields'),
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Expanded(
                child: ZestField.custom(
                  label: l10n.serialPortLabel,
                  child: TextFormField(
                    key: const ValueKey('serial-port'),
                    controller: _port,
                    style: mono,
                    decoration: zestShellFieldDecoration(hintText: 'COM3, /dev/ttyUSB0'),
                    autocorrect: false,
                    enableSuggestions: false,
                    onChanged: (v) => _set(portName: v.trim()),
                    validator: (v) => SerialPortConfig(portName: v ?? '').problem == null
                        ? null
                        : serialProblemText(l10n, SerialConfigProblem.port),
                  ),
                ),
              ),
              IconButton(
                key: const ValueKey('serial-refresh'),
                tooltip: l10n.serialRefreshPorts,
                onPressed: _looking ? null : _look,
                icon: const Icon(LucideIcons.refreshCw, size: 16),
              ),
            ],
          ),
          if (_found.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final port in _found)
                    ActionChip(
                      key: ValueKey('serial-found-${port.portName}'),
                      label: Text(port.portName, style: const TextStyle(fontFamily: 'JetBrainsMono', fontSize: 12)),
                      visualDensity: VisualDensity.compact,
                      onPressed: () => _pickPort(port.portName),
                    ),
                ],
              ),
            )
          else if (!_looking)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                l10n.serialNoPortsFound,
                style: TextStyle(fontSize: 11, height: 1.45, color: ZestTokens.textMuted),
              ),
            ),
          gap,
          select<int>(
            'serial-speed',
            l10n.serialSpeedLabel,
            _otherSpeed ? _other : _config.baudRate,
            [
              for (final b in kStandardBaudRates) ZestSelectItem(b, '$b'),
              ZestSelectItem(_other, l10n.serialSpeedOther),
            ],
            (v) {
              if (v == _other) {
                setState(() => _otherSpeed = true);
                return;
              }
              _otherSpeed = false;
              _speed.text = '$v';
              _set(baudRate: v);
            },
          ),
          if (_otherSpeed) ...[
            gap,
            ZestField.custom(
              label: l10n.serialSpeedOther,
              child: TextFormField(
                key: const ValueKey('serial-speed-other'),
                controller: _speed,
                style: mono,
                decoration: zestShellFieldDecoration(hintText: '250000'),
                keyboardType: TextInputType.number,
                inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                onChanged: (v) => _set(baudRate: int.tryParse(v) ?? 0),
                validator: (v) =>
                    SerialPortConfig(portName: '-', baudRate: int.tryParse(v ?? '') ?? 0).problem == null
                        ? null
                        : serialProblemText(l10n, SerialConfigProblem.speed),
              ),
            ),
          ],
          gap,
          select<int>('serial-data-bits', l10n.serialDataBitsLabel, _config.dataBits,
              [for (final d in const [5, 6, 7, 8]) ZestSelectItem(d, '$d')], (v) => _set(dataBits: v)),
          gap,
          select<SerialParity>('serial-parity', l10n.serialParityLabel, _config.parity,
              [for (final p in SerialParity.values) ZestSelectItem(p, serialParityName(l10n, p))], (v) => _set(parity: v)),
          gap,
          select<SerialStopBits>(
              'serial-stop-bits',
              l10n.serialStopBitsLabel,
              _config.stopBits,
              [
                for (final s in SerialStopBits.values)
                  if (SerialPortConfig.stopBitsFit(_config.dataBits, s) || s == _config.stopBits) ZestSelectItem(s, s.id),
              ],
              (v) => _set(stopBits: v)),
          gap,
          select<SerialFlowControl>(
              'serial-flow',
              l10n.serialFlowLabel,
              _config.flowControl,
              [for (final f in SerialFlowControl.values) ZestSelectItem(f, serialFlowName(l10n, f))],
              (v) => _set(flowControl: v)),
        ],
      ),
    );
  }
}
