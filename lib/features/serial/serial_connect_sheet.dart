import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/orchards/spaces.dart' show TreeSpace;
import 'package:zestssh/features/serial/local_serial_service.dart';
import 'package:zestssh/features/serial/serial_config.dart';
import 'package:zestssh/features/serial/serial_fields.dart';
import 'package:zestssh/features/serial/serial_texts.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/models/enums.dart' show ConnectionProtocol;
import 'package:zestssh/providers/desktop_providers.dart';
import 'package:zestssh/providers/terminal_providers.dart';
import 'package:zestssh/providers/work_tabs_provider.dart';
import 'package:zestssh/ui/widgets/zest_dialog.dart';
import 'package:zestssh/utils/platform_utils.dart' show isTouchLayout;

/// Opens an ephemeral device-local `local_serial` terminal session from [config],
/// saved nowhere: the port is its address, the speed its port number, and the line's settings are in
/// its `localProgram`, where a saved host has them ([SerialPortConfig.ofHost]).
String openLocalSerialSession(BuildContext context, WidgetRef ref, SerialPortConfig config) {
  final now = DateTime.now();
  final conn = Connection(
    id: '$kUnsavedSerialPrefix${now.millisecondsSinceEpoch}',
    label: '${config.portName} (${config.shortSummary})',
    host: config.portName.trim(),
    port: config.baudRate,
    colorIndex: 0,
    protocol: ConnectionProtocol.local_serial.name,
    zlibCompression: false,
    forwardAgent: false,
    compatibilityMode: false,
    keepAliveSeconds: 0,
    envVars: '',
    localProgram: config.encode(),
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

/// Asks which serial port of this computer to open, and how, and opens its
/// console in a tab.
Future<void> showSerialConsole(BuildContext context, WidgetRef ref) => showZestModal<void>(
      context: context,
      size: ZestModalSize.standard,
      child: Builder(
        builder: (sheet) => SerialConnectSheet(
          transport: ref.read(serialTransportProvider),
          onConnect: (config) => openLocalSerialSession(sheet, ref, config),
        ),
      ),
    );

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
  final _form = GlobalKey<FormState>();
  late var _config = widget.initialConfig ?? const SerialPortConfig(portName: '');

  void _submit() {
    if (!(_form.currentState?.validate() ?? false) || _config.problem != null) return;
    widget.onConnect(_config);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final status = widget.transport.platformStatus();
    final unavailable = serialUnavailableText(l10n, status);
    void close() => Navigator.of(context).maybePop();

    return ZestDialogShell(
      tone: ZestDialogTone.neutral,
      icon: LucideIcons.usb,
      title: l10n.serialConsoleTitle,
      subtitle: unavailable == null && status.linuxPermissionHint != null ? l10n.serialLinuxDialoutHint : null,
      secondaryAction: (label: unavailable == null ? l10n.cancel : l10n.close, onPressed: close),
      primaryAction: unavailable == null ? (label: l10n.serialOpenConsole, icon: null, onPressed: _submit) : null,
      body: unavailable != null
          ? ZestCallout(unavailable)
          : Form(
              key: _form,
              child: SerialFields(
                transport: widget.transport,
                config: _config,
                suggestPort: true,
                onChanged: (config) => _config = config,
              ),
            ),
    );
  }
}
