// The in-app AI's panel in a window of its own (5.3), on a computer whose windows of their own are
// views of the main window's engine (Windows: view_windows.dart, as a remote screen's, an editor's
// and a terminal's window). The window draws the same panel under the same providers: the
// conversation, the answer being written and the questions waiting are the one conversation's
// (aiConversationProvider, mcpRequestProvider), never a copy, so nothing is lost or shown twice as
// the panel moves. Pop out in the dock's header opens it; Dock it back in its header, Dock it back
// in the dock, or the window's own close button bring it back, and the keyboard goes back to the
// terminal in front.
//
// The panel is on screen in both places for a frame each way (the window's before the dock's goes,
// the dock's before the window's goes): the count of panels shown (inAppQuestionsShownProvider,
// roomQuestionsShownProvider) never falls to none, so a question open as it moves never comes up
// in a dialog besides its card.
//
// macOS and Linux open windows of their own with an engine each (another isolate, another set of
// providers): the panel there would be a copy, so Pop out is not offered.
import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:window_manager/window_manager.dart';
import 'package:zestssh/features/ai/widgets/ai_panel.dart';
import 'package:zestssh/features/mcp/mcp_protocol.dart' show kInAppAiName;
import 'package:zestssh/features/mcp/widgets/mcp_dialogs.dart' show mcpQuestionWindowProvider;
import 'package:zestssh/features/screens/window/view_windows.dart';
import 'package:zestssh/features/terminal_windows/terminal_windows.dart' show kTerminalWindowFrames;
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/core_providers.dart' show sharedPreferencesProvider;
import 'package:zestssh/providers/desktop_providers.dart' show terminalKeyboardAskProvider;
import 'package:zestssh/providers/locale_providers.dart' show appLocaleProvider;
import 'package:zestssh/providers/theme_providers.dart' show appThemeProvider, customAccentColorProvider;
import 'package:zestssh/theme/app_colors.dart';
import 'package:zestssh/ui/screens/desktop/focus_mode.dart' show focusModeProvider;
import 'package:zestssh/ui/widgets/dock_panel.dart';
import 'package:zestssh/ui/widgets/pop_out_window_guard.dart';
import 'package:zestssh/ui/windows/secondary_window_app.dart';
import 'package:zestssh/utils/logger.dart';
import 'package:zestssh/utils/platform_utils.dart' show isDesktopPlatform, isTouchLayout;

/// The windows drawn by this engine that the AI panel opens in; null where there are none (macOS,
/// Linux, phones and tablets). Tests give their own.
final aiViewWindowsProvider = Provider<ViewWindows?>((ref) => ViewWindows.supported ? ViewWindows.instance : null);

/// Whether the AI dock offers Pop out: a computer's layout whose windows are views of this engine.
final aiPopOutOfferedProvider = Provider<bool>((ref) => ref.watch(aiViewWindowsProvider) != null && !isTouchLayout);

/// Brings the main window forward (docked back, its terminal takes the keyboard). Tests give their
/// own.
final aiMainWindowForwardProvider = Provider<Future<void> Function()>((ref) => () async {
      if (!isDesktopPlatform) return;
      try {
        await windowManager.show();
        await windowManager.focus();
      } catch (_) {}
    });

/// Where the AI panel's window opens the first time, and its size (logical pixels).
const kAiWindowFrame = ui.Rect.fromLTWH(160, 110, 480, 760);

/// The AI window's entry in the preference that keeps where each kind of window of its own was last
/// ([kTerminalWindowFrames], the terminal windows' too).
const kAiWindowFrameKind = 'ai';

/// The smallest the AI window opens at.
const kAiWindowMinSize = ui.Size(340, 400);

/// Where the AI window opens: where it was last ([kept]) on the monitor it was on, moved and if need
/// be made smaller to be on that monitor whole ([monitors], their work areas); at [kAiWindowFrame]
/// where none was kept, or where what was kept is on no monitor now (one unplugged since). Where the
/// monitors cannot be told, as it was kept.
ui.Rect aiWindowFrameOnScreen(ui.Rect? kept, List<ui.Rect>? monitors) {
  if (kept == null || kept.width < kAiWindowMinSize.width / 2 || kept.height < kAiWindowMinSize.height / 2) {
    return kAiWindowFrame;
  }
  if (monitors == null || monitors.isEmpty) return kept;
  ui.Rect? best;
  var most = 0.0;
  for (final m in monitors) {
    final overlap = m.intersect(kept);
    if (overlap.width <= 0 || overlap.height <= 0) continue;
    final area = overlap.width * overlap.height;
    if (area > most) {
      most = area;
      best = m;
    }
  }
  if (best == null) return kAiWindowFrame;
  final width = kept.width.clamp(math.min(kAiWindowMinSize.width, best.width), best.width).toDouble();
  final height = kept.height.clamp(math.min(kAiWindowMinSize.height, best.height), best.height).toDouble();
  final left = kept.left.clamp(best.left, best.right - width).toDouble();
  final top = kept.top.clamp(best.top, best.bottom - height).toDouble();
  return ui.Rect.fromLTWH(left, top, width, height);
}

/// Whether the AI panel's window is the one in front, by its id. Tests give their own.
final aiWindowFocusedProvider = Provider<Future<bool> Function(int id)>(
    (ref) => (id) async => ref.read(aiViewWindowsProvider)?.isFocused(id) ?? false);

/// Whether the AI panel is in its window of its own now ([AiWindowController]).
final aiWindowProvider = NotifierProvider<AiWindowController, bool>(AiWindowController.new);

/// The AI panel opened from the shortcut, the pill bar or Ask AI while it is in its window of its
/// own: that window comes forward (what was selected is offered there), instead of the dock's line.
/// False where the panel is in no window: the caller opens the dock as ever.
bool aiWindowTakesOpen(WidgetRef ref, {String? selection}) {
  if (!ref.read(aiWindowProvider)) return false;
  if (selection != null && selection.trim().isNotEmpty) ref.read(aiPendingSelectionProvider.notifier).state = selection;
  unawaited(ref.read(aiWindowProvider.notifier).bringForward());
  return true;
}

/// The AI panel's window of its own: opens it, brings it back to the dock. Its state is whether the
/// panel is in the window (the dock then shows a line saying so, with Dock it back).
class AiWindowController extends Notifier<bool> {
  int? _id;
  ViewWindows? _windows;
  Timer? _watch;

  /// Where the window's home is: its questions' dialogs come up there ([mcpQuestionWindowProvider]).
  BuildContext? homeContext;

  /// How often where the window is gets kept while it is open (its person moves and sizes it with the
  /// system's frame, which tells nobody), so an app closed meanwhile opens it there next time too.
  static Duration watchEvery = const Duration(seconds: 2);

  /// Pop out or Dock it back under way: a second press waits for nothing and does nothing.
  bool _busy = false;

  /// Why the last [popOut] opened no window; null where it did, or was one press too many.
  Object? popOutError;

  @override
  bool build() {
    ref.onDispose(() {
      final id = _id, w = _windows;
      _id = null;
      _watch?.cancel();
      if (id != null && w != null) unawaited(w.close(id));
    });
    return false;
  }

  /// The window's id while it is open.
  int? get windowId => _id;

  Map<String, Object?> _frames() {
    final raw = ref.read(sharedPreferencesProvider).getString(kTerminalWindowFrames);
    if (raw == null) return {};
    try {
      final decoded = jsonDecode(raw);
      return decoded is Map<String, dynamic> ? decoded : {};
    } on FormatException {
      return {};
    }
  }

  ui.Rect? _kept() {
    final v = _frames()[kAiWindowFrameKind];
    if (v is! List || v.length != 4 || !v.every((n) => n is num)) return null;
    final n = [for (final x in v) (x as num).toDouble()];
    return ui.Rect.fromLTWH(n[0], n[1], n[2], n[3]);
  }

  /// Keeps where window [id] is now (nothing where it is gone or minimised).
  Future<void> _keep(ViewWindows w, int id) async {
    final frame = await w.frame(id);
    if (frame == null || frame.width < 200 || frame.height < 150) return;
    final all = _frames();
    final now = [frame.left, frame.top, frame.width, frame.height];
    final was = all[kAiWindowFrameKind];
    // The watch asks every 2 s: write only when the window really moved.
    if (was is List && was.length == 4 && List.generate(4, (i) => was[i] == now[i]).every((same) => same)) return;
    all[kAiWindowFrameKind] = now;
    await ref.read(sharedPreferencesProvider).setString(kTerminalWindowFrames, jsonEncode(all));
  }

  /// Opens the panel in a window of its own; the window it has comes to the front. False where it
  /// could not be opened: the panel stays in the dock.
  Future<bool> popOut() async {
    final w = ref.read(aiViewWindowsProvider);
    if (w == null || _busy) return false;
    if (_id != null) {
      await bringForward();
      return true;
    }
    _busy = true;
    popOutError = null;
    int? made;
    try {
      final frame = aiWindowFrameOnScreen(_kept(), await w.monitors());
      final (id, view) = await w.open(frame: frame);
      made = id;
      _id = id;
      _windows = w;
      w.closeRequestedOf[id] = dockBack;
      w.show(id, view, AiWindowApp(windows: w));
      // The window's panel is on screen (and counted) before the dock's goes.
      await _frameDrawn();
      state = true;
      ref.read(mcpQuestionWindowProvider.notifier).state = (
        context: () => homeContext,
        focused: () => ref.read(aiWindowFocusedProvider)(id),
        forward: bringForward,
      );
      await w.place(id, frame, kInAppAiName);
      _watch = Timer.periodic(watchEvery, (_) => unawaited(_keep(w, id)));
      AppLogger.info('Opened the AI panel in window $id');
      return true;
    } catch (e, stack) {
      AppLogger.error('The AI panel\'s window could not be opened', e, stack);
      popOutError = e;
      _gone();
      if (made != null) {
        try {
          await w.close(made);
        } catch (_) {}
      }
      return false;
    } finally {
      _busy = false;
    }
  }

  /// The window comes to the front, where it is open.
  Future<void> bringForward() async {
    final id = _id, w = _windows;
    if (id == null || w == null) return;
    try {
      await w.focus(id);
    } catch (_) {}
  }

  /// The window is no longer the panel's place: its questions are the main window's again.
  void _gone() {
    _id = null;
    _watch?.cancel();
    _watch = null;
    state = false;
    ref.read(mcpQuestionWindowProvider.notifier).state = null;
  }

  /// The panel back in the dock (opened if it was closed meanwhile): its window closes, the main
  /// window comes forward and the terminal in front takes the keyboard. Nothing where it has no
  /// window. In focus mode it ends focus mode, as a dock opened in focus mode does
  /// (listenRightDocksTakeTurns): the dock is where its questions are seen.
  Future<void> dockBack() async {
    final id = _id, w = _windows;
    if (id == null || w == null) return;
    w.closeRequestedOf.remove(id);
    _id = null;
    await _keep(w, id);
    _gone();
    if (ref.read(focusModeProvider)) ref.read(focusModeProvider.notifier).state = false;
    ref.read(aiPanelOpenProvider.notifier).state = true;
    // The dock's panel is on screen (and counted) before the window's goes.
    await _frameDrawn();
    await w.close(id);
    await ref.read(aiMainWindowForwardProvider)();
    ref.read(terminalKeyboardAskProvider.notifier).state++;
  }

  /// The window closes with nothing brought back (the profile changing).
  Future<void> closeWindow() async {
    final id = _id, w = _windows;
    if (id == null || w == null) return;
    _id = null;
    await _keep(w, id);
    _gone();
    await w.close(id);
  }

  static Future<void> _frameDrawn() async {
    WidgetsBinding.instance.scheduleFrame();
    try {
      await WidgetsBinding.instance.endOfFrame.timeout(const Duration(seconds: 1));
    } catch (_) {
      // No frame came: nothing was waiting to be drawn.
    }
  }
}

/// What the AI panel's window draws: the main window's theme and language as they are now, the app
/// lock's cover over all of it, and the panel with its header, whose last button docks it back.
class AiWindowApp extends ConsumerWidget {
  const AiWindowApp({super.key, required this.windows});

  final ViewWindows windows;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = ref.watch(appThemeProvider);
    final accent = ref.watch(customAccentColorProvider);
    final locale = ref.watch(appLocaleProvider);
    return secondaryWindowApp(
      title: kInAppAiName,
      localeName: locale?.toString(),
      theme: theme.colorScheme.toJson(),
      accent: accent?.toARGB32(),
      over: (context, child) => PopOutWindowGuard(locked: windows.locked, onActivity: windows.onActivity, child: child),
      home: const AiWindowHome(),
    );
  }
}

/// The panel in its window: the dock's header (New conversation; Dock it back where the dock has
/// its X) over the same panel.
class AiWindowHome extends ConsumerStatefulWidget {
  const AiWindowHome({super.key});

  @override
  ConsumerState<AiWindowHome> createState() => _AiWindowHomeState();
}

class _AiWindowHomeState extends ConsumerState<AiWindowHome> {
  late final AiWindowController _controller;

  @override
  void initState() {
    super.initState();
    // The questions asked while the panel is here come up here (under this window's navigator).
    _controller = ref.read(aiWindowProvider.notifier)..homeContext = context;
  }

  @override
  void dispose() {
    if (identical(_controller.homeContext, context)) _controller.homeContext = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return Material(
      color: AppColors.v3Surface,
      child: LayoutBuilder(
        builder: (context, box) => DockPanel(
          width: box.maxWidth,
          title: kInAppAiName,
          onClose: () => unawaited(ref.read(aiWindowProvider.notifier).dockBack()),
          closeIcon: LucideIcons.arrowLeftToLine,
          closeTooltip: l10n.aiDockBack,
          closeKey: const ValueKey('ai-dock-back'),
          headerAction: const AiNewConversationButton(),
          child: const AiPanel(),
        ),
      ),
    );
  }
}

/// In the dock while the panel is in its window: that it is, and Dock it back. Nothing takes the
/// keyboard here: focus asked for in the main window's view would pull it over the new window.
class AiInItsOwnWindow extends ConsumerWidget {
  const AiInItsOwnWindow({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(LucideIcons.appWindow, size: 26, color: AppColors.v3AccentInk),
            const SizedBox(height: 12),
            Text(
              l10n.aiInOwnWindow,
              key: const ValueKey('ai-in-own-window'),
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: AppColors.v3TextPrimary),
            ),
            const SizedBox(height: 14),
            FilledButton.icon(
              key: const ValueKey('ai-dock-back-here'),
              onPressed: () => unawaited(ref.read(aiWindowProvider.notifier).dockBack()),
              icon: const Icon(LucideIcons.arrowLeftToLine, size: 16),
              label: Text(l10n.aiDockBack),
            ),
          ],
        ),
      ),
    );
  }
}
