import 'dart:async';

import 'package:flutter/gestures.dart' show DragStartBehavior;
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart' show SchedulerBinding, SchedulerPhase;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:zestssh/features/ai/ai_conversation.dart';
import 'package:zestssh/features/ai/ai_provider.dart';
import 'package:zestssh/features/ai/ai_settings.dart';
import 'package:zestssh/features/mcp/mcp_in_app_mode.dart';
import 'package:zestssh/features/mcp/mcp_protocol.dart' show kInAppAiName;
import 'package:zestssh/features/mcp/mcp_requests.dart';
import 'package:zestssh/features/mcp/mcp_scopes.dart';
import 'package:zestssh/features/mcp/command_host_parts.dart' show hostProducesPartOf;
import 'package:zestssh/features/mcp/widgets/mcp_dialogs.dart' show McpCommandBox;
import 'package:zestssh/features/mcp/widgets/mcp_settings_parts.dart' show mcpScopeWords, showMcpScopeDialog;
import 'package:zestssh/features/scripting/host_scope.dart';
import 'package:zestssh/features/ai/widgets/ai_markdown.dart';
import 'package:zestssh/features/ai/widgets/ai_room_apps.dart';
import 'package:zestssh/features/ai/widgets/ai_room_waiting.dart';
import 'package:zestssh/features/ai/widgets/ai_settings_parts.dart'
    show aiFailureWords, aiHasAccess, aiProfileShown, aiUseProfile;
import 'package:zestssh/features/ai/widgets/ai_window.dart'
    show AiInItsOwnWindow, aiPopOutOfferedProvider, aiWindowProvider;
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/models/redactable.dart';
import 'package:xterm/xterm.dart' show TerminalResizeHold;
import 'package:zestssh/providers/core_providers.dart' show sharedPreferencesProvider;
import 'package:zestssh/providers/purchase_providers.dart' show isProProvider;
import 'package:zestssh/providers/settings_jump_provider.dart';
import 'package:zestssh/providers/settings_providers.dart' show recordingModeProvider;
import 'package:zestssh/router/routes.dart';
import 'package:zestssh/utils/platform_utils.dart' show desktopShellInUse, isDesktopPlatform, isTouchLayout;
import 'package:zestssh/providers/terminal_providers.dart' show activeSessionsProvider;
import 'package:zestssh/theme/app_colors.dart';
import 'package:zestssh/theme/zest_tokens.dart';
import 'package:zestssh/ui/screens/help/support_setup_collect.dart' show sessionIdInFront;
import 'package:zestssh/ui/widgets/copy_details_button.dart';
import 'package:zestssh/ui/widgets/paste_question.dart' show pasteLineBreaks, showPasteQuestion;
import 'package:zestssh/ui/widgets/terminal_paste.dart' show pasteTextIntoTerminal;
import 'package:zestssh/ui/widgets/top_snackbar.dart' show showTopSnackBar;
import 'package:zestssh/ui/widgets/dock_panel.dart';
import 'package:zestssh/ui/widgets/recording_masked_controller.dart';
import 'package:zestssh/ui/widgets/redacted_text.dart';
import 'package:zestssh/ui/widgets/zest_button.dart';
import 'package:zestssh/ui/widgets/zest_pressable.dart' show minTapTarget;
import 'package:zestssh/ui/widgets/zest_sheet.dart';
import 'package:zestssh/theme/ui_density.dart';

// The in-app AI's panel (5.0): beside the terminal on a computer (a dock, as the Help panel), a sheet
// on a phone. A conversation with what the person attached; each tool call a card that answers the
// same question the MCP queue asks (Allow or Deny), then shows its result; the limits under it.
// Hosts, commands and what the AI read follow recording mode, as the rest of the app, but for a
// question that is open: what the person is asked to allow is shown as it is (the command, the host,
// the script's name), as the dialog for other AI apps shows it. A stand-in beside Allow would have
// them allow what they never saw.

/// Whether the AI dock is open beside the terminal (a computer).
final aiPanelOpenProvider = StateProvider<bool>((ref) => false);

/// Text the person had selected in the terminal in front when they opened the panel, offered as an
/// attachment: its chip is off until they choose it for a message, with what would go shown beside
/// it. It is dropped when the panel closes and by New conversation, so text selected earlier never
/// waits for a later message.
final aiPendingSelectionProvider = StateProvider<String?>((ref) => null);

/// What is written in the panel's box and not sent yet, while a panel is on screen: the panel that
/// takes over (the dock's moving to its window of its own, 5.3, or back) starts with it.
final aiDraftProvider = StateProvider<String>((ref) => '');

/// The width of the AI dock until the person drags its edge (5.2: it is kept, [kAiDockWidthKey]).
const kAiDockWidth = 420.0;

/// The narrowest and widest the AI dock can be dragged. However wide it was left, it never takes more
/// than [kAiDockMaxShare] of the window, so what it sits beside keeps room.
const kAiDockMinWidth = 340.0;
const kAiDockMaxWidth = 900.0;
const kAiDockMaxShare = 0.6;

/// Where the AI dock's width is kept (a layout choice: Reset all settings puts it back).
const kAiDockWidthKey = 'ai_dock_width';

/// The AI dock's width as kept, within its bounds.
final aiDockWidthProvider = StateProvider<double>((ref) {
  final kept = ref.read(sharedPreferencesProvider).getDouble(kAiDockWidthKey) ?? kAiDockWidth;
  return kept.clamp(kAiDockMinWidth, kAiDockMaxWidth).toDouble();
});

/// The width the dock is drawn at in a window [windowWidth] wide when [wanted] was chosen.
double aiDockShownWidth(double wanted, double windowWidth) {
  final most = (windowWidth * kAiDockMaxShare).clamp(0.0, kAiDockMaxWidth).toDouble();
  return wanted.clamp(kAiDockMinWidth, kAiDockMaxWidth).clamp(0.0, most).toDouble();
}

/// The panel as a dock beside the terminal (a computer). Its left edge is a grip: dragging it makes
/// the dock wider or narrower, and the width is kept for the next time it opens.
class AiDock extends ConsumerStatefulWidget {
  const AiDock({super.key});

  @override
  ConsumerState<AiDock> createState() => _AiDockState();
}

class _AiDockState extends ConsumerState<AiDock> {
  double? _fromX;
  double _fromWidth = 0;

  void _start(DragStartDetails d, double shown) {
    // The terminals keep their rows and columns until the drag ends, as for the files dock: each new
    // size lays out every line of their scrollback again.
    if (_fromX == null) TerminalResizeHold.hold();
    _fromX = d.globalPosition.dx;
    _fromWidth = shown;
  }

  void _update(DragUpdateDetails d, double most) {
    final from = _fromX;
    if (from == null) return;
    // The dock grows as its edge moves left, away from it.
    final next = (_fromWidth + from - d.globalPosition.dx).clamp(kAiDockMinWidth, most < kAiDockMinWidth ? kAiDockMinWidth : most);
    ref.read(aiDockWidthProvider.notifier).state = next.toDouble();
  }

  void _end() {
    if (_fromX == null) return;
    _fromX = null;
    TerminalResizeHold.release();
    unawaited(ref.read(sharedPreferencesProvider).setDouble(kAiDockWidthKey, ref.read(aiDockWidthProvider)));
  }

  @override
  void dispose() {
    if (_fromX != null) TerminalResizeHold.release();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final windowWidth = MediaQuery.sizeOf(context).width;
    final most = (windowWidth * kAiDockMaxShare).clamp(0.0, kAiDockMaxWidth).toDouble();
    final shown = aiDockShownWidth(ref.watch(aiDockWidthProvider), windowWidth);
    final inWindow = ref.watch(aiWindowProvider);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        MouseRegion(
          cursor: SystemMouseCursors.resizeColumn,
          child: GestureDetector(
            key: const ValueKey('ai-dock-grip'),
            behavior: HitTestBehavior.opaque,
            dragStartBehavior: DragStartBehavior.down,
            onHorizontalDragStart: (d) => _start(d, shown),
            onHorizontalDragUpdate: (d) => _update(d, most),
            onHorizontalDragEnd: (_) => _end(),
            onHorizontalDragCancel: _end,
            // A 6px hit area; the dock draws its own hairline on this edge.
            child: const SizedBox(width: 6, height: double.infinity),
          ),
        ),
        DockPanel(
          width: shown,
          title: kInAppAiName,
          onClose: () => ref.read(aiPanelOpenProvider.notifier).state = false,
          // In its window of its own (5.3), the panel's buttons are there: here only that it is, with
          // Dock it back.
          headerAction: inWindow
              ? null
              : Row(mainAxisSize: MainAxisSize.min, children: [
                  if (ref.watch(aiPopOutOfferedProvider)) const _PopOutButton(),
                  const AiNewConversationButton(),
                ]),
          child: inWindow ? const AiInItsOwnWindow() : const AiPanel(),
        ),
      ],
    );
  }
}

/// Opens the panel as a sheet (a phone), with [selection] offered as an attachment.
Future<void> showAiSheet(BuildContext context, WidgetRef ref, {String? selection}) {
  if (selection != null && selection.trim().isNotEmpty) ref.read(aiPendingSelectionProvider.notifier).state = selection;
  return showZestSheet<void>(
    context: context,
    useRootNavigator: true,
    child: FractionallySizedBox(
      heightFactor: 0.9,
      child: Material(
        color: AppColors.v3Surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(16)),
        clipBehavior: Clip.antiAlias,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 8, 4),
              child: Row(
                children: [
                  Icon(LucideIcons.sparkles, size: 16, color: AppColors.accentInk),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(kInAppAiName,
                        style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: AppColors.v3TextPrimary)),
                  ),
                  const AiNewConversationButton(),
                  IconButton(
                    icon: Icon(LucideIcons.x, size: 18, color: AppColors.v3TextSecondary),
                    onPressed: () => Navigator.of(context, rootNavigator: true).maybePop(),
                    tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
                  ),
                ],
              ),
            ),
            const Expanded(child: AiPanel()),
          ],
        ),
      ),
    ),
  );
}

/// Pop out (5.3): the panel in a window of its own, which can sit on another monitor.
class _PopOutButton extends ConsumerWidget {
  const _PopOutButton();

  @override
  Widget build(BuildContext context, WidgetRef ref) => IconButton(
        key: const ValueKey('ai-pop-out'),
        tooltip: AppLocalizations.of(context)!.aiPopOut,
        icon: Icon(LucideIcons.externalLink, size: 16, color: AppColors.v3TextSecondary),
        onPressed: () => unawaited(_popOut(context, ref)),
      );

  /// A window that could not be opened is said: the panel only stayed where it was.
  Future<void> _popOut(BuildContext context, WidgetRef ref) async {
    final window = ref.read(aiWindowProvider.notifier);
    if (await window.popOut() || !context.mounted) return;
    final error = window.popOutError;
    if (error == null) return;
    showTopSnackBar(context, AppLocalizations.of(context)!.textEditorCouldNotOpenWindow, isError: true, details: '$error');
  }
}

/// New conversation, in the panel's header (the dock's, the sheet's, its window's).
class AiNewConversationButton extends ConsumerWidget {
  const AiNewConversationButton({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final empty = ref.watch(aiConversationProvider.select((c) => c.items.isEmpty));
    return IconButton(
      key: const ValueKey('ai-new'),
      tooltip: l10n.aiPanelNew,
      icon: Icon(LucideIcons.messageSquarePlus, size: 16, color: AppColors.v3TextSecondary),
      onPressed: empty
          ? null
          : () {
              ref.read(aiPendingSelectionProvider.notifier).state = null;
              ref.read(aiConversationProvider.notifier).clear();
            },
    );
  }
}

/// The conversation and its box. Squeezed only: the free plan sees made-up examples and the upgrade.
class AiPanel extends ConsumerStatefulWidget {
  const AiPanel({super.key});

  @override
  ConsumerState<AiPanel> createState() => _AiPanelState();
}

class _AiPanelState extends ConsumerState<AiPanel> {
  final _input = RecordingMaskedController();
  final _scroll = ScrollController();
  final _focus = FocusNode();
  late final StateController<int> _shown;
  late final StateController<String?> _pendingSelection;
  bool _attachSession = false;

  /// The session [_attachSession] was ticked for.
  String? _attachSessionId;

  /// Whether the selection offered goes with the next message: only once the person chose it.
  bool _attachSelection = false;

  @override
  void initState() {
    super.initState();
    // While a panel is on screen, its questions are answered on its cards.
    _shown = ref.read(inAppQuestionsShownProvider.notifier);
    _pendingSelection = ref.read(aiPendingSelectionProvider.notifier);
    _draft = ref.read(aiDraftProvider.notifier);
    // What was being written in the panel this one takes over from (the dock's, moving to its window
    // or back), kept as it is written.
    _input.text = _draft.state;
    _input.addListener(_keepDraft);
    WidgetsBinding.instance.addPostFrameCallback((_) => _shown.state++);
  }

  late final StateController<String> _draft;

  void _keepDraft() {
    if (_draft.state != _input.text) _draft.state = _input.text;
  }

  @override
  void dispose() {
    final shown = _shown;
    final pending = _pendingSelection;
    final draft = _draft;
    Future.microtask(() {
      try {
        shown.state--;
        // The last panel closed: a selection that was offered and not sent is not kept for later,
        // nor what was being written. (A panel moving to its window or back hands them over: the
        // other is on screen by then.)
        if (shown.state <= 0) {
          pending.state = null;
          draft.state = '';
        }
      } catch (_) {}
    });
    _input.removeListener(_keepDraft);
    _input.dispose();
    _scroll.dispose();
    _focus.dispose();
    super.dispose();
  }

  /// How close to the bottom (logical pixels) the view still counts as at the bottom.
  static const _followWithin = 48.0;

  /// Whether the view follows the answer as it streams: true while it is at (or within
  /// [_followWithin] of) the bottom; false once the person scrolls up to read, until they come back
  /// down or press Jump to latest.
  bool _follow = true;

  void _onScroll() {
    if (!_scroll.hasClients) return;
    final p = _scroll.position;
    final near = p.maxScrollExtent - p.pixels <= _followWithin;
    if (near == _follow) return;
    // A notification can come while the list is laid out: the change is made once the frame is done.
    if (SchedulerBinding.instance.schedulerPhase == SchedulerPhase.persistentCallbacks) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _onScroll();
      });
    } else {
      setState(() => _follow = near);
    }
  }

  /// Follows the end of the conversation, but only while the person has not scrolled away from it.
  /// [force] (their own message sent, Jump to latest) goes down and follows again.
  void _toEnd({bool force = false, int again = 6}) {
    if (force) _follow = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_follow || !_scroll.hasClients) return;
      _scroll.jumpTo(_scroll.position.maxScrollExtent);
      // A long list only measures its last items once it is there: the end moved (or was
      // guessed too far), go again.
      if (again > 0) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (_follow && _scroll.hasClients && (_scroll.position.maxScrollExtent - _scroll.position.pixels).abs() > 0.5) {
            _toEnd(again: again - 1);
          }
        });
      }
    });
  }

  void _jumpToLatest() {
    if (!_scroll.hasClients) return;
    final end = _scroll.position.maxScrollExtent;
    setState(() => _follow = true);
    if (MediaQuery.disableAnimationsOf(context)) {
      _scroll.jumpTo(end);
    } else {
      // Then settled on the real end (the one aimed at was a guess while the list measured itself).
      _scroll.animateTo(end, duration: const Duration(milliseconds: 200), curve: Curves.easeOut).then((_) {
        if (mounted) _toEnd();
      });
    }
  }

  ({String id, String label, Redactable host})? _front() {
    final id = sessionIdInFront(ref);
    if (id == null) return null;
    final s = ref.read(activeSessionsProvider)[id];
    if (s == null || s.connectionId == null) return null;
    return (id: id, label: s.connectionLabel, host: Redactable.host(s.connectionLabel));
  }

  /// A tool call's question is open: the conversation waits for the person, not for the AI.
  static bool _waitsForPerson(AiChat chat) => chat.items.any((i) =>
      i is AiToolItem && i.card.state == AiToolCardState.asking && (i.card.question?.isOpen ?? false));

  /// Whether the session in front goes with the next message: ticked, and still the session it
  /// was ticked for. It stays ticked from one message to the next; another session coming to the
  /// front unticks it, so a terminal the person did not choose is never sent.
  bool _sessionAttached(({String id, String label, Redactable host})? front) =>
      _attachSession && front != null && front.id == _attachSessionId;

  /// Whether Send has something to send: words in the box, or the terminal selection whose chip
  /// is on. An empty box sends nothing (a host ticked alone is not a question).
  bool _hasPrompt(String? selection) =>
      _input.text.trim().isNotEmpty || (_attachSelection && selection != null && selection.trim().isNotEmpty);

  Future<void> _send() async {
    if (!_hasPrompt(ref.read(aiPendingSelectionProvider))) return;
    final chat = ref.read(aiConversationProvider.notifier);
    final attached = <AiAttachment>[];
    final front = _front();
    if (_sessionAttached(front)) {
      attached.add(AiSessionAttachment(sessionId: front!.id, hostName: front.label));
    }
    final selection = ref.read(aiPendingSelectionProvider);
    if (_attachSelection && selection != null && selection.trim().isNotEmpty) {
      attached.add(AiSelectionAttachment(selection));
    }
    final text = _input.text;
    if (text.trim().isEmpty && attached.isEmpty) return;
    _input.clear();
    // The session stays attached for the next message (it is asked about one host for a while);
    // a selection was that text, sent once.
    setState(() => _attachSelection = false);
    if (attached.any((a) => a is AiSelectionAttachment)) ref.read(aiPendingSelectionProvider.notifier).state = null;
    // Their own message: down to it, following again.
    _toEnd(force: true);
    await chat.send(text, attached: attached);
    _toEnd();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    ref.maskWhileRecording([_input]);
    final settings = ref.watch(aiSettingsProvider);
    final hints = ref.watch(aiKeyHintsProvider).valueOrNull ?? const {};
    final access = aiHasAccess(settings, hints);
    final setUp = settings.model.isNotEmpty && access;
    final chat = ref.watch(aiConversationProvider);
    ref.listen(aiConversationProvider.select((c) => c.revision), (_, _) => _toEnd());
    final front = _front();
    final selection = ref.watch(aiPendingSelectionProvider);
    // Other text is offered (or none any more): what was chosen was chosen for the text before.
    ref.listen(aiPendingSelectionProvider, (_, _) {
      if (_attachSelection) setState(() => _attachSelection = false);
    });

    final tab = isDesktopPlatform ? ref.watch(aiRoomTabProvider) : AiRoomTab.chat;
    return Column(
      children: [
        // Chat and MCP server (a computer only: other AI apps reach ZestSSH there).
        if (isDesktopPlatform) const AiRoomTabs(),
        // Another AI app's question waiting for the person (5.2), answered with Review in its dialog.
        const AiRoomWaiting(),
        if (tab == AiRoomTab.apps)
          const Expanded(child: AiRoomApps())
        else ...[
          Expanded(
            child: chat.items.isEmpty
                ? _Empty(
                    setUp: setUp,
                    access: access,
                    front: front,
                    onStarter: front == null ? null : (words) => _start(words, front),
                  )
                : Stack(children: [
                    Positioned.fill(child: NotificationListener<ScrollNotification>(onNotification: (n) {if (n.depth == 0) _onScroll();return false;}, child: ListView.builder(
                    key: const ValueKey('ai-conversation'),
                    controller: _scroll,
                    padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
                    // (No "working" mark under a card that waits for the person: nothing is working.)
                    itemCount: chat.items.length + (chat.running && !_waitsForPerson(chat) ? 1 : 0),
                    itemBuilder: (context, i) {
                      if (i == chat.items.length) {
                        // The model writing a tool's call (a long script is a long wait): said which.
                        final last = chat.items.last;
                        final tool = last is AiAnswerItem ? last.preparing : null;
                        return _Working(label: tool == null ? null : aiToolTitle(l10n, tool));
                      }
                      return Padding(
                        padding: const EdgeInsets.only(bottom: 10),
                        child: _item(context, l10n, chat, chat.items[i], front),
                      );
                    },
                  ))),
                    if (!_follow)
                      Positioned(
                        bottom: 8,
                        left: 0,
                        right: 0,
                        child: Center(
                          child: Semantics(
                            button: true,
                            label: l10n.aiPanelJumpToLatest,
                            excludeSemantics: true,
                            child: Material(
                              color: AppColors.v3Elevated,
                              shape: StadiumBorder(side: BorderSide(color: AppColors.v3BorderDefault)),
                              child: InkWell(
                                key: const ValueKey('ai-jump-latest'),
                                customBorder: const StadiumBorder(),
                                onTap: _jumpToLatest,
                                child: ConstrainedBox(
                                  constraints: const BoxConstraints(minHeight: 44, minWidth: 44),
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(horizontal: 14),
                                    child: Row(mainAxisSize: MainAxisSize.min, children: [
                                      Icon(LucideIcons.arrowDown, size: 14, color: AppColors.v3TextPrimary),
                                      const SizedBox(width: 6),
                                      Text(l10n.aiPanelJumpToLatest,
                                          style: TextStyle(fontSize: 12, color: AppColors.v3TextPrimary)),
                                    ]),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                  ]),
          ),
          // No box to type in before there is an AI to send it to; a conversation already on screen
          // (its key taken away since) keeps it, turned off.
          if (setUp || chat.items.isNotEmpty)
            _composer(context, l10n, chat, settings, setUp, front, selection)
          // The profile in use has no key yet, and there are others: the way back to them stays.
          else if (ref.watch(aiProfilesProvider).length > 1)
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 6, 10, 8),
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: AiRoomControls(settings: settings),
              ),
            ),
        ],
      ],
    );
  }

  /// A starter chosen (5.2): its words in the box and the host in front ticked to go with them,
  /// both shown; nothing is sent until the person sends it.
  void _start(String words, ({String id, String label, Redactable host}) front) {
    _input.text = words;
    _input.selection = TextSelection.collapsed(offset: words.length);
    setState(() {
      _attachSession = true;
      _attachSessionId = front.id;
    });
    _focus.requestFocus();
  }

  /// The message box: one card with what goes with the message, the text and Send or Stop; under it
  /// the hosts the AI may use, what it may do and which model answers, each a press away, and how
  /// much of the conversation's room is used once some is. Enter sends on a computer (Shift+Enter is
  /// a new line); a phone's Enter is a new line, as its keyboard says.
  Widget _composer(BuildContext context, AppLocalizations l10n, AiChat chat, AiSettings settings, bool setUp,
      ({String id, String label, Redactable host})? front, String? selection) {
    final offered = selection != null && selection.trim().isNotEmpty;
    final canType = setUp && !chat.tokenCapReached;
    final touch = isTouchLayout;
    final used = (chat.usage.total * 100 / kAiMaxTokensPerConversation).clamp(0, 100).floor();
    final usage = l10n.aiPanelUsage(
      chat.toolCallsThisTurn,
      kAiMaxToolCallsPerTurn,
      _count(context, chat.usage.total),
      _count(context, kAiMaxTokensPerConversation),
    );
    final field = Semantics(label: l10n.aiPanelInputHint, child: TextField(
      key: const ValueKey('ai-input'),
      controller: _input,
      focusNode: _focus,
      enabled: canType,
      minLines: 1,
      maxLines: 6,
      keyboardType: TextInputType.multiline,
      textInputAction: touch ? TextInputAction.newline : null,
      style: TextStyle(fontSize: 13, color: AppColors.v3TextPrimary),
      decoration: InputDecoration(
        isDense: true,
        hintText: l10n.aiPanelInputHint,
        // No line and no fill of its own in any state: the card around it is the box.
        filled: false,
        border: InputBorder.none,
        enabledBorder: InputBorder.none,
        focusedBorder: InputBorder.none,
        disabledBorder: InputBorder.none,
        errorBorder: InputBorder.none,
        focusedErrorBorder: InputBorder.none,
        contentPadding: const EdgeInsets.symmetric(vertical: 6),
      ),
    ));
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(10, 6, 10, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            ListenableBuilder(
              listenable: _focus,
              builder: (context, child) => Container(
                key: const ValueKey('ai-composer'),
                padding: const EdgeInsets.fromLTRB(10, 8, 8, 8),
                decoration: BoxDecoration(
                  color: AppColors.v3Surface,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: _focus.hasFocus ? AppColors.brandOrange.withValues(alpha: 0.7) : AppColors.v3BorderSubtle,
                    width: _focus.hasFocus ? 1.5 : 1,
                  ),
                ),
                child: child,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (front != null || offered) ...[
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        if (front != null)
                          FilterChip(
                            key: const ValueKey('ai-attach-session'),
                            visualDensity: VisualDensity.compact,
                            avatar: Icon(LucideIcons.terminalSquare, size: 14, color: AppColors.v3TextSecondary),
                            label: Text(l10n.aiPanelAttachSession(front.host.displayIn(ref)), style: const TextStyle(fontSize: 12)),
                            selected: _sessionAttached(front),
                            onSelected: (v) => setState(() {
                              _attachSession = v;
                              _attachSessionId = v ? front.id : null;
                            }),
                          ),
                        if (offered)
                          FilterChip(
                            key: const ValueKey('ai-attach-selection'),
                            visualDensity: VisualDensity.compact,
                            avatar: Icon(LucideIcons.textSelect, size: 14, color: AppColors.v3TextSecondary),
                            label: Text(l10n.aiPanelAttachSelection, style: const TextStyle(fontSize: 12)),
                            selected: _attachSelection,
                            onSelected: (v) => setState(() => _attachSelection = v),
                          ),
                      ],
                    ),
                    if (offered) ...[
                      const SizedBox(height: 6),
                      _SelectionPreview(selection),
                    ],
                    const SizedBox(height: 4),
                  ],
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Expanded(
                        child: touch
                            ? field
                            : CallbackShortcuts(
                                bindings: {
                                  const SingleActivator(LogicalKeyboardKey.enter): () {
                                    if (!chat.running && canType) unawaited(_send());
                                  },
                                },
                                child: field,
                              ),
                      ),
                      const SizedBox(width: 8),
                      chat.running
                          ? _RoundButton(
                              key: const ValueKey('ai-stop'),
                              icon: LucideIcons.square,
                              label: l10n.aiPanelStop,
                              filled: false,
                              onPressed: () => ref.read(aiConversationProvider.notifier).stop(),
                            )
                          // Turned off while there is nothing to send (5.5.4): it follows the box.
                          : ListenableBuilder(
                              listenable: _input,
                              builder: (context, _) => _RoundButton(
                                key: const ValueKey('ai-send'),
                                icon: LucideIcons.arrowUp,
                                label: l10n.aiPanelSend,
                                filled: true,
                                onPressed: canType && _hasPrompt(selection) ? _send : null,
                              ),
                            ),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(height: 4),
            AiRoomControls(
              settings: settings,
              // How much of the conversation's room is used and the tool calls of this message, once
              // there are any; the whole of it in words on hover and for a screen reader.
              trailing: chat.usage.total == 0 && chat.toolCallsThisTurn == 0
                  ? null
                  : Tooltip(
                      message: usage,
                      child: Padding(
                        key: const ValueKey('ai-usage'),
                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                        child: Text(
                          // Plain words, not two bare numbers to guess at (5.5.4).
                          l10n.aiPanelUsagePill(used, chat.toolCallsThisTurn, kAiMaxToolCallsPerTurn),
                          semanticsLabel: usage,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 11.5, color: AppColors.v3TextTertiary),
                        ),
                      ),
                    ),
            ),
          ],
        ),
      ),
    );
  }

  static String _count(BuildContext context, int n) {
    final s = n.toString();
    final out = StringBuffer();
    for (var i = 0; i < s.length; i++) {
      if (i > 0 && (s.length - i) % 3 == 0) out.write(',');
      out.write(s[i]);
    }
    return out.toString();
  }

  Widget _item(BuildContext context, AppLocalizations l10n, AiChat chat, AiItem item,
          ({String id, String label, Redactable host})? front) =>
      switch (item) {
        AiUserItem() => _UserBubble(item),
        AiAnswerItem() => _Answer(
            item,
            done: !(chat.running && identical(item, chat.items.last)),
            pasteTo: front == null ? null : (id: front.id, host: front.host),
          ),
        AiToolItem(:final card) => AiToolCardView(card: card, key: ValueKey('ai-card-${card.id}')),
        AiNoticeItem() => _Notice(item, canRetry: chat.canRetry && identical(item, chat.items.last)),
      };
}

/// What attaching the selection would send: its start, as it is, and its length (of what is sent: a
/// selection longer than [AiSelectionAttachment.max] is cut there). Shown before the person chooses
/// its chip, so that they choose knowing what goes to the provider.
class _SelectionPreview extends ConsumerWidget {
  const _SelectionPreview(this.selection);

  final String selection;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    // In recording mode only the length is shown: a selection can hold what no masking of names and
    // addresses catches (a token, a password a host printed), and the screen is being recorded.
    final recording = ref.watch(recordingModeProvider);
    final sent =
        selection.length > AiSelectionAttachment.max ? selection.substring(0, AiSelectionAttachment.max) : selection;
    final start = sent.trimLeft();
    return Container(
      key: const ValueKey('ai-selection-preview'),
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(8, 6, 8, 6),
      decoration: BoxDecoration(
        color: AppColors.v3Background,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: AppColors.v3BorderSubtle),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(l10n.mcpRunLength(sent.length), style: TextStyle(fontSize: 11, color: AppColors.v3TextTertiary)),
          const SizedBox(height: 2),
          if (!recording)
            Text(
              start.length > 400 ? start.substring(0, 400) : start,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontFamily: 'JetBrainsMono', fontSize: 11.5, height: 1.35, color: AppColors.v3TextSecondary),
            ),
        ],
      ),
    );
  }
}

/// Under the message box: the hosts the in-app AI may use (pressed: the same choice as on Settings >
/// AI), what it may do without asking, and the model that answers (pressed: Settings > AI, or the
/// profile menu where there are several); then [trailing]. A compatible service is named by its
/// address, masked in recording mode like a host.
class AiRoomControls extends ConsumerWidget {
  const AiRoomControls({super.key, required this.settings, this.trailing});

  final AiSettings settings;
  final Widget? trailing;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final provider =
        settings.kind.typedAddress ? Redactable.host(settings.providerName).displayIn(ref) : settings.providerName;
    final scope = ref.watch(mcpScopesProvider)[kInAppAiName] ?? const HostScope.none();
    final profiles = ref.watch(aiProfilesProvider);
    // (Saved AI profiles are Squeezed's: on the free plan the pill opens Settings > AI.)
    final several = profiles.length > 1 && ref.watch(isProProvider);
    // A named profile by its name with the model; else the model alone, its provider on hover.
    final named = settings.profileName.isEmpty ? null : Redactable.freeText(settings.profileName).displayIn(ref);
    final mode = ref.watch(aiPermissionModeProvider);
    return Wrap(
      key: const ValueKey('ai-context'),
      spacing: 2,
      runSpacing: 2,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        _RoomPill(
          key: const ValueKey('ai-room-hosts'),
          icon: LucideIcons.network,
          label: mcpScopeWords(l10n, scope),
          tooltip: l10n.mcpScopeTitle(kInAppAiName),
          // No host yet: it can answer, and do nothing. Said where it is put right.
          tone: scope.kind == HostScopeKind.none ? AppColors.v3Warning : null,
          onTap: () => unawaited(showMcpScopeDialog(context, ref, kInAppAiName, name: kInAppAiName)),
        ),
        Builder(
          // (Its own context: the menu opens at the pill.)
          builder: (pill) => _RoomPill(
            key: const ValueKey('ai-room-mode'),
            icon: aiModeIcon(mode),
            label: aiModeWords(l10n, mode),
            tooltip: l10n.aiModeTitle(kInAppAiName),
            // Reading without asking is the one choice that asks less than before: it stands out.
            tone: mode == AiPermissionMode.readsOnItsOwn ? AppColors.v3Warning : null,
            onTap: () => unawaited(_modeMenu(pill, ref)),
          ),
        ),
        Builder(
          builder: (pill) => _RoomPill(
            key: const ValueKey('ai-room-model'),
            icon: LucideIcons.sparkles,
            label: [?named, if (settings.model.isNotEmpty) settings.model else if (named == null) provider].join(' · '),
            tooltip: '$provider. ${several ? l10n.aiProfileSwitchTip : l10n.aiPanelOpenSettings}',
            onTap: several
                ? () => unawaited(_profileMenu(pill, ref, settings))
                : () => ref.read(aiSettingsOpenerProvider)(context),
          ),
        ),
        ?trailing,
      ],
    );
  }
}

/// The words of [mode], as its chip and its menu say them.
String aiModeWords(AppLocalizations l10n, AiPermissionMode mode) => switch (mode) {
      AiPermissionMode.askAll => l10n.aiModeAskAll,
      AiPermissionMode.readsOnItsOwn => l10n.aiModeReadsOnItsOwn,
      AiPermissionMode.readOnly => l10n.aiModeReadOnly,
    };

/// What [mode] means, in a sentence.
String aiModeMeaning(AppLocalizations l10n, AiPermissionMode mode) => switch (mode) {
      AiPermissionMode.askAll => l10n.aiModeAskAllDesc,
      AiPermissionMode.readsOnItsOwn => l10n.aiModeReadsOnItsOwnDesc,
      AiPermissionMode.readOnly => l10n.aiModeReadOnlyDesc,
    };

IconData aiModeIcon(AiPermissionMode mode) => switch (mode) {
      AiPermissionMode.askAll => LucideIcons.shieldCheck,
      AiPermissionMode.readsOnItsOwn => LucideIcons.eye,
      AiPermissionMode.readOnly => LucideIcons.bookOpen,
    };

/// The menu of what ZestSSH AI may do without asking (5.4): each choice with what it means, the one
/// in use ticked. Taken at the AI's next call, a run going on too.
Future<void> _modeMenu(BuildContext pill, WidgetRef ref) async {
  final l10n = AppLocalizations.of(pill)!;
  final box = pill.findRenderObject() as RenderBox?;
  final overlay = Overlay.of(pill).context.findRenderObject() as RenderBox?;
  if (box == null || overlay == null) return;
  final at = box.localToGlobal(Offset(0, box.size.height + 4), ancestor: overlay);
  final now = ref.read(aiPermissionModeProvider);
  final chosen = await showMenu<AiPermissionMode>(
    context: pill,
    position: RelativeRect.fromLTRB(at.dx, at.dy, overlay.size.width - at.dx, 0),
    constraints: const BoxConstraints(maxWidth: 340),
    items: [
      for (final m in AiPermissionMode.values)
        PopupMenuItem<AiPermissionMode>(
          height: menuRowHeight(pill),
          key: ValueKey('ai-mode-${m.name}'),
          value: m,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              SizedBox(
                width: 22,
                child: m == now ? Icon(LucideIcons.check, size: 14, color: AppColors.v3TextPrimary) : null,
              ),
              Flexible(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(aiModeWords(l10n, m),
                      style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: AppColors.v3TextPrimary)),
                  const SizedBox(height: 2),
                  Text(aiModeMeaning(l10n, m),
                      style: TextStyle(fontSize: 12, height: 1.35, color: AppColors.v3TextSecondary)),
                ]),
              ),
            ]),
          ),
        ),
    ],
  );
  if (chosen == null || chosen == now) return;
  await ref.read(aiPermissionModeProvider.notifier).set(chosen);
}

/// The profile menu (5.2): every profile, the one in use ticked, and Manage profiles (Settings > AI).
/// While an answer is being written the profiles are shown but not chosen.
Future<void> _profileMenu(BuildContext pill, WidgetRef ref, AiSettings settings) async {
  final l10n = AppLocalizations.of(pill)!;
  final box = pill.findRenderObject() as RenderBox?;
  final overlay = Overlay.of(pill).context.findRenderObject() as RenderBox?;
  if (box == null || overlay == null) return;
  final at = box.localToGlobal(Offset(0, box.size.height + 4), ancestor: overlay);
  final running = ref.read(aiConversationProvider).running;
  const manage = '';
  final style = TextStyle(fontSize: 13, color: AppColors.v3TextPrimary);
  final chosen = await showMenu<String>(
    context: pill,
    position: RelativeRect.fromLTRB(at.dx, at.dy, overlay.size.width - at.dx, 0),
    items: [
      for (final p in ref.read(aiProfilesProvider))
        PopupMenuItem<String>(
          key: ValueKey('ai-room-profile-${p.id}'),
          value: p.id,
          enabled: !running,
          height: menuRowHeight(pill),
          child: Row(children: [
            SizedBox(
              width: 22,
              child: p.id == settings.profileId ? Icon(LucideIcons.check, size: 14, color: AppColors.v3TextPrimary) : null,
            ),
            Flexible(child: Text(aiProfileShown(ref, p), maxLines: 1, overflow: TextOverflow.ellipsis, style: style)),
          ]),
        ),
      const PopupMenuDivider(height: 9),
      PopupMenuItem<String>(
        key: const ValueKey('ai-room-profiles-manage'),
        value: manage,
        height: menuRowHeight(pill),
        child: Row(children: [
          SizedBox(width: 22, child: Icon(LucideIcons.settings, size: 14, color: AppColors.v3TextSecondary)),
          Text(l10n.aiProfileManage, style: style),
        ]),
      ),
    ],
  );
  if (chosen == null || !pill.mounted) return;
  if (chosen == manage) {
    ref.read(aiSettingsOpenerProvider)(pill);
  } else {
    await aiUseProfile(pill, ref, chosen);
  }
}

class _RoomPill extends StatelessWidget {
  const _RoomPill({super.key, required this.icon, required this.label, required this.tooltip, required this.onTap, this.tone});

  final IconData icon;
  final String label;
  final String tooltip;
  final VoidCallback onTap;

  /// A color it is drawn in, with [icon] before it, where it says something to notice.
  final Color? tone;

  @override
  Widget build(BuildContext context) => Tooltip(
        message: tooltip,
        child: Material(
          color: tone == null ? Colors.transparent : tone!.withValues(alpha: 0.10),
          borderRadius: BorderRadius.circular(8),
          child: InkWell(
            borderRadius: BorderRadius.circular(8),
            onTap: onTap,
            child: ConstrainedBox(
              constraints: BoxConstraints(minHeight: isTouchLayout ? 40 : 28),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 7),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (tone != null) ...[Icon(icon, size: 13, color: tone), const SizedBox(width: 5)],
                    Flexible(
                      child: Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 12, color: tone ?? AppColors.v3TextSecondary),
                      ),
                    ),
                    const SizedBox(width: 3),
                    Icon(LucideIcons.chevronDown, size: 12, color: tone ?? AppColors.v3TextTertiary),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
}

class _Empty extends ConsumerWidget {
  const _Empty({required this.setUp, required this.access, this.front, this.onStarter});

  final bool setUp;

  /// Whether there is a key (or an address) already, so that only the model is still to be chosen.
  final bool access;

  /// The session in front, which the heading names.
  final ({String id, String label, Redactable host})? front;

  /// A starter chosen; none offered without a session in front (each is about "this server").
  final ValueChanged<String>? onStarter;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    if (!setUp) {
      // Before anything is set up: the ways to use AI here, each with the one press that starts it.
      return Align(
        alignment: AlignmentDirectional.topStart,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 20, 16, 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                l10n.aiSetUpHeading,
                style: TextStyle(fontSize: 16, height: 1.3, fontWeight: FontWeight.w600, color: AppColors.v3TextPrimary),
              ),
              const SizedBox(height: 14),
              _SetUpCard(
                icon: LucideIcons.messageSquare,
                title: l10n.aiSetUpChatTitle,
                body: l10n.aiPanelSetUp,
                bodyKey: const ValueKey('ai-set-up'),
                action: ZestButton(
                  key: const ValueKey('ai-open-settings'),
                  label: access ? l10n.aiModelPick : l10n.aiPanelOpenSettings,
                  variant: ZestButtonVariant.primary,
                  onPressed: () => ref.read(aiSettingsOpenerProvider)(context),
                ),
              ),
              // (A computer only: other AI apps reach ZestSSH there.)
              if (isDesktopPlatform) ...[
                const SizedBox(height: 10),
                _SetUpCard(
                  icon: LucideIcons.plug,
                  title: l10n.aiSetUpMcpTitle,
                  body: l10n.aiSetUpMcpBody,
                  action: ZestButton(
                    key: const ValueKey('ai-open-mcp'),
                    label: l10n.aiSetUpMcpButton,
                    variant: ZestButtonVariant.secondary,
                    onPressed: () => ref.read(aiRoomTabProvider.notifier).state = AiRoomTab.apps,
                  ),
                ),
              ],
            ],
          ),
        ),
      );
    }
    final mode = ref.watch(aiPermissionModeProvider);
    final host = front;
    // Each starter by its place in this list (its key), shown with the error one first where the
    // terminal in front shows an error (5.4). Read here only: nothing of the screen is sent.
    final starters = [
      (0, LucideIcons.activity, l10n.aiStarterSlow),
      (1, LucideIcons.alertCircle, l10n.aiStarterError),
      (2, LucideIcons.heartPulse, l10n.aiStarterHealth),
    ];
    if (host != null && aiErrorOnScreen(ref, host.id)) starters.insert(0, starters.removeAt(1));
    return Align(
      alignment: AlignmentDirectional.topStart,
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 20, 16, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              host == null ? l10n.aiEmptyHeadingNone : l10n.aiEmptyHeading(host.host.displayIn(ref)),
              key: const ValueKey('ai-empty'),
              style: TextStyle(fontSize: 16, height: 1.3, fontWeight: FontWeight.w600, color: AppColors.v3TextPrimary),
            ),
            const SizedBox(height: 6),
            Text(
              aiModeMeaning(l10n, mode),
              key: const ValueKey('ai-empty-mode'),
              style: TextStyle(fontSize: 13, height: 1.45, color: AppColors.v3TextSecondary),
            ),
            // No host chosen for it yet: it could answer and do nothing.
            if ((ref.watch(mcpScopesProvider)[kInAppAiName] ?? const HostScope.none()).kind == HostScopeKind.none) ...[
              const SizedBox(height: 14),
              _SetUpCard(
                icon: LucideIcons.network,
                body: l10n.aiNoHostsYet,
                bodyKey: const ValueKey('ai-no-hosts'),
                action: ZestButton(
                  key: const ValueKey('ai-choose-hosts'),
                  label: l10n.mcpScopeChoose,
                  variant: ZestButtonVariant.primary,
                  onPressed: () => unawaited(showMcpScopeDialog(context, ref, kInAppAiName, name: kInAppAiName)),
                ),
              ),
            ],
            if (onStarter != null) ...[
              const SizedBox(height: 14),
              for (final (i, icon, words) in starters)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: _Starter(key: ValueKey('ai-starter-$i'), icon: icon, words: words, onPressed: () => onStarter!(words)),
                ),
            ],
          ],
        ),
      ),
    );
  }
}

/// One way to begin: what it is, in words, and the one button that does it.
class _SetUpCard extends StatelessWidget {
  const _SetUpCard({required this.icon, this.title, required this.body, this.bodyKey, required this.action});

  final IconData icon;
  final String? title;
  final String body;
  final Key? bodyKey;
  final Widget action;

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
        decoration: BoxDecoration(
          color: AppColors.v3Surface,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: AppColors.v3BorderSubtle),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(padding: const EdgeInsets.only(top: 1), child: Icon(icon, size: 16, color: AppColors.accentInk)),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (title case final title?) ...[
                    Text(title, style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: AppColors.v3TextPrimary)),
                    const SizedBox(height: 4),
                  ],
                  Text(body, key: bodyKey, style: TextStyle(fontSize: 13, height: 1.45, color: AppColors.v3TextSecondary)),
                  const SizedBox(height: 12),
                  action,
                ],
              ),
            ),
          ],
        ),
      );
}

/// A starter (5.4): a whole-width button with its icon; pressed, its words go in the box.
class _Starter extends StatelessWidget {
  const _Starter({super.key, required this.icon, required this.words, required this.onPressed});

  final IconData icon;
  final String words;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => Semantics(
        button: true,
        child: Material(
          color: AppColors.v3Surface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
            side: BorderSide(color: AppColors.v3BorderSubtle),
          ),
          child: InkWell(
            borderRadius: BorderRadius.circular(10),
            onTap: onPressed,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 44),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                child: Row(children: [
                  Icon(icon, size: 16, color: AppColors.accentInk),
                  const SizedBox(width: 10),
                  Expanded(child: Text(words, style: TextStyle(fontSize: 13, color: AppColors.v3TextPrimary))),
                ]),
              ),
            ),
          ),
        ),
      );
}

/// Words a terminal prints when something went wrong.
final _errorWords = RegExp(
  r'\b(error|errors|failed|failure|fatal|denied|refused|not found|no such file|exception|traceback|segmentation fault|panic)\b',
  caseSensitive: false,
);

/// Whether the last lines of the terminal of session [sessionId] show an error (5.4: the error starter
/// goes first). Looked at on this device only.
bool aiErrorOnScreen(WidgetRef ref, String sessionId) {
  final terminal = ref.read(activeSessionsProvider)[sessionId]?.session?.terminal;
  if (terminal == null) return false;
  final lines = terminal.buffer.lines;
  // The lines up to the cursor's (the screen's rows under it are empty).
  final end = (terminal.buffer.absoluteCursorY + 1).clamp(0, lines.length);
  for (var i = end > 15 ? end - 15 : 0; i < end; i++) {
    if (_errorWords.hasMatch(lines[i].getText())) return true;
  }
  return false;
}

/// Opens Settings > AI: a computer's Settings window on its AI page, or a phone's page (the sheet
/// closed first).
final aiSettingsOpenerProvider = Provider<void Function(BuildContext context)>((ref) => (context) {
      if (desktopShellInUse) {
        ref.read(settingsJumpProvider.notifier).state = SettingsJumpTarget.ai;
        ref.read(settingsPopupOpenProvider.notifier).state = true;
        return;
      }
      final router = GoRouter.of(context);
      unawaited(Navigator.of(context, rootNavigator: true).maybePop());
      unawaited(router.push(Routes.aiSettings));
    });

class _Working extends StatelessWidget {
  const _Working({this.label});

  /// What the model is writing a call of, where it is.
  final String? label;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(children: [
          SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2, color: AppColors.v3AccentPrimary)),
          if (label != null) ...[
            const SizedBox(width: 8),
            Flexible(
              child: Text(
                label!,
                key: const ValueKey('ai-working-tool'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12, color: AppColors.v3TextTertiary),
              ),
            ),
          ],
        ]),
      );
}

/// Send or Stop: a round button in the message box, named for a screen reader and on hover.
class _RoundButton extends StatelessWidget {
  const _RoundButton({super.key, required this.icon, required this.label, required this.filled, this.onPressed});

  final IconData icon;
  final String label;
  final bool filled;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final on = onPressed != null;
    return Tooltip(
      message: label,
      child: Semantics(
        button: true,
        enabled: on,
        label: label,
        excludeSemantics: true,
        child: Material(
          shape: CircleBorder(side: filled ? BorderSide.none : BorderSide(color: AppColors.v3BorderSubtle)),
          // The orange carries the dark onBrand ink (white on it was 2.61:1); turned off it rests
          // in the theme's disabled fill and ink.
          color: filled ? (on ? ZestTokens.brand : ZestTokens.disabledFill) : AppColors.v3Background,
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: onPressed,
            child: SizedBox(
              width: 32,
              height: 32,
              child: Icon(icon,
                  size: 16,
                  color: filled ? (on ? ZestTokens.onBrand : ZestTokens.disabledInk) : AppColors.v3TextPrimary),
            ),
          ),
        ),
      ),
    );
  }
}

/// [code] from an AI answer into the terminal of session [sessionId] (5.2): never with the line
/// break that would run it, and a block of more than one line asked about first, through the app's
/// one paste ([pasteTextIntoTerminal]: its check for dangerous commands as any paste has).
Future<bool> aiPasteIntoSession(BuildContext context, WidgetRef ref, String sessionId, String code) async {
  final terminal = ref.read(activeSessionsProvider)[sessionId]?.session?.terminal;
  if (terminal == null) return false;
  final text = code.replaceFirst(RegExp(r'[\r\n]+$'), '');
  if (text.trim().isEmpty) return false;
  // The paste asks where the shell would run each line as it arrives; where it would not (the
  // shell asked for bracketed paste) a block of lines is asked about here: every block, once.
  if (pasteLineBreaks(text) > 0 && terminal.bracketedPasteMode) {
    if (!await showPasteQuestion(context, text, runs: false)) return false;
  }
  if (!context.mounted) return false;
  return pasteTextIntoTerminal(context, ref, terminal, text);
}

class _UserBubble extends StatelessWidget {
  const _UserBubble(this.item);

  final AiUserItem item;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return Align(
      alignment: Alignment.centerRight,
      child: Container(
        constraints: const BoxConstraints(maxWidth: 340),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(color: AppColors.v3Elevated, borderRadius: BorderRadius.circular(10)),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (item.text.isNotEmpty)
              RedactedText(Redactable.freeText(item.text), style: TextStyle(fontSize: 13, color: AppColors.v3TextPrimary)),
            for (final a in item.attached)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  Icon(LucideIcons.paperclip, size: 12, color: AppColors.v3TextTertiary),
                  const SizedBox(width: 4),
                  Flexible(
                    child: switch (a) {
                      AiSessionAttachment(:final hostName) => RedactedText(Redactable.host(hostName),
                          style: TextStyle(fontSize: 11, color: AppColors.v3TextTertiary), maxLines: 1, overflow: TextOverflow.ellipsis),
                      AiSelectionAttachment() =>
                        Text(l10n.aiPanelAttachSelection, style: TextStyle(fontSize: 11, color: AppColors.v3TextTertiary)),
                    },
                  ),
                ]),
              ),
          ],
        ),
      ),
    );
  }
}

class _Answer extends ConsumerStatefulWidget {
  const _Answer(this.item, {required this.done, this.pasteTo});

  final AiAnswerItem item;

  /// The answer is whole (Copy is offered then).
  final bool done;

  /// The session in front, where a code block's code can be pasted.
  final ({String id, Redactable host})? pasteTo;

  @override
  ConsumerState<_Answer> createState() => _AnswerState();
}

class _AnswerState extends ConsumerState<_Answer> {
  bool _thinkingShown = false;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final item = widget.item;
    final text = item.text.toString();
    final thinking = item.thinking.toString();
    final pasteTo = widget.pasteTo;
    // While the screen is recorded the answer is drawn masked, as before; else as the Markdown
    // the AI is asked to write (code blocks with Copy, lists, links asked about before they open).
    final masked = Redactable.freeText(text).displayIn(ref) != text;
    final quiet = TextStyle(fontSize: 11, color: AppColors.v3TextTertiary);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Who answers (5.2).
        if (item.model != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: Row(children: [
              Icon(LucideIcons.sparkles, size: 12, color: AppColors.accentInk),
              const SizedBox(width: 5),
              Flexible(
                child: Text(item.model!,
                    key: const ValueKey('ai-answer-model'), maxLines: 1, overflow: TextOverflow.ellipsis, style: quiet),
              ),
            ]),
          ),
        if (thinking.isNotEmpty && text.isEmpty)
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Icon(LucideIcons.brain, size: 13, color: AppColors.v3TextTertiary),
            const SizedBox(width: 6),
            Expanded(
              child: RedactedText(
                Redactable.freeText('${l10n.aiPanelThinking}: ${thinking.length > 240 ? '...${thinking.substring(thinking.length - 240)}' : thinking}'),
                style: TextStyle(fontSize: 12, fontStyle: FontStyle.italic, color: AppColors.v3TextTertiary),
              ),
            ),
          ]),
        // Its thinking kept once the answer comes (5.2: it went away), shown when asked for.
        if (thinking.isNotEmpty && text.isNotEmpty) ...[
          InkWell(
            key: const ValueKey('ai-answer-thinking-toggle'),
            borderRadius: BorderRadius.circular(6),
            onTap: () => setState(() => _thinkingShown = !_thinkingShown),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Icon(LucideIcons.brain, size: 13, color: AppColors.v3TextTertiary),
                const SizedBox(width: 6),
                Text(l10n.aiPanelThinking, style: quiet),
                Icon(_thinkingShown ? LucideIcons.chevronUp : LucideIcons.chevronDown,
                    size: 13, color: AppColors.v3TextTertiary),
              ]),
            ),
          ),
          if (_thinkingShown)
            Padding(
              padding: const EdgeInsets.only(left: 19, top: 2, bottom: 6),
              child: RedactedText(
                Redactable.freeText(thinking),
                key: const ValueKey('ai-answer-thinking'),
                style: TextStyle(fontSize: 12, height: 1.4, fontStyle: FontStyle.italic, color: AppColors.v3TextTertiary),
              ),
            ),
          const SizedBox(height: 4),
        ],
        if (text.isNotEmpty && masked)
          SelectionArea(
            child: RedactedText(Redactable.freeText(text), style: TextStyle(fontSize: 13, height: 1.45, color: AppColors.v3TextPrimary)),
          ),
        if (text.isNotEmpty && !masked)
          AiAnswerMarkdown(
            text,
            key: const ValueKey('ai-answer-markdown'),
            onPasteCode: pasteTo == null ? null : (code) => unawaited(aiPasteIntoSession(context, ref, pasteTo.id, code)),
            pasteCodeLabel: pasteTo == null ? null : l10n.aiPanelPasteInto(pasteTo.host.displayIn(ref)),
          ),
        if (widget.done && text.isNotEmpty)
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: IconButton(
              key: const ValueKey('ai-answer-copy'),
              tooltip: l10n.copy,
              iconSize: 14,
              // Its icon starts where the answer's words do.
              padding: EdgeInsets.zero,
              alignment: AlignmentDirectional.centerStart,
              style: IconButton.styleFrom(
                minimumSize: Size.square(minTapTarget(context)),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              color: AppColors.v3TextTertiary,
              onPressed: () => Clipboard.setData(ClipboardData(text: text)),
              icon: const Icon(LucideIcons.copy),
            ),
          ),
      ],
    );
  }
}

/// Lets the in-app AI use the host it was refused (5.2), the person's one press: added to its chosen
/// hosts, or, where it is let use whole groups, the hosts choice opened (a host is not added to
/// groups). The host by its name, never masked: it is what is being allowed. Then it says that the
/// AI can be asked again.
class _AllowHost extends ConsumerWidget {
  const _AllowHost(this.host);

  final ({String id, String name}) host;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final scope = ref.watch(mcpScopesProvider)[kInAppAiName] ?? const HostScope.none();
    if (scope.kind == HostScopeKind.all || (scope.kind == HostScopeKind.hosts && scope.ids.contains(host.id))) {
      return Row(children: [
        Icon(LucideIcons.check, size: 13, color: AppColors.success),
        const SizedBox(width: 6),
        Flexible(
          child: Text(l10n.aiHostAllowed(host.name),
              key: const ValueKey('ai-host-allowed'), style: TextStyle(fontSize: 12, color: AppColors.v3TextSecondary)),
        ),
      ]);
    }
    if (scope.kind == HostScopeKind.groups) {
      return ZestButton(
        key: const ValueKey('ai-allow-host'),
        label: l10n.mcpScopeChoose,
        icon: LucideIcons.listChecks,
        variant: ZestButtonVariant.secondary,
        onPressed: () => unawaited(showMcpScopeDialog(context, ref, kInAppAiName, name: kInAppAiName)),
      );
    }
    return ZestButton(
      key: const ValueKey('ai-allow-host'),
      label: l10n.aiAllowHost(kInAppAiName, host.name),
      icon: LucideIcons.plus,
      variant: ZestButtonVariant.secondary,
      onPressed: () => unawaited(ref
          .read(mcpScopesProvider.notifier)
          .set(kInAppAiName, HostScope.hosts({...scope.ids, host.id}))),
    );
  }
}

/// The title of a tool card: what the AI wants to do.
String aiToolTitle(AppLocalizations l10n, String name) => switch (name) {
      'list_hosts' => l10n.aiToolListHosts,
      'list_sessions' => l10n.aiToolListSessions,
      'open_session' => l10n.aiToolOpenSession,
      'read_output' => l10n.aiToolReadOutput,
      'run_command' => l10n.aiToolRunCommand,
      'list_scripts' => l10n.aiToolListScripts,
      'run_script' => l10n.aiToolRunScript,
      'read_script' => l10n.aiToolReadScript,
      'propose_script' => l10n.aiToolProposeScript,
      _ => name,
    };

/// One tool call (5.4): one line of what it did (what, the command, how it ended), its result folded
/// under it; while its question is open, the question card in its place.
class AiToolCardView extends ConsumerStatefulWidget {
  const AiToolCardView({super.key, required this.card});

  final AiToolCard card;

  @override
  ConsumerState<AiToolCardView> createState() => _AiToolCardViewState();
}

class _AiToolCardViewState extends ConsumerState<AiToolCardView> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    ref.watch(aiConversationProvider.select((c) => c.revision));
    final card = widget.card;
    final question = card.question;
    final asking = card.state == AiToolCardState.asking && question != null && question.isOpen && inlineQuestion(question);
    if (asking) return _ask(context, l10n, card, question);
    final inDialog = question != null && question.isOpen && !inlineQuestion(question);
    final (icon, color, status) = switch (card.state) {
      AiToolCardState.asking => (LucideIcons.helpCircle, AppColors.v3Warning, l10n.aiToolAsking),
      AiToolCardState.running => (LucideIcons.loader, AppColors.v3TextTertiary, l10n.aiToolRunning),
      AiToolCardState.done => (LucideIcons.check, AppColors.v3Success, ''),
      AiToolCardState.failed => (LucideIcons.x, AppColors.v3Error, ''),
      AiToolCardState.denied => (LucideIcons.ban, AppColors.v3TextTertiary, l10n.aiToolDenied),
      AiToolCardState.pasted => (LucideIcons.clipboardPaste, AppColors.v3TextSecondary, l10n.aiToolPasted),
      AiToolCardState.notRun => (LucideIcons.minusCircle, AppColors.v3TextTertiary, l10n.aiToolNotRun),
    };
    // A question open in a dialog shows what it asks about as it is, never masked (what the person is
    // asked to allow); any other command is masked as a command while recording.
    final open = question != null && question.isOpen;
    final command = open && question is McpRunRequest ? question.command : card.input?['command'];
    final result = card.result;
    final quiet = TextStyle(fontSize: 12, color: AppColors.v3TextTertiary);
    final line = Padding(
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
      child: Row(children: [
        Icon(icon, size: 14, color: color),
        const SizedBox(width: 8),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
            Text(aiToolTitle(l10n, card.name),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 13, fontWeight: FontWeight.w500, color: AppColors.v3TextPrimary)),
            if (command is String && command.trim().isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: open ? _CommandLine(command) : _MaskedCommandLine(command),
              ),
            if (open && question.hostName.isNotEmpty)
              Padding(padding: const EdgeInsets.only(top: 2), child: Text(question.hostName, style: quiet)),
            // How it ended, in words, where a mark is not enough (denied, pasted, not run, running).
            if (status.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(status, style: TextStyle(fontSize: 12, color: color)),
              ),
          ]),
        ),
        if (result != null) ...[
          const SizedBox(width: 8),
          Text(_open ? l10n.aiToolHideResult : l10n.aiToolShowResult,
              style: TextStyle(fontSize: 12, color: AppColors.accentInk)),
        ],
      ]),
    );
    return Container(
      decoration: BoxDecoration(
        color: AppColors.v3Background,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: AppColors.v3BorderSubtle),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // The whole line opens and folds its result (it can be put away again).
          if (result == null)
            line
          else
            InkWell(
              key: ValueKey(_open ? 'ai-result-hide-${card.id}' : 'ai-result-${card.id}'),
              onTap: () => setState(() => _open = !_open),
              child: line,
            ),
          if (inDialog)
            Padding(
              padding: const EdgeInsets.fromLTRB(32, 0, 10, 8),
              child: Text(l10n.aiToolInDialog, style: TextStyle(fontSize: 12, color: AppColors.v3Warning)),
            ),
          // Refused as out of its hosts (5.2): let it use this one, with one press.
          if (card.outOfScope != null && card.state == AiToolCardState.failed)
            Padding(padding: const EdgeInsets.fromLTRB(32, 0, 10, 10), child: _AllowHost(card.outOfScope!)),
          if (_open && result != null)
            Container(
              width: double.infinity,
              constraints: const BoxConstraints(maxHeight: 240),
              padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
              decoration: BoxDecoration(
                color: AppColors.v3Surface,
                border: Border(top: BorderSide(color: AppColors.v3BorderSubtle)),
              ),
              child: SingleChildScrollView(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  if (command is String && !open) ...[
                    _MaskedCommand(command),
                    const SizedBox(height: 6),
                  ],
                  RedactedText(Redactable.freeText(result),
                      style: TextStyle(fontFamily: 'JetBrainsMono', fontSize: 11.5, height: 1.4, color: AppColors.v3TextSecondary)),
                ]),
              ),
            ),
        ],
      ),
    );
  }

  /// The question card (5.4): what the AI asks in a heading, the host and the command as they are
  /// (never masked: it is what is being allowed), the dangers found, and buttons that name what they
  /// do. A command can be pasted into its terminal instead, for the person to read and run.
  Widget _ask(BuildContext context, AppLocalizations l10n, AiToolCard card, McpRequest question) {
    final host = question.hostName;
    final run = question is McpRunRequest;
    final sessionId = card.input?['session_id'];
    final title = switch (question) {
      McpRunRequest() => l10n.aiAskRunTitle(host),
      McpReadRequest() => l10n.aiAskReadTitle(host),
      McpOpenRequest() => l10n.aiAskOpenTitle(host),
      McpReadScriptRequest(:final scriptName) => l10n.aiAskScriptTitle(scriptName),
      _ => aiToolTitle(l10n, card.name),
    };
    return Container(
      key: ValueKey('ai-ask-${card.id}'),
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
      decoration: BoxDecoration(
        color: Color.alphaBlend(AppColors.v3AccentPrimary.withValues(alpha: 0.06), AppColors.v3Surface),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.v3AccentPrimary.withValues(alpha: 0.55)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Icon(LucideIcons.helpCircle, size: 15, color: AppColors.accentInk),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(title,
                  key: question is McpReadScriptRequest ? ValueKey('ai-script-${card.id}') : null,
                  style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: AppColors.v3TextPrimary)),
            ),
          ]),
          const SizedBox(height: 6),
          _questionBody(l10n, question),
          if (question is McpRunRequest) ...[
            const SizedBox(height: 8),
            // The parts the host fills in as it runs are marked, and said under the box.
            McpCommandBox(question.command, filledBy: host),
          ],
          const SizedBox(height: 10),
          Wrap(spacing: 8, runSpacing: 8, children: [
            ZestButton(
              key: ValueKey('ai-allow-${card.id}'),
              label: run ? l10n.aiAskRunOn(host) : _allowLabel(l10n, question),
              icon: run ? LucideIcons.play : LucideIcons.check,
              variant: ZestButtonVariant.primary,
              onPressed: () => question.reply(true),
            ),
            if (run && sessionId is String)
              ZestButton(
                key: ValueKey('ai-paste-${card.id}'),
                label: l10n.aiAskPasteInstead,
                icon: LucideIcons.clipboardPaste,
                variant: ZestButtonVariant.secondary,
                onPressed: () => unawaited(_pasteInstead(card, question, sessionId)),
              ),
            ZestButton(
              key: ValueKey('ai-deny-${card.id}'),
              label: l10n.aiAskNotNow,
              variant: ZestButtonVariant.ghost,
              onPressed: () => question.reply(false),
            ),
          ]),
        ],
      ),
    );
  }

  /// "Paste, don't run": the command into its session's terminal without Enter (the app's one paste,
  /// with its checks), and the AI told the person has it; nothing is run. Where the paste does not
  /// happen (the session ended, the person said no to it), the question stays.
  Future<void> _pasteInstead(AiToolCard card, McpRunRequest question, String sessionId) async {
    final pasted = await aiPasteIntoSession(context, ref, sessionId, question.command);
    if (!pasted || !question.isOpen) return;
    card.pasted = true;
    question.reply(false);
  }

  /// The question's words, as the MCP dialog says them, the host by its name (never masked: it is
  /// what is being allowed).
  Widget _questionBody(AppLocalizations l10n, McpRequest question) {
    final style = TextStyle(fontSize: 12.5, height: 1.4, color: AppColors.v3TextSecondary);
    final host = question.hostName;
    final text = switch (question) {
      McpOpenRequest() => l10n.mcpOpenBody,
      McpReadRequest() => l10n.mcpReadBody(host),
      McpRunRequest() => l10n.mcpRunBody(host),
      McpReadScriptRequest() => l10n.mcpReadScriptWhole(kInAppAiName),
      _ => '',
    };
    final dangers = question is McpRunRequest && question.dangers.isNotEmpty;
    // Part of the command is produced on the host as it runs: said as the dialog says it (5.5).
    final hidden = question is McpRunRequest && hostProducesPartOf(question.command);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      for (final warning in [if (dangers) l10n.mcpRunDanger, if (hidden) l10n.mcpRunHidden(host)])
        Padding(
          padding: const EdgeInsets.only(bottom: 4),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Icon(LucideIcons.alertTriangle, size: 13, color: AppColors.v3Warning),
            const SizedBox(width: 6),
            Expanded(
              child: Text(warning, style: style.copyWith(color: AppColors.v3Warning, fontWeight: FontWeight.w600)),
            ),
          ]),
        ),
      Text(text, style: style),
    ]);
  }

  static String _allowLabel(AppLocalizations l10n, McpRequest q) => switch (q) {
        McpOpenRequest() => l10n.mcpOpenAllow,
        McpRunRequest() => l10n.mcpRunAllow,
        _ => l10n.mcpReadAllow,
      };
}

/// A command on one line of a tool call, as it is (a question open in a dialog).
class _CommandLine extends StatelessWidget {
  const _CommandLine(this.command);

  final String command;

  @override
  Widget build(BuildContext context) => Text(
        command.replaceAll(RegExp(r'\s*\n\s*'), ' '),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(fontFamily: 'JetBrainsMono', fontSize: 12, color: AppColors.v3TextSecondary),
      );
}

/// A command on one line of a tool call, masked as a command while recording.
class _MaskedCommandLine extends ConsumerWidget {
  const _MaskedCommandLine(this.command);

  final String command;

  @override
  Widget build(BuildContext context, WidgetRef ref) => _CommandLine(Redactable.command(command).displayIn(ref));
}

/// A command of a call that is not asking (it waits its turn, ran or was denied), drawn as the MCP
/// dialog draws one ([McpCommandBox]); masked as a command while recording. Never beside Allow: an
/// open question shows its command as it is.
class _MaskedCommand extends ConsumerWidget {
  const _MaskedCommand(this.command);

  final String command;

  @override
  Widget build(BuildContext context, WidgetRef ref) => McpCommandBox(Redactable.command(command).displayIn(ref));
}

class _Notice extends ConsumerWidget {
  const _Notice(this.item, {required this.canRetry});

  final AiNoticeItem item;
  final bool canRetry;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final failure = item.failure;
    final refusal = item.refusal;
    final provider = item.provider ?? ref.read(aiSettingsProvider).providerName;
    final (icon, color, text) = switch (item.kind) {
      AiNoticeKind.readGoesTo => (LucideIcons.info, AppColors.v3Info, l10n.aiPanelReadNotice(provider)),
      AiNoticeKind.refusal => (LucideIcons.shieldAlert, AppColors.v3Warning, l10n.aiPanelRefusal(provider)),
      AiNoticeKind.maxTokens => (LucideIcons.scissors, AppColors.v3Warning, l10n.aiPanelMaxTokens),
      AiNoticeKind.toolCap => (LucideIcons.gauge, AppColors.v3Warning, l10n.aiPanelToolCap(kAiMaxToolCallsPerTurn)),
      AiNoticeKind.tokenCap => (LucideIcons.gauge, AppColors.v3Warning, l10n.aiPanelTokenCap),
      AiNoticeKind.stopped => (LucideIcons.square, AppColors.v3TextTertiary, l10n.aiPanelStopped),
      AiNoticeKind.locked => (LucideIcons.lock, AppColors.v3TextTertiary, l10n.aiPanelLocked),
      AiNoticeKind.failed =>
        (LucideIcons.alertTriangle, AppColors.v3Error, failure == null ? l10n.aiFailBadAnswer : aiFailureWords(l10n, failure)),
    };
    final why = refusal?.explanation ?? refusal?.category;
    return Container(
      key: ValueKey('ai-notice-${item.kind.name}'),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: color.withValues(alpha: 0.35)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Icon(icon, size: 14, color: color),
            const SizedBox(width: 8),
            Expanded(child: Text(text, style: TextStyle(fontSize: 12.5, height: 1.4, color: AppColors.v3TextPrimary))),
          ]),
          if (why != null && why.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(left: 22, top: 4),
              child: Text(l10n.aiPanelRefusalWhy(why), style: TextStyle(fontSize: 12, color: AppColors.v3TextSecondary)),
            ),
          if (failure != null || canRetry)
            Padding(
              padding: const EdgeInsets.only(left: 14, top: 4),
              child: Wrap(spacing: 8, children: [
                if (failure != null) CopyDetailsButton(detail: aiFailureDetails(failure, where: 'ZestSSH AI panel')),
                if (canRetry)
                  TextButton(
                    key: const ValueKey('ai-retry'),
                    onPressed: () => ref.read(aiConversationProvider.notifier).retry(),
                    child: Text(l10n.aiPanelRetry),
                  ),
              ]),
            ),
        ],
      ),
    );
  }
}
