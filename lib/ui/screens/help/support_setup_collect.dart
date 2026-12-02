import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/widgets.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:xterm/xterm.dart' show MouseMode;
import 'package:zestssh/features/tickets/pointer_seen.dart';
import 'package:zestssh/features/tickets/support_diagnostics.dart';
import 'package:zestssh/features/tickets/support_setup.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/l10n/list_names.dart';
import 'package:zestssh/models/enums.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/desktop_providers.dart' show v3ActiveSessionTabProvider;
import 'package:zestssh/providers/pane_tree_provider.dart';
import 'package:zestssh/providers/terminal_providers.dart';
import 'package:zestssh/providers/work_tabs_provider.dart';
import 'package:zestssh/services/local_shell_service.dart';
import 'package:zestssh/services/mosh/builtin_mosh_service.dart';
import 'package:zestssh/services/mosh_service.dart';
import 'package:zestssh/ui/screens/help/help_form_parts.dart';
import 'package:zestssh/ui/screens/terminal/hardware_keyboard_use.dart';
import 'package:zestssh/ui/screens/terminal/terminals_shown.dart';
import 'package:zestssh/ui/widgets/top_snackbar.dart';
import 'package:zestssh/utils/platform_utils.dart';

/// Gathers the Setup part of support's diagnostics (SupportSetup) as things
/// are now: the device and its layout from [context]'s screen, the settings
/// from the store, what this run was handed, and the session in front. Read
/// here, in memory; nothing is written or sent.
Future<SupportSetup> collectSupportSetup(BuildContext context, WidgetRef ref) async {
  final media = MediaQuery.of(context);
  final size = media.size;
  final kind = setupDeviceKind(touchLayout: isTouchLayout, size: size);
  final device = SetupDevice(
    kind: kind,
    platform: defaultTargetPlatform,
    phoneSettings: kind != SetupDeviceKind.computer && !hasLargeScreenShell(size),
  );
  final session = await _sessionInFront(ref);
  return SupportSetup(
    device: device,
    layout: setupLayout(kind, size, largeScreenLayout),
    size: size,
    pixelRatio: media.devicePixelRatio,
    textScale: media.textScaler.scale(1),
    hardwareKeyboard: kind == SetupDeviceKind.computer ? null : ref.read(hardwareKeyboardUseProvider).used,
    pointers: PointerSeen.instance.facts,
    settings: setupSettingLines(ref.read(sharedPreferencesProvider), device),
    session: session,
  );
}

/// What "Include diagnostics" sends and Copy setup details copies: the facts
/// of a report, the Setup part, the redacted log (supportDiagnostics). Null
/// where [context] went meanwhile.
Future<String?> collectSupportDiagnostics(BuildContext context, WidgetRef ref) async {
  final facts = await collectFeedbackContext(context, ref);
  if (facts == null || !context.mounted) return null;
  final setup = await collectSupportSetup(context, ref);
  return supportDiagnostics(facts.$1, setup: setup);
}

/// Puts [collectSupportDiagnostics]' text on the clipboard and says so
/// ([copied], or that setup details were copied).
Future<void> copySetupDetails(BuildContext context, WidgetRef ref, {String? copied}) async {
  final l10n = AppLocalizations.of(context)!;
  final text = await collectSupportDiagnostics(context, ref);
  if (text == null || !context.mounted) return;
  await Clipboard.setData(ClipboardData(text: text));
  if (context.mounted) showTopSnackBar(context, copied ?? l10n.setupDetailsCopied, isSuccess: true);
}

/// The session whose terminal is in front, said without its host, its user
/// or its title; null where none is.
Future<SetupSession?> _sessionInFront(WidgetRef ref) async {
  // Where no session was ever opened there is none in front: the sessions'
  // state is not made for the asking (it would start their machinery).
  if (!ref.exists(activeSessionsProvider)) return null;
  final id = desktopShellInUse ? _shellFront(ref) : TerminalsShown.front;
  if (id == null) return null;
  final state = ref.read(activeSessionsProvider)[id];
  if (state == null) return null;
  final sessions = ref.read(activeSessionsProvider.notifier);
  final terminal = state.session?.terminal;

  // The host's kind and compatibility mode, from its row: never its name.
  String? stored;
  bool? compatibility;
  final connectionId = state.connectionId;
  if (connectionId != null) {
    try {
      final row = await sessions.sessionDatabaseOf(connectionId)?.connectionsDao.getById(connectionId);
      stored = row?.protocol;
      compatibility = row?.compatibilityMode;
    } catch (_) {
      // A space that closed meanwhile: its kind is said from the session.
    }
  }
  final shell = state.session?.shell;
  // In English, as the app names them in English: support reads it.
  final en = lookupAppLocalizations(const Locale('en'));
  final String protocol;
  if (shell is BuiltinMoshService) {
    protocol = 'Mosh (built-in client)';
  } else if (shell is MoshService) {
    protocol = "Mosh (this computer's mosh program)";
  } else if (shell is LocalShellService) {
    protocol = ConnectionProtocol.localShell.nameIn(en);
  } else if (sessions.isScreen(id)) {
    protocol = sessions.isRdpScreen(id) ? 'RDP screen' : 'VNC screen';
  } else if (sessions.isFtps(id)) {
    protocol = ConnectionProtocol.ftps.nameIn(en);
  } else if (sessions.isFilesOnly(id)) {
    protocol = ConnectionProtocol.sftp.nameIn(en);
  } else {
    protocol = ConnectionProtocol.values.where((p) => p.name == stored).firstOrNull?.nameIn(en) ?? 'not known';
  }
  return SetupSession(
    protocol: protocol,
    status: state.status.name,
    alternateScreen: terminal?.isUsingAltBuffer,
    mouse: terminal == null ? null : _mouse(terminal.mouseMode),
    bracketedPaste: terminal?.bracketedPasteMode,
    tmux: sessions.tmuxActive(id),
    compatibilityMode: compatibility,
  );
}

/// What a program asked of the mouse, or null where it holds none.
String? _mouse(MouseMode mode) => switch (mode) {
      MouseMode.none => null,
      MouseMode.clickOnly => 'clicks',
      MouseMode.upDownScroll => 'clicks and the wheel',
      MouseMode.upDownScrollDrag => 'clicks, drags and the wheel',
      MouseMode.upDownScrollMove => 'every move',
    };

/// The session whose terminal is in front, on a computer or a phone; null where none is (the in-app AI's
/// "attach the session in front", 5.0).
String? sessionIdInFront(WidgetRef ref) {
  if (!ref.exists(activeSessionsProvider)) return null;
  return desktopShellInUse ? _shellFront(ref) : TerminalsShown.front;
}

/// The computer layout's session in front: the focused pane's, the tab's
/// chosen one, else the first of the tab's panes that has a session (as the
/// shell's Find in terminal picks it), connected or not.
String? _shellFront(WidgetRef ref) {
  if (!ref.exists(workTabsProvider)) return null;
  final tab = ref.read(workTabsProvider).activeTab;
  if (tab == null) return null;
  final shown = [
    for (final leaf in tab.paneTree.allLeaves)
      if (leaf.type != 'sftp' && leaf.sessionIdOrNull != null) leaf.sessionIdOrNull!,
  ];
  final sessions = ref.read(activeSessionsProvider);
  final focused = ref.read(focusedPaneProvider);
  final leaf = focused == null ? null : tab.paneTree.findLeaf(focused);
  for (final sid in [leaf?.sessionIdOrNull, ref.read(v3ActiveSessionTabProvider), ...shown]) {
    if (sid != null && shown.contains(sid) && sessions.containsKey(sid)) return sid;
  }
  return null;
}
