import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:xterm/xterm.dart';
import 'package:zestssh/features/broadcast/broadcast_controls.dart' show SessionCheckRow;
import 'package:zestssh/features/command_window/command_window.dart';
import 'package:zestssh/features/shortcuts/shortcut_key.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/models/redactable.dart';
import 'package:zestssh/providers/broadcast_provider.dart' show broadcastAwayProvider;
import 'package:zestssh/providers/settings_providers.dart';
import 'package:zestssh/providers/terminal_providers.dart';
import 'package:zestssh/providers/work_tabs_provider.dart';
import 'package:zestssh/services/dangerous_command_service.dart';
import 'package:zestssh/theme/app_colors.dart';
import 'package:zestssh/ui/widgets/top_snackbar.dart';
import 'package:zestssh/ui/widgets/words_row.dart';
import 'package:zestssh/ui/widgets/zest_button.dart';
import 'package:zestssh/ui/widgets/zest_dialog.dart';
import 'package:zestssh/ui/widgets/zest_pressable.dart' show minTapTarget;
import 'package:zestssh/ui/widgets/zest_sheet.dart';
import 'package:zestssh/theme/ui_density.dart';

/// Opens the command window on a phone: a sheet over the row of keys, for the
/// session [sessionId] (the one on the screen). Its target is remembered for
/// that session.
Future<void> showCommandWindowSheet(BuildContext context, {required String sessionId}) {
  return showZestSheet<void>(
    context: context,
    child: Builder(
      builder: (sheetContext) => ZestSheetFrame(
        child: CommandWindowPanel(
          key: const ValueKey('command-window-sheet'),
          sessionId: sessionId,
          scopeId: sessionId,
          sheet: true,
          onClose: () => Navigator.of(sheetContext).pop(),
        ),
      ),
    ),
  );
}

/// The command window (5.0): a box of a few lines where a command, or several,
/// is written and fixed before it is sent, where it goes picked above it, and
/// Send. On a computer it is docked under the terminals of the tab in front,
/// as the SFTP dock is ([sheet] false); on a phone it fills a sheet
/// ([showCommandWindowSheet]).
///
/// Ctrl+Enter sends (Cmd+Enter on a Mac); Up on its first line and Down on its
/// last go through what was sent before. "Send each key at once" types into
/// the targets as it is typed, for vi or Ctrl+C. Its menu has the wait between
/// lines, the list of what was sent and Clear history.
class CommandWindowPanel extends ConsumerStatefulWidget {
  const CommandWindowPanel({
    super.key,
    required this.sessionId,
    required this.scopeId,
    required this.onClose,
    this.tabId,
    this.sheet = false,
  });

  /// The session in front: "This session".
  final String? sessionId;

  /// What the target is remembered for: the tab (a computer) or the session
  /// (a phone).
  final String scopeId;

  /// The tab in front, for "Every session in this tab"; none on a phone.
  final String? tabId;

  /// In a phone's sheet.
  final bool sheet;

  final VoidCallback onClose;

  @override
  ConsumerState<CommandWindowPanel> createState() => _CommandWindowPanelState();
}

class _CommandWindowPanelState extends ConsumerState<CommandWindowPanel> {
  final _text = TextEditingController();
  late final FocusNode _focus = FocusNode(debugLabel: 'CommandWindow', onKeyEvent: _onKey);

  /// Where Up and Down are in the history: null at the text being written
  /// ([_draft], kept while the history is gone through).
  int? _historyAt;
  String _draft = '';

  /// What was written and not sent, kept as the window closes.
  late final CommandWindowDrafts _drafts;
  String get _window => widget.sheet ? widget.scopeId : '';

  bool _sending = false;

  /// "Send each key at once": what is in the box has gone to the targets
  /// already ([_liveSent]); Enter sends Enter.
  bool _live = false;
  String _liveSent = '';

  /// Telnet sessions the person said yes, or no, for while typing live.
  final _plaintextOk = <String>{};
  final _plaintextNo = <String>{};

  @override
  void initState() {
    super.initState();
    _drafts = ref.read(commandWindowDraftsProvider);
    // (Recording mode shows nothing kept.)
    if (!ref.read(recordingModeProvider)) {
      final kept = _drafts.of(_window);
      _text.value = TextEditingValue(text: kept, selection: TextSelection.collapsed(offset: kept.length));
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focus.requestFocus();
    });
  }

  @override
  void dispose() {
    // (Typed live, it has gone to the targets already.)
    _drafts.keep(_window, _live ? '' : _text.text);
    _text.dispose();
    _focus.dispose();
    super.dispose();
  }

  bool get _mac => defaultTargetPlatform == TargetPlatform.macOS || defaultTargetPlatform == TargetPlatform.iOS;

  CommandWindowTarget get _target {
    final t = ref.read(commandWindowTargetsProvider)[widget.scopeId] ?? CommandWindowTarget.thisSession;
    // (A tab's choice has no meaning where there is no tab.)
    return t.kind == CommandWindowTargetKind.tab && widget.tabId == null ? CommandWindowTarget.thisSession : t;
  }

  void _setTarget(CommandWindowTarget t) {
    ref.read(commandWindowTargetsProvider.notifier).state = {
      ...ref.read(commandWindowTargetsProvider),
      widget.scopeId: t,
    };
    if (_live) unawaited(_askPlaintextForLive());
  }

  /// The sessions the target names now ([commandWindowTargetIds]).
  List<String> _targetIds() {
    final sessions = ref.read(activeSessionsProvider);
    final notifier = ref.read(activeSessionsProvider.notifier);
    final tabId = widget.tabId;
    final tab = tabId == null ? null : ref.read(workTabsProvider).tabs.where((t) => t.id == tabId).firstOrNull;
    return commandWindowTargetIds(
      target: _target,
      front: widget.sessionId,
      tab: tab,
      sessions: sessions,
      away: tab == null ? const {} : ref.read(broadcastAwayProvider),
      noShell: {...notifier.filesOnlySessionIds, ...notifier.screenSessionIds},
    );
  }

  /// Of [ids], those connected now.
  List<String> _connected(List<String> ids) {
    final sessions = ref.read(activeSessionsProvider);
    return [
      for (final id in ids)
        if (sessions[id] case final s? when s.status == SessionStatus.connected && s.session != null && !s.isHidden) id,
    ];
  }

  // ── Keys ──────────────────────────────────────────────────────────

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    final keys = HardwareKeyboard.instance;
    final key = event.logicalKey;
    final enter = key == LogicalKeyboardKey.enter || key == LogicalKeyboardKey.numpadEnter;
    if (_live) return _liveKey(event, keys);
    if (enter && (keys.isControlPressed || keys.isMetaPressed)) {
      unawaited(_send());
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.escape && !widget.sheet) {
      widget.onClose();
      return KeyEventResult.handled;
    }
    if (keys.isShiftPressed || keys.isAltPressed || keys.isControlPressed || keys.isMetaPressed) {
      return KeyEventResult.ignored;
    }
    if (key == LogicalKeyboardKey.arrowUp && _onFirstLine && _historyStep(1)) return KeyEventResult.handled;
    if (key == LogicalKeyboardKey.arrowDown && _onLastLine && _historyStep(-1)) return KeyEventResult.handled;
    return KeyEventResult.ignored;
  }

  bool get _onFirstLine {
    final at = _text.selection.baseOffset;
    return at < 0 || !_text.text.substring(0, math.min(at, _text.text.length)).contains('\n');
  }

  bool get _onLastLine {
    final at = _text.selection.extentOffset;
    return at < 0 || !_text.text.substring(math.min(math.max(at, 0), _text.text.length)).contains('\n');
  }

  /// Up ([by] 1, older) or Down (-1, newer) in what was sent. False where
  /// there is nothing further that way.
  bool _historyStep(int by) {
    final history = ref.read(commandWindowHistoryProvider);
    // (Not on a screen others see: recording mode keeps nothing, and shows
    // nothing kept.)
    if (history.isEmpty || ref.read(recordingModeProvider)) return false;
    final from = _historyAt ?? -1;
    final to = from + by;
    // At the oldest, Up stays there (taken, so the caret does not jump).
    if (to >= history.length) return from >= 0;
    if (to < -1) return false;
    if (from == -1) _draft = _text.text;
    final text = to == -1 ? _draft : history[to];
    setState(() => _historyAt = to == -1 ? null : to);
    _text.value = TextEditingValue(text: text, selection: TextSelection.collapsed(offset: text.length));
    return true;
  }

  // ── Sending ───────────────────────────────────────────────────────

  Future<void> _send() async {
    final text = _text.text;
    if (_sending || text.trim().isEmpty) return;
    final l10n = AppLocalizations.of(context)!;
    final container = ProviderScope.containerOf(context, listen: false);
    final targets = _targetIds();
    if (_connected(targets).isEmpty) {
      showTopSnackBar(context, l10n.commandWindowNoTargets, isWarning: true);
      return;
    }
    setState(() => _sending = true);
    final window = _window;
    final names = _namesOf(container.read(activeSessionsProvider));
    CommandWindowSendResult result;
    try {
      result = await sendFromCommandWindow(
        container.read,
        text: text,
        targets: targets,
        delayMs: container.read(commandWindowDelayProvider),
      );
    } finally {
      if (mounted) setState(() => _sending = false);
    }
    final stopped = result.stoppedLockedAfter;
    if (result.anySent) {
      container.read(commandWindowHistoryProvider.notifier).add(text, shown: result.shown);
      // Closed while it was sending: sent, so no draft.
      if (!mounted && stopped == null && _drafts.of(window) == text) _drafts.keep(window, '');
      // (Stopped by the lock: the text stays, for what was not sent.)
      if (mounted && _text.text == text && stopped == null) {
        _text.clear();
        _historyAt = null;
        _draft = '';
      }
    }
    if (!mounted) return;
    if (stopped != null) {
      showTopSnackBar(context, l10n.commandWindowStoppedLocked(stopped, result.lineCount), isWarning: true);
    } else if (result.closed.isNotEmpty) {
      showTopSnackBar(context, l10n.commandWindowClosedMidSend(names(result.closed)), isWarning: true);
    } else if (result.notConnected.isNotEmpty && !result.cancelled) {
      showTopSnackBar(context, l10n.commandWindowNotConnected(names(result.notConnected)), isWarning: true);
    }
    _focus.requestFocus();
  }

  /// The names of sessions, as a notice says them (masked while recording).
  String Function(List<String>) _namesOf(Map<String, SessionState> sessions) => (ids) => [
        for (final id in ids) Redactable.host(commandWindowSessionName(sessions[id], id)).display,
      ].join(', ');

  // ── Typing live ───────────────────────────────────────────────────

  Future<void> _setLive(bool on) async {
    setState(() {
      _live = on;
      _liveSent = '';
      _historyAt = null;
    });
    if (on) {
      // What is in the box is typed when the next key is.
      _liveSent = '';
      _text.clear();
      await _askPlaintextForLive();
    } else {
      _plaintextOk.clear();
      _plaintextNo.clear();
    }
    if (mounted) _focus.requestFocus();
  }

  /// Asks once about the Telnet sessions among the targets that were not
  /// asked about yet: what is typed live goes to them only on a yes.
  Future<void> _askPlaintextForLive() async {
    final notifier = ref.read(activeSessionsProvider.notifier);
    final sessions = ref.read(activeSessionsProvider);
    final ask = [
      for (final id in _connected(_targetIds()))
        if (notifier.isTelnet(id) && !_plaintextOk.contains(id) && !_plaintextNo.contains(id)) id,
    ];
    if (ask.isEmpty) return;
    final ok = await ref.read(commandWindowPlaintextConfirmProvider)([
      for (final id in ask) Redactable.host(commandWindowSessionName(sessions[id], id)).display,
    ]);
    (ok == true ? _plaintextOk : _plaintextNo).addAll(ask);
    if (mounted) setState(() {});
  }

  /// The sessions what is typed live goes to now: connected, and a Telnet
  /// one only after a yes.
  List<String> _liveTargets() {
    final notifier = ref.read(activeSessionsProvider.notifier);
    return [
      for (final id in _connected(_targetIds()))
        if (!notifier.isTelnet(id) || _plaintextOk.contains(id)) id,
    ];
  }

  void _typeLive(TerminalTyped typed) {
    final sessions = ref.read(activeSessionsProvider.notifier);
    for (final id in _liveTargets()) {
      sessions.typeAsPerson(id, typed);
    }
  }

  KeyEventResult _liveKey(KeyEvent event, HardwareKeyboard keys) {
    final key = event.logicalKey;
    TerminalKey? special;
    if (key == LogicalKeyboardKey.enter || key == LogicalKeyboardKey.numpadEnter) {
      unawaited(_liveEnter(_text.text));
      return KeyEventResult.handled;
    } else if (key == LogicalKeyboardKey.escape) {
      special = TerminalKey.escape;
    } else if (key == LogicalKeyboardKey.tab) {
      special = TerminalKey.tab;
    } else if (key == LogicalKeyboardKey.arrowUp) {
      special = TerminalKey.arrowUp;
    } else if (key == LogicalKeyboardKey.arrowDown) {
      special = TerminalKey.arrowDown;
    } else if (key == LogicalKeyboardKey.arrowLeft) {
      special = TerminalKey.arrowLeft;
    } else if (key == LogicalKeyboardKey.arrowRight) {
      special = TerminalKey.arrowRight;
    } else if (key == LogicalKeyboardKey.backspace && _text.text.isEmpty) {
      special = TerminalKey.backspace;
    }
    if (special != null) {
      _typeLive(TypedKey(special, shift: keys.isShiftPressed, alt: keys.isAltPressed, ctrl: keys.isControlPressed));
      return KeyEventResult.handled;
    }
    // Ctrl and a letter: the terminal's (Ctrl+C above all), not the box's.
    final label = key.keyLabel;
    if (keys.isControlPressed && !keys.isMetaPressed && label.length == 1) {
      final c = label.toLowerCase().codeUnitAt(0);
      if (c >= 0x61 && c <= 0x7a) {
        _typeLive(TypedChar(c, ctrl: true));
        // Ctrl+C and Ctrl+U give the line up: the box starts again.
        if (c == 0x63 || c == 0x75) _restartLiveLine();
        return KeyEventResult.handled;
      }
    }
    return KeyEventResult.ignored;
  }

  void _restartLiveLine() {
    _liveSent = '';
    _text.clear();
  }

  /// The box's text changed while typing live: what changed goes to the
  /// targets (characters typed, or Backspace for what went), and a line
  /// end (a phone keyboard's Enter) enters the line.
  void _onChanged(String text) {
    if (!_live) {
      if (_historyAt != null) setState(() => _historyAt = null);
      setState(() {});
      return;
    }
    final end = text.indexOf('\n');
    final line = end < 0 ? text : text.substring(0, end);
    _typeDiff(line);
    if (end >= 0) unawaited(_liveEnter(line));
  }

  void _typeDiff(String text) {
    final was = _liveSent;
    var same = 0;
    while (same < was.length && same < text.length && was.codeUnitAt(same) == text.codeUnitAt(same)) {
      same++;
    }
    for (var i = 0; i < was.substring(same).runes.length; i++) {
      _typeLive(const TypedKey(TerminalKey.backspace));
    }
    final added = text.substring(same);
    if (added.isNotEmpty) _typeLive(TypedText(added));
    _liveSent = text;
  }

  /// Enter while typing live: the line typed is checked first (the risky
  /// command question names every target; a no clears the line there), then
  /// Enter goes.
  Future<void> _liveEnter(String line) async {
    _restartLiveLine();
    final targets = _liveTargets();
    if (targets.isEmpty) return;
    final container = ProviderScope.containerOf(context, listen: false);
    if (container.read(dangerousCommandProtectionProvider)) {
      final matches = DangerousCommandService.checkFilled(line);
      if (matches.isNotEmpty) {
        final sessions = container.read(activeSessionsProvider);
        final ok = await container.read(broadcastConfirmProvider)(
          line.trim(),
          matches,
          [for (final id in targets) commandWindowSessionName(sessions[id], id)],
          [for (final id in targets) sessions[id]?.connectionId],
        );
        if (ok != true) {
          // (The line stands typed at their prompts: Ctrl+U takes it away.)
          _typeLive(const TypedText('\x15'));
          if (mounted) _focus.requestFocus();
          return;
        }
      }
    }
    // Read before Enter goes: a line that does not stand at a target's prompt
    // was typed where the host hides it (a password's prompt), and the
    // history keeps none of it.
    final typed = line.trim();
    final sessions = container.read(activeSessionsProvider.notifier);
    final shown = _liveTargets().every((id) => sessions.cursorLine(id)?.trimRight().endsWith(typed) ?? true);
    _typeLive(const TypedKey(TerminalKey.enter));
    if (typed.isNotEmpty) container.read(commandWindowHistoryProvider.notifier).add(line, shown: shown);
    if (mounted) _focus.requestFocus();
  }

  // ── Choose, history ───────────────────────────────────────────────

  Future<void> _choose() async {
    final now = _target;
    final picked = await showZestModal<Set<String>>(
      context: context,
      size: ZestModalSize.compact,
      child: _ChooseSessions(
        initial: now.kind == CommandWindowTargetKind.chosen ? now.chosen : _connected(_targetIds()).toSet(),
      ),
    );
    if (picked == null || !mounted) return;
    _setTarget(CommandWindowTarget(CommandWindowTargetKind.chosen, picked));
    _focus.requestFocus();
  }

  Future<void> _showHistory() async {
    final picked = await showZestModal<String>(
      context: context,
      size: ZestModalSize.compact,
      child: const _HistoryList(),
    );
    if (picked == null || !mounted) return;
    _historyAt = null;
    _text.value = TextEditingValue(text: picked, selection: TextSelection.collapsed(offset: picked.length));
    setState(() {});
    _focus.requestFocus();
  }

  void _clearHistory() {
    ref.read(commandWindowHistoryProvider.notifier).clear();
    _historyAt = null;
    showTopSnackBar(context, AppLocalizations.of(context)!.commandWindowHistoryCleared, isSuccess: true);
  }

  // ── Building ──────────────────────────────────────────────────────

  String _targetLabel(AppLocalizations l10n, CommandWindowTarget t) => switch (t.kind) {
        CommandWindowTargetKind.session => l10n.commandWindowTargetSession,
        CommandWindowTargetKind.tab => l10n.commandWindowTargetTab,
        CommandWindowTargetKind.connected => l10n.commandWindowTargetConnected,
        CommandWindowTargetKind.chosen => l10n.commandWindowTargetChosen,
      };

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    // Rebuilt as sessions come and go, the targets change and the history.
    ref.watch(activeSessionsProvider);
    ref.watch(commandWindowTargetsProvider);
    ref.watch(commandWindowHistoryProvider);
    ref.listen(commandWindowFocusAskProvider, (_, _) => _focus.requestFocus());
    final delay = ref.watch(commandWindowDelayProvider);
    final target = _target;
    final count = (_live ? _liveTargets() : _connected(_targetIds())).length;
    final sendKey = formatShortcutKey(ShortcutKey(
      keyId: LogicalKeyboardKey.enter.keyId,
      ctrl: !_mac,
      meta: _mac,
    ));

    final targetButton = PopupMenuButton<String>(
      key: const ValueKey('command-window-target'),
      tooltip: l10n.commandWindowSendTo,
      onSelected: (v) {
        switch (v) {
          case 'session':
            _setTarget(CommandWindowTarget.thisSession);
          case 'tab':
            _setTarget(const CommandWindowTarget(CommandWindowTargetKind.tab));
          case 'connected':
            _setTarget(const CommandWindowTarget(CommandWindowTargetKind.connected));
          case 'choose':
            unawaited(_choose());
        }
      },
      itemBuilder: (_) => [
        _checkItem('session', l10n.commandWindowTargetSession, target.kind == CommandWindowTargetKind.session),
        if (widget.tabId != null)
          _checkItem('tab', l10n.commandWindowTargetTab, target.kind == CommandWindowTargetKind.tab),
        _checkItem('connected', l10n.commandWindowTargetConnected, target.kind == CommandWindowTargetKind.connected),
        _checkItem('choose', l10n.commandWindowTargetChoose, target.kind == CommandWindowTargetKind.chosen),
      ],
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(
          color: AppColors.v3Elevated,
          borderRadius: BorderRadius.circular(6),
          border: Border.all(color: AppColors.v3BorderSubtle),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: Text(
                _targetLabel(l10n, target),
                key: const ValueKey('command-window-target-label'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12, color: AppColors.v3TextPrimary),
              ),
            ),
            const SizedBox(width: 6),
            Container(
              key: const ValueKey('command-window-target-count'),
              padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
              decoration: BoxDecoration(
                color: count == 0 ? AppColors.v3Surface : AppColors.v3AccentPrimary.withValues(alpha: 0.18),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                '$count',
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  fontFeatures: const [FontFeature.tabularFigures()],
                  color: count == 0 ? AppColors.v3TextTertiary : AppColors.v3AccentInk,
                ),
              ),
            ),
            const SizedBox(width: 4),
            Icon(LucideIcons.chevronDown, size: 12, color: AppColors.v3TextTertiary),
          ],
        ),
      ),
    );

    final menu = PopupMenuButton<String>(
      key: const ValueKey('command-window-menu'),
      tooltip: l10n.commandWindowMenu,
      icon: Icon(LucideIcons.moreHorizontal, size: 16, color: AppColors.v3TextSecondary),
      onSelected: (v) {
        switch (v) {
          case 'live':
            unawaited(_setLive(!_live));
          case 'history':
            unawaited(_showHistory());
          case 'clear':
            _clearHistory();
          default:
            if (v.startsWith('delay-')) {
              ref.read(commandWindowDelayProvider.notifier).set(int.parse(v.substring(6)));
            }
        }
      },
      itemBuilder: (_) => [
        _checkItem('live', l10n.commandWindowLive, _live),
        const PopupMenuDivider(height: 9),
        PopupMenuItem<String>(
          enabled: false,
          height: 28,
          child: Text(
            l10n.commandWindowDelay,
            style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: AppColors.v3TextTertiary),
          ),
        ),
        for (final ms in kCommandWindowDelays)
          _checkItem('delay-$ms', _delayLabel(l10n, ms), delay == ms),
        const PopupMenuDivider(height: 9),
        _item('history', LucideIcons.history, l10n.commandWindowHistory),
        _item('clear', LucideIcons.eraser, l10n.commandWindowClearHistory, color: AppColors.v3Error),
      ],
    );

    final header = Container(
      height: widget.sheet ? null : math.max(36, minTapTarget(context) + 1),
      padding: EdgeInsets.only(left: 12, right: 4, top: widget.sheet ? 6 : 0, bottom: widget.sheet ? 4 : 0),
      decoration: BoxDecoration(
        color: widget.sheet ? null : AppColors.v3Surface,
        border: widget.sheet ? null : Border(bottom: BorderSide(color: AppColors.v3BorderSubtle)),
      ),
      child: WordsRow(
        children: [
          Icon(LucideIcons.textCursorInput, size: 14, color: AppColors.v3TextSecondary),
          const SizedBox(width: 8),
          Flexible(
            child: Text(
              l10n.commandWindowTitle,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: AppColors.v3TextPrimary),
            ),
          ),
          const SizedBox(width: 10),
          Flexible(flex: 2, child: targetButton),
          const Spacer(),
          menu,
          IconButton(
            key: const ValueKey('command-window-close'),
            tooltip: l10n.commandWindowClose,
            icon: Icon(LucideIcons.x, size: 16, color: AppColors.v3TextSecondary),
            onPressed: widget.onClose,
          ),
        ],
      ),
    );

    final incognito = ref.watch(keyboardIncognitoProvider);
    final field = Semantics(label: l10n.commandWindowHint, child: TextField(
      key: const ValueKey('command-window-field'),
      controller: _text,
      focusNode: _focus,
      // (Typing live it holds the line being typed; still a box of lines, so
      // that a phone keyboard's Enter is a line end it can see, and send.)
      minLines: _live ? 1 : (widget.sheet ? 3 : 2),
      maxLines: _live ? 2 : 6,
      keyboardType: TextInputType.multiline,
      textInputAction: TextInputAction.newline,
      autocorrect: false,
      enableSuggestions: !incognito,
      enableIMEPersonalizedLearning: !incognito,
      smartDashesType: SmartDashesType.disabled,
      smartQuotesType: SmartQuotesType.disabled,
      onChanged: _onChanged,
      style: TextStyle(fontFamily: 'JetBrainsMono', fontSize: 13, height: 1.4, color: AppColors.v3TextPrimary),
      decoration: InputDecoration(
        isDense: true,
        hintText: _live ? l10n.commandWindowLiveHint : l10n.commandWindowHint,
        hintStyle: TextStyle(fontSize: 12.5, color: AppColors.v3TextTertiary),
        filled: true,
        fillColor: AppColors.v3Background,
        contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(8),
          borderSide: BorderSide(color: AppColors.v3BorderSubtle),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(8),
          borderSide: BorderSide(color: _live ? AppColors.v3AccentPrimary : AppColors.v3BorderSubtle),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(8),
          borderSide: BorderSide(color: AppColors.v3AccentPrimary),
        ),
      ),
    ));

    final status = Text(
      _live
          ? l10n.commandWindowLiveOn
          : (widget.sheet ? l10n.commandWindowLinesHint : l10n.commandWindowKeysHint(sendKey)),
      key: const ValueKey('command-window-status'),
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(fontSize: 11.5, color: _live ? AppColors.v3AccentInk : AppColors.v3TextTertiary),
    );

    final send = ZestButton(
      key: const ValueKey('command-window-send'),
      label: l10n.commandWindowSend,
      icon: LucideIcons.send,
      variant: ZestButtonVariant.primary,
      size: widget.sheet ? ZestButtonSize.large : ZestButtonSize.medium,
      isLoading: _sending,
      onPressed: _live || _text.text.trim().isEmpty ? null : () => unawaited(_send()),
    );

    final body = Padding(
      padding: EdgeInsets.fromLTRB(12, 8, 12, widget.sheet ? 12 : 8),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          CommandWindowKeys(live: _live, child: field),
          if (_live) ...[
            const SizedBox(height: 8),
            _LiveKeys(onKey: (typed, {bool restart = false}) {
              _typeLive(typed);
              if (restart) _restartLiveLine();
              _focus.requestFocus();
            }),
          ],
          const SizedBox(height: 8),
          if (widget.sheet) ...[
            status,
            if (!_live) ...[const SizedBox(height: 10), send],
          ] else
            Row(
              children: [
                Expanded(child: status),
                if (!_live) ...[const SizedBox(width: 12), send],
              ],
            ),
        ],
      ),
    );

    final panel = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [header, body],
    );
    if (widget.sheet) return panel;
    return Container(
      key: const ValueKey('command-window-dock'),
      decoration: BoxDecoration(
        color: AppColors.v3Surface,
        border: Border(top: BorderSide(color: AppColors.v3BorderSubtle)),
      ),
      child: panel,
    );
  }

  String _delayLabel(AppLocalizations l10n, int ms) => switch (ms) {
        0 => l10n.commandWindowDelayNone,
        100 => l10n.commandWindowDelay100,
        500 => l10n.commandWindowDelay500,
        _ => l10n.commandWindowDelay1s,
      };

  PopupMenuItem<String> _checkItem(String value, String label, bool on) => PopupMenuItem<String>(
        key: ValueKey('command-window-item-$value'),
        value: value,
        height: menuRowHeight(context),
        child: Row(
          children: [
            SizedBox(
              width: 18,
              child: on ? Icon(LucideIcons.check, size: 14, color: AppColors.v3AccentInk) : null,
            ),
            const SizedBox(width: 8),
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 13, color: AppColors.v3TextPrimary),
              ),
            ),
          ],
        ),
      );

  PopupMenuItem<String> _item(String value, IconData icon, String label, {Color? color}) => PopupMenuItem<String>(
        key: ValueKey('command-window-item-$value'),
        value: value,
        height: menuRowHeight(context),
        child: Row(
          children: [
            Icon(icon, size: 14, color: color ?? AppColors.v3TextSecondary),
            const SizedBox(width: 12),
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 13, color: color ?? AppColors.v3TextPrimary),
              ),
            ),
          ],
        ),
      );
}

/// Around the command window's box: whether it types live. While it does, the
/// shell takes the box for a terminal (the keys a terminal's program uses, Ctrl
/// and a letter above all, are left to it, not taken for the app's shortcuts).
class CommandWindowKeys extends StatelessWidget {
  const CommandWindowKeys({super.key, required this.live, required this.child});

  final bool live;
  final Widget child;

  /// Whether the keyboard is in a command window that types live.
  static bool liveHasFocus() =>
      FocusManager.instance.primaryFocus?.context?.findAncestorWidgetOfExactType<CommandWindowKeys>()?.live ?? false;

  @override
  Widget build(BuildContext context) => child;
}

/// While typing live: the keys a phone's keyboard lacks, typed into the
/// targets (Esc, Tab, Ctrl+C, the arrows).
class _LiveKeys extends StatelessWidget {
  const _LiveKeys({required this.onKey});

  final void Function(TerminalTyped typed, {bool restart}) onKey;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    Widget key(String id, String label, String semantic, VoidCallback onTap) => Padding(
          padding: const EdgeInsets.only(right: 6),
          child: Semantics(
            button: true,
            label: semantic,
            excludeSemantics: true,
            child: Material(
              color: AppColors.v3Elevated,
              borderRadius: BorderRadius.circular(6),
              child: InkWell(
                key: ValueKey('command-window-key-$id'),
                borderRadius: BorderRadius.circular(6),
                onTap: onTap,
                child: Container(
                  constraints: const BoxConstraints(minWidth: 40, minHeight: 32),
                  alignment: Alignment.center,
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  child: Text(
                    label,
                    style: TextStyle(fontFamily: 'JetBrainsMono', fontSize: 12, color: AppColors.v3TextSecondary),
                  ),
                ),
              ),
            ),
          ),
        );
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          key('esc', 'ESC', l10n.softKbKeyLabel('ESC'), () => onKey(const TypedKey(TerminalKey.escape))),
          key('tab', 'TAB', l10n.softKbTabKey, () => onKey(const TypedKey(TerminalKey.tab))),
          key('ctrl-c', '^C', l10n.softKbKeyLabel('Ctrl+C'),
              () => onKey(TypedChar('c'.codeUnitAt(0), ctrl: true), restart: true)),
          key('up', '↑', l10n.softKbArrowKeyLabel('↑'), () => onKey(const TypedKey(TerminalKey.arrowUp))),
          key('down', '↓', l10n.softKbArrowKeyLabel('↓'), () => onKey(const TypedKey(TerminalKey.arrowDown))),
          key('left', '←', l10n.softKbArrowKeyLabel('←'), () => onKey(const TypedKey(TerminalKey.arrowLeft))),
          key('right', '→', l10n.softKbArrowKeyLabel('→'), () => onKey(const TypedKey(TerminalKey.arrowRight))),
        ],
      ),
    );
  }
}

/// Choose: the connected sessions, each ticked or not; Done gives the ones
/// ticked.
class _ChooseSessions extends ConsumerStatefulWidget {
  const _ChooseSessions({required this.initial});

  final Set<String> initial;

  @override
  ConsumerState<_ChooseSessions> createState() => _ChooseSessionsState();
}

class _ChooseSessionsState extends ConsumerState<_ChooseSessions> {
  late final Set<String> _picked = {...widget.initial};

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final sessions = ref.watch(activeSessionsProvider);
    final notifier = ref.read(activeSessionsProvider.notifier);
    final noShell = {...notifier.filesOnlySessionIds, ...notifier.screenSessionIds};
    final shown = [
      for (final e in sessions.entries)
        if (e.value.status == SessionStatus.connected && !e.value.isHidden && !noShell.contains(e.key)) e,
    ];
    return ZestDialogShell(
      size: ZestModalSize.compact,
      tone: ZestDialogTone.neutral,
      icon: LucideIcons.listChecks,
      title: l10n.commandWindowChooseTitle,
      body: shown.isEmpty
          ? Padding(
              padding: const EdgeInsets.symmetric(vertical: 16),
              child: Text(l10n.commandWindowNoTargets, style: TextStyle(fontSize: 13, color: AppColors.v3TextTertiary)),
            )
          : Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final e in shown)
                  SessionCheckRow(
                    key: ValueKey('command-window-choose-${e.key}'),
                    session: e.value,
                    receives: _picked.contains(e.key),
                    onChanged: (on) => setState(() => on ? _picked.add(e.key) : _picked.remove(e.key)),
                  ),
              ],
            ),
      primaryAction: (
        label: l10n.done,
        icon: LucideIcons.check,
        onPressed: () => Navigator.of(context).pop({
          for (final e in shown)
            if (_picked.contains(e.key)) e.key,
        }),
      ),
      secondaryAction: (label: l10n.cancel, onPressed: () => Navigator.of(context).pop()),
    );
  }
}

/// What was sent from the window, the last first: one picked is put back in
/// the box. Nothing is shown while recording mode is on.
class _HistoryList extends ConsumerWidget {
  const _HistoryList();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final recording = ref.watch(recordingModeProvider);
    final history = ref.watch(commandWindowHistoryProvider);
    final Widget list;
    if (recording) {
      list = _note(l10n.commandWindowHistoryOff);
    } else if (history.isEmpty) {
      list = _note(l10n.commandWindowHistoryEmpty);
    } else {
      list = Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final (i, text) in history.indexed)
            InkWell(
              key: ValueKey('command-window-history-$i'),
              borderRadius: BorderRadius.circular(6),
              onTap: () => Navigator.of(context).pop(text),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 7),
                child: Text(
                  text,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontFamily: 'JetBrainsMono', fontSize: 12.5, color: AppColors.v3TextPrimary),
                ),
              ),
            ),
        ],
      );
    }
    return ZestDialogShell(
      size: ZestModalSize.compact,
      tone: ZestDialogTone.neutral,
      icon: LucideIcons.history,
      title: l10n.commandWindowHistory,
      subtitle: l10n.commandWindowHistoryNote,
      body: list,
      secondaryAction: (label: l10n.close, onPressed: () => Navigator.of(context).pop()),
    );
  }

  Widget _note(String text) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 16),
        child: Text(text, style: TextStyle(fontSize: 13, color: AppColors.v3TextTertiary)),
      );
}
