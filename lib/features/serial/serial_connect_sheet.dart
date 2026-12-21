import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/orchards/spaces.dart' show TreeSpace;
import 'package:zestssh/features/serial/local_serial_service.dart';
import 'package:zestssh/features/serial/serial_config.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/desktop_providers.dart';
import 'package:zestssh/providers/terminal_providers.dart';
import 'package:zestssh/providers/work_tabs_provider.dart';
import 'package:zestssh/theme/zest_tokens.dart';
import 'package:zestssh/ui/widgets/zest_button.dart';
import 'package:zestssh/ui/widgets/zest_select.dart';
import 'package:zestssh/utils/platform_utils.dart' show isTouchLayout;

/// Opens an ephemeral device-local `local_serial` terminal session from [config],
/// encoding full UART settings (`baudRate`, `dataBits`, `parity`, `stopBits`, `flowControl`)
/// into the session connection so `_createShell` opens [SerialShellService] directly.
String openLocalSerialSession(BuildContext context, WidgetRef ref, SerialPortConfig config) {
  final now = DateTime.now();
  final conn = Connection(
    id: 'local_serial_${now.millisecondsSinceEpoch}',
    label: '${config.portName} (${config.shortSummary})',
    host: config.portName.trim(),
    port: config.baudRate,
    colorIndex: 0,
    protocol: 'local_serial',
    zlibCompression: false,
    forwardAgent: false,
    compatibilityMode: false,
    keepAliveSeconds: 0,
    envVars: config.encode(),
    sortOrder: 0,
    sizeTier: 1,
    pinned: false,
    monitored: false,
    createdAt: now,
    updatedAt: now,
  );
  final sessionId = ref.read(activeSessionsProvider.notifier).startSession(conn, space: const TreeSpace());
  if (isTouchLayout) {
    context.push('/terminal/$sessionId');
  } else {
    ref.read(workTabsProvider.notifier).onSessionCreated(sessionId);
    ref.read(sidebarSectionProvider.notifier).state = SidebarSection.sessions;
    Navigator.of(context).maybePop(config);
  }
  return sessionId;
}

/// Desktop sheet for picking a local serial port and UART parameters (6.0 plan item A10).
/// Gracefully explains Mac App Store sandbox limits and Linux dialout group permissions.
class SerialConnectSheet extends StatefulWidget {
  const SerialConnectSheet({
    super.key,
    required this.transport,
    required this.onConnect,
    this.initialConfig,
  });

  final SerialTransport transport;
  final ValueChanged<SerialPortConfig> onConnect;
  final SerialPortConfig? initialConfig;

  @override
  State<SerialConnectSheet> createState() => _SerialConnectSheetState();
}

class _SerialConnectSheetState extends State<SerialConnectSheet> {
  late final TextEditingController _portCtrl;
  var _baud = 9600;
  var _dataBits = 8;
  var _parity = SerialParity.none;
  var _stopBits = SerialStopBits.one;
  var _flow = SerialFlowControl.none;
  var _ports = const <SerialPortInfo>[];
  var _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    final init = widget.initialConfig;
    _portCtrl = TextEditingController(text: init?.portName ?? '');
    if (init != null) {
      _baud = init.baudRate;
      _dataBits = init.dataBits;
      _parity = init.parity;
      _stopBits = init.stopBits;
      _flow = init.flowControl;
    }
    _refreshPorts();
  }

  @override
  void dispose() {
    _portCtrl.dispose();
    super.dispose();
  }

  Future<void> _refreshPorts() async {
    setState(() => _loading = true);
    final found = await widget.transport.listPorts();
    if (!mounted) return;
    setState(() {
      _ports = found;
      _loading = false;
      if (_portCtrl.text.isEmpty && found.isNotEmpty) {
        _portCtrl.text = found.first.portName;
      }
    });
  }

  void _submit() {
    final cfg = SerialPortConfig(
      portName: _portCtrl.text.trim(),
      baudRate: _baud,
      dataBits: _dataBits,
      parity: _parity,
      stopBits: _stopBits,
      flowControl: _flow,
    );
    final err = cfg.validate();
    if (err != null) {
      setState(() => _error = err);
      return;
    }
    setState(() => _error = null);
    widget.onConnect(cfg);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final status = widget.transport.platformStatus();

    return Material(
      color: ZestTokens.surfaceRaised,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: ZestTokens.border),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 580),
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: SingleChildScrollView(
            child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(LucideIcons.usb, color: ZestTokens.brand, size: 20),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  AppLocalizations.of(context)?.serialConsoleTitle ?? 'Local serial console',
                  style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600, color: ZestTokens.textPrimary),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          if (!status.supported) ...[
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: ZestTokens.statusWarning.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: ZestTokens.statusWarning.withValues(alpha: 0.4)),
              ),
              child: Text(
                status.reason ?? l10n?.serialUnavailableNotice ?? 'Serial console is unavailable on this build.',
                style: TextStyle(color: ZestTokens.textPrimary, fontSize: 13.5),
              ),
            ),
            const SizedBox(height: 14),
            Align(
              alignment: Alignment.centerRight,
              child: ZestButton(
                label: l10n?.close ?? 'Close',
                variant: ZestButtonVariant.ghost,
                onPressed: () => Navigator.of(context).maybePop(),
              ),
            ),
          ] else ...[
            if (status.linuxPermissionHint != null) ...[
              Text(
                l10n?.serialLinuxDialoutHint ?? status.linuxPermissionHint!,
                style: TextStyle(color: ZestTokens.textSecondary, fontSize: 12.5),
              ),
              const SizedBox(height: 10),
            ],
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _portCtrl,
                    decoration: InputDecoration(
                      labelText: l10n?.serialPortLabel ?? 'Serial port',
                      hintText: 'COM3 or /dev/ttyUSB0',
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                IconButton(
                  tooltip: l10n?.serialRefreshPorts ?? 'Refresh ports',
                  onPressed: _loading ? null : _refreshPorts,
                  icon: const Icon(LucideIcons.refreshCw, size: 18),
                ),
              ],
            ),
            if (!_loading && _ports.isEmpty) ...[
              const SizedBox(height: 8),
              Text(
                l10n?.serialNoPortsFound ?? 'No serial ports detected. You can enter a device path manually.',
                style: TextStyle(color: ZestTokens.textSecondary, fontSize: 12.5),
              ),
            ] else if (_ports.isNotEmpty) ...[
              const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final port in _ports)
                    ChoiceChip(
                      label: Text(port.portName),
                      selected: _portCtrl.text == port.portName,
                      onSelected: (_) => setState(() => _portCtrl.text = port.portName),
                    ),
                ],
              ),
            ],
            const SizedBox(height: 14),
            Wrap(
              spacing: 12,
              runSpacing: 10,
              children: [
                SizedBox(
                  width: 170,
                  child: ZestSelect<int>(
                    value: _baud,
                    items: [for (final b in kStandardBaudRates) ZestSelectItem(b, '$b')],
                    onChanged: (v) => setState(() => _baud = v),
                  ),
                ),
                SizedBox(
                  width: 135,
                  child: ZestSelect<int>(
                    value: _dataBits,
                    items: [for (final d in const [5, 6, 7, 8]) ZestSelectItem(d, '$d')],
                    onChanged: (v) => setState(() => _dataBits = v),
                  ),
                ),
                SizedBox(
                  width: 150,
                  child: ZestSelect<SerialParity>(
                    value: _parity,
                    items: [for (final p in SerialParity.values) ZestSelectItem(p, p.label)],
                    onChanged: (v) => setState(() => _parity = v),
                  ),
                ),
                SizedBox(
                  width: 135,
                  child: ZestSelect<SerialStopBits>(
                    value: _stopBits,
                    items: [for (final s in SerialStopBits.values) ZestSelectItem(s, s.label)],
                    onChanged: (v) => setState(() => _stopBits = v),
                  ),
                ),
                SizedBox(
                  width: 245,
                  child: ZestSelect<SerialFlowControl>(
                    value: _flow,
                    items: [for (final f in SerialFlowControl.values) ZestSelectItem(f, f.label)],
                    onChanged: (v) => setState(() => _flow = v),
                  ),
                ),
              ],
            ),
            if (_error != null) ...[
              const SizedBox(height: 10),
              Text(_error!, style: TextStyle(color: ZestTokens.statusCritical, fontSize: 13)),
            ],
            const SizedBox(height: 18),
            Align(
              alignment: Alignment.centerRight,
              child: Wrap(
                alignment: WrapAlignment.end,
                spacing: 10,
                runSpacing: 8,
                children: [
                  ZestButton(
                    label: l10n?.cancel ?? 'Cancel',
                    variant: ZestButtonVariant.ghost,
                    onPressed: () => Navigator.of(context).maybePop(),
                  ),
                  ZestButton(
                    label: l10n?.serialOpenConsole ?? 'Connect serial',
                    variant: ZestButtonVariant.primary,
                    onPressed: _submit,
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
          ),
        ),
      ),
    );
  }
}
