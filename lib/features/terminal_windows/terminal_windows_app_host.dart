// The terminal windows' way to the main window's state: its sessions, its
// tabs, its settings (TerminalWindowsHost).

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:xterm/xterm.dart';
import 'package:window_manager/window_manager.dart';
import 'package:zestssh/features/button_bar/button_bar_providers.dart';
import 'package:zestssh/features/button_bar/key_mappings.dart';
import 'package:zestssh/features/button_bar/zest_action.dart';
import 'package:zestssh/features/command_window/command_window.dart';
import 'package:zestssh/features/highlights/highlight_set_providers.dart' show hostHighlightSetRulesProvider;
import 'package:zestssh/features/highlights/pinned_highlights.dart';
import 'package:zestssh/features/highlights/pinned_highlights_ui.dart' show pinRefusalText;
import 'package:zestssh/features/logon_actions/logon_actions_strip.dart' show logonStripText;
import 'package:zestssh/features/logon_actions/logon_run.dart';
import 'package:zestssh/features/logon_actions/logon_session.dart';
import 'package:zestssh/features/shortcuts/shortcut_action.dart';
import 'package:zestssh/features/shortcuts/shortcut_key.dart';
import 'package:zestssh/features/shortcuts/shortcut_words.dart';
import 'package:zestssh/features/terminal/terminal_dictation.dart';
import 'package:zestssh/features/terminal_windows/terminal_window_protocol.dart';
import 'package:zestssh/services/dangerous_command_service.dart';
import 'package:zestssh/utils/error_kind.dart';
import 'package:zestssh/utils/error_report.dart';
import 'package:zestssh/utils/report_scrub.dart';
import 'package:zestssh/utils/logger.dart';
import 'package:zestssh/features/terminal_windows/terminal_windows.dart';
import 'package:zestssh/features/triggers/trigger_engine.dart' show effectiveHighlightRules;
import 'package:zestssh/features/triggers/trigger_runtime.dart' show triggerRuntimeProvider;
import 'package:zestssh/features/zmodem/zmodem_link.dart';
import 'package:zestssh/features/zmodem/zmodem_session.dart';
import 'package:zestssh/features/zmodem/zmodem_strip.dart'
    show zmodemAcceptDownload, zmodemAcceptUpload, zmodemReport, zmodemStripText;
import 'package:zestssh/features/zmodem/zmodem_words.dart' show zmodemEndCode;
import 'package:zestssh/l10n/l10n_global.dart';
import 'package:zestssh/ui/screens/desktop/widgets/transcript_actions.dart' show TranscriptActions;
import 'package:zestssh/providers/locale_providers.dart' show appLocaleProvider;
import 'package:zestssh/providers/shortcut_overrides_provider.dart' show shortcutBindingsProvider;
import 'package:zestssh/providers/theme_providers.dart' show appThemeProvider, customAccentColorProvider;
import 'package:zestssh/models/enums.dart';
import 'package:zestssh/models/redactable.dart';
import 'package:zestssh/models/work_tab.dart';
import 'package:zestssh/providers/connection_providers.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/desktop_providers.dart';
import 'package:zestssh/providers/purchase_providers.dart' show freeSessionLimit, isProProvider;
import 'package:zestssh/providers/security_providers.dart';
import 'package:zestssh/providers/settings_providers.dart';
import 'package:zestssh/providers/terminal_providers.dart';
import 'package:zestssh/providers/work_tabs_provider.dart';

/// [TerminalWindowsHost] on the app's providers ([container], the main
/// window's).
class TerminalWindowsAppHost implements TerminalWindowsHost {
  TerminalWindowsAppHost(this.container);

  final ProviderContainer container;

  T _read<T>(ProviderListenable<T> p) => container.read(p);

  @override
  Map<String, SessionState> get sessions => _read(activeSessionsProvider);

  @override
  VoidCallback listenSessions(VoidCallback onChange) {
    final sub = container.listen<Map<String, SessionState>>(activeSessionsProvider, (_, _) => onChange());
    return sub.close;
  }

  @override
  bool get locked => _read(isAppLockedProvider);

  @override
  bool movable(String tabId) {
    final tab = _read(workTabsProvider).tabs.where((t) => t.id == tabId).firstOrNull;
    // Terminals only: the SFTP dock, a host that gives files only and a
    // remote screen (which has a window of its own) stay in the main window.
    final notifier = container.read(activeSessionsProvider.notifier);
    return tab != null &&
        tabMovableToWindow(tab, sessions,
            filesOnly: _read(filesOnlySessionsProvider),
            screens: _read(screenSessionsProvider),
            tmux: {for (final s in tab.sessionIds) if (notifier.tmuxActive(s)) s});
    // (move_to_window.dart's tmuxSessionsOf, for the menus, says the same.)
  }

  @override
  WorkTab? takeTab(String tabId) => container.read(workTabsProvider.notifier).takeTab(tabId);

  @override
  void returnTab(WorkTab tab) => container.read(workTabsProvider.notifier).returnTab(tab);

  @override
  void setAway(Iterable<String> ids, bool away) {
    final detached = container.read(detachedSessionsProvider.notifier);
    for (final id in ids) {
      if (id.isEmpty) continue;
      away ? detached.detach(id) : detached.reattach(id);
    }
  }

  @override
  bool type(String sessionId, TerminalTyped typed) =>
      container.read(activeSessionsProvider.notifier).typeAsPerson(sessionId, typed);

  @override
  bool send(String sessionId, Uint8List bytes) =>
      container.read(activeSessionsProvider.notifier).sendInput(sessionId, bytes);

  @override
  void resize(String sessionId, int columns, int rows) {
    final terminal = sessions[sessionId]?.session?.terminal;
    if (terminal == null || (terminal.viewWidth == columns && terminal.viewHeight == rows)) return;
    terminal.resize(columns, rows);
  }

  @override
  Future<void> endSessions(List<String> ids) async {
    final notifier = container.read(activeSessionsProvider.notifier);
    for (final id in ids) {
      if (id.isNotEmpty) await notifier.endSession(id);
    }
  }

  @override
  void reconnect(String sessionId) => container.read(activeSessionsProvider.notifier).reconnectNow(sessionId);

  /// The kinds of host whose sessions are terminals.
  static const _terminalProtocols = {
    ConnectionProtocol.ssh,
    ConnectionProtocol.mosh,
    ConnectionProtocol.et,
    ConnectionProtocol.telnet,
    ConnectionProtocol.serial,
    ConnectionProtocol.localShell,
    ConnectionProtocol.demo,
  };

  @override
  List<TermWindowHost> hosts() {
    final all = _read(connectionsWithDetailsProvider).valueOrNull ?? const [];
    final kinds = {for (final p in _terminalProtocols) p.name};
    final list = [
      for (final c in all)
        if (kinds.contains(c.connection.protocol))
          TermWindowHost(
            id: c.connection.id,
            label: Redactable.host(c.connection.label.isEmpty ? c.connection.host : c.connection.label).display,
            detail: c.connection.host.isEmpty ? '' : Redactable.address(c.connection.host).display,
            unencrypted: c.connection.protocol == ConnectionProtocol.telnet.name,
          ),
    ]..sort((a, b) => a.label.toLowerCase().compareTo(b.label.toLowerCase()));
    return list;
  }

  @override
  Future<({String? sessionId, String? refusal})> openHost(String connectionId) async {
    final all = _read(connectionsWithDetailsProvider).valueOrNull ?? const [];
    final match = all.where((c) => c.connection.id == connectionId).firstOrNull;
    if (match == null) return (sessionId: null, refusal: null);
    final tabs = container.read(workTabsProvider.notifier);
    final before = _read(workTabsProvider).activeTabId;
    // A session of its own, also for a host open already in the main
    // window: that one stays where it is.
    final sessionId = container.read(activeSessionsProvider.notifier).startSession(match.connection, allowDuplicate: true);
    if (sessionId == null) {
      return (sessionId: null, refusal: gl10n.desktopShellFreeTierLimit(freeSessionLimit));
    }
    // The main window gave it a tab as it started: it is the window's.
    final tab = tabs.tabContaining(sessionId);
    if (tab != null) tabs.takeTab(tab.id, thenActive: before);
    return (sessionId: sessionId, refusal: null);
  }

  @override
  TermWindowLook look() {
    final style = _read(terminalStyleProvider);
    final shown = _read(cursorVisibilityProvider);
    return TermWindowLook(
      fontSize: style.fontSize,
      fontFamily: style.fontFamily,
      fontFallback: style.fontFamilyFallback,
      ligatures: style.enableLigatures,
      cursor: switch (_read(cursorStyleProvider)) {
        TerminalCursorShape.block => TerminalCursorType.block.name,
        TerminalCursorShape.underline => TerminalCursorType.underline.name,
        TerminalCursorShape.verticalBar => TerminalCursorType.verticalBar.name,
      },
      cursorBlink: _read(cursorBlinkProvider),
      cursorHidden: shown == TerminalCursorVisibility.never,
      cursorHiddenWhileOutput: shown == TerminalCursorVisibility.notDuringOutput,
      margin: _read(terminalMarginProvider),
      copyOnSelect: _read(copyOnSelectProvider),
      rightClickPaste: _read(desktopRightClickPasteProvider),
      middleClickPaste: _read(desktopMiddleClickPasteProvider),
      dangerGuard: _read(dangerousCommandProtectionProvider),
      altIsMeta: _read(optionAsMetaProvider),
      scrollback: _read(scrollbackLinesProvider),
      shortcuts: _read(sharedPreferencesProvider).getString('shortcut_overrides'),
      // The keys alone: what each types or runs stays here.
      sendKeys: [for (final m in _read(keyMappingsProvider)) m.key.toJson()],
      voice: _read(voiceInputSupportedProvider),
    );
  }

  @override
  Map<String, Object?> appLook() {
    final accent = _read(customAccentColorProvider);
    // (No language named where the app follows the system's: a window does
    // then too.)
    final locale = _read(appLocaleProvider);
    return {
      'locale': ?locale?.toString(),
      'theme': _read(appThemeProvider).colorScheme.toJson(),
      'accent': ?accent?.toARGB32(),
    };
  }

  /// What a window's look is read from: a change of any of them is a change
  /// of it.
  static final List<ProviderListenable<Object?>> _lookProviders = [
    terminalStyleProvider,
    cursorStyleProvider,
    cursorBlinkProvider,
    cursorVisibilityProvider,
    terminalMarginProvider,
    copyOnSelectProvider,
    desktopRightClickPasteProvider,
    desktopMiddleClickPasteProvider,
    dangerousCommandProtectionProvider,
    optionAsMetaProvider,
    scrollbackLinesProvider,
    shortcutBindingsProvider,
    keyMappingsProvider,
    terminalThemeProvider,
    appThemeProvider,
    customAccentColorProvider,
    appLocaleProvider,
  ];

  @override
  VoidCallback listenLook(VoidCallback onChange) {
    final subs = <ProviderSubscription<Object?>>[
      for (final p in _lookProviders) container.listen<Object?>(p, (_, _) => onChange()),
    ];
    // A host's own terminal colours (its form): each host of a session open
    // now is listened to, anew as the sessions change.
    final hosts = <String, ProviderSubscription<Object?>>{};
    void follow() {
      final open = {for (final s in sessions.values) ?s.connectionId};
      for (final id in hosts.keys.where((id) => !open.contains(id)).toList()) {
        hosts.remove(id)?.close();
      }
      for (final id in open) {
        hosts[id] ??= container.listen<Object?>(hostTerminalThemeProvider(id), (_, _) => onChange());
      }
    }

    follow();
    subs.add(container.listen<Object?>(activeSessionsProvider, (_, _) => follow()));
    return () {
      for (final s in [...subs, ...hosts.values]) {
        s.close();
      }
    };
  }

  @override
  List<TermWindowButton>? barOf(String sessionId) {
    final bar = _read(sessionButtonBarProvider(sessionId));
    // As under a session's header in the main window (ButtonBarStrip), but
    // an empty bar, which there offers its + to add a button: bars are
    // edited in the main window.
    if (bar.buttons.isEmpty || !buttonBarShows(_read(buttonBarShownProvider), hasButtons: true)) return null;
    return [
      for (final b in bar.buttons)
        TermWindowButton(id: b.id, label: Redactable.freeText(b.label).display, icon: b.icon, color: b.color),
    ];
  }

  @override
  VoidCallback listenShown(VoidCallback onChange) {
    final subs = <ProviderSubscription<Object?>>[
      for (final ProviderListenable<Object?> p in [buttonBarsProvider, buttonBarShownProvider, allConnectionsProvider])
        container.listen<Object?>(p, (_, _) => onChange()),
    ];
    // What is a session's own (its logon actions as they run): each session
    // open now is listened to, anew as the sessions change.
    final own = <String, ProviderSubscription<Object?>>{};
    final transfers = <String, ProviderSubscription<Object?>>{};
    final tmuxAsks = <String, ProviderSubscription<Object?>>{};
    final sets = <String, ProviderSubscription<Object?>>{};
    void follow() {
      final open = sessions.keys.toSet();
      for (final id in own.keys.where((id) => !open.contains(id)).toList()) {
        own.remove(id)?.close();
      }
      for (final id in open) {
        own[id] ??= container.listen<Object?>(logonRunViewProvider(id), (_, _) => onChange());
        transfers[id] ??= container.listen<Object?>(zmodemViewProvider(id), (_, _) => onChange());
        tmuxAsks[id] ??= container.listen<Object?>(tmuxStartQuestionProvider(id), (_, _) => onChange());
      }
      for (final id in tmuxAsks.keys.where((id) => !open.contains(id)).toList()) {
        tmuxAsks.remove(id)?.close();
      }
      for (final id in transfers.keys.where((id) => !open.contains(id)).toList()) {
        transfers.remove(id)?.close();
      }
      // A highlight set put on a host or its group, changed or taken off.
      final hosts = {for (final s in sessions.values) ?s.connectionId};
      for (final id in sets.keys.where((id) => !hosts.contains(id)).toList()) {
        sets.remove(id)?.close();
      }
      for (final id in hosts) {
        sets[id] ??= container.listen<Object?>(hostHighlightSetRulesProvider(id), (_, _) => onChange());
      }
    }

    follow();
    subs
      ..add(container.listen<Object?>(activeSessionsProvider, (_, _) => follow()))
      // Pins made or taken away, in the main window or from a window.
      ..add(container.listen<Object?>(pinnedHighlightsProvider, (_, _) => onChange()))
      // Speech to text listening, and what it hears.
      ..add(container.listen<Object?>(dictationProvider, (_, _) => onChange()));
    // The alert rules' highlights.
    final alerts = _read(triggerRuntimeProvider).revision..addListener(onChange);
    return () {
      alerts.removeListener(onChange);
      for (final s in [...subs, ...own.values, ...transfers.values, ...tmuxAsks.values, ...sets.values]) {
        s.close();
      }
    };
  }

  @override
  Future<TermWindowDone> dictate(String sessionId) async {
    final run = _read(sessionActionRunnerProvider).dictate;
    if (run == null || !_read(voiceInputSupportedProvider)) return TermWindowDone.none;
    // Squeezed's question, where the account has not got it, is asked in
    // the main window.
    if (!_read(dictationProvider).listening && !_read(isProProvider)) unawaited(focusMain());
    String? said;
    await run(sessionId, say: (text) => said = text);
    return said == null ? TermWindowDone.none : TermWindowDone(say: said);
  }

  /// Speech to text's line of the session [sessionId], while it listens for
  /// it: what it hears, what it typed last, and Stop listening (the main
  /// window says this in its Inspector).
  TermWindowStrip? _dictationStrip(String sessionId) {
    final dictation = _read(dictationProvider);
    if (!dictation.listening || dictation.sessionId != sessionId) return null;
    return TermWindowStrip(
      kind: 'dictation',
      icon: 'mic',
      text: dictation.hearing.isNotEmpty
          ? gl10n.inspectorSpeechHearing(dictation.hearing)
          : dictation.lastTyped.isNotEmpty
              ? gl10n.inspectorSpeechTyped(dictation.lastTyped)
              : gl10n.inspectorSpeechWaiting,
      actions: [TermWindowStripAction('stop', gl10n.inspectorSpeechStop)],
    );
  }

  @override
  Future<TermWindowDone> sendFiles(String sessionId, {List<String>? paths, bool image = false}) async {
    final send = _read(sessionActionRunnerProvider).sendFiles;
    if (send == null) return TermWindowDone.none;
    // What there is to say of it, the last word last: "Sending…" where it
    // takes a moment is said at once (the window has its answer then), why
    // it was not sent when that is known.
    String? said;
    final done = send(sessionId, paths: paths, image: image, say: (text) => said = text);
    // Files picked now: the picker is the main window's, which comes to the front.
    if (paths == null && !image) unawaited(focusMain());
    await done;
    return said == null ? TermWindowDone.none : TermWindowDone(say: said);
  }

  @override
  Future<({bool sent, String? say})> sendCommand(List<String> sessionIds, String text) async {
    final now = sessions;
    String names(List<String> ids) =>
        [for (final id in ids) Redactable.host(commandWindowSessionName(now[id], id)).display].join(', ');
    final live = [
      for (final id in sessionIds)
        if (now[id] case final s? when s.status == SessionStatus.connected && s.session != null && !s.isHidden) id,
    ];
    if (live.isEmpty) return (sent: false, say: gl10n.commandWindowNoTargets);
    // Its questions (a Telnet target, a command that looks risky) are asked
    // in the main window, as every question of a window's session is: it
    // comes to the front where one will be.
    final notifier = container.read(activeSessionsProvider.notifier);
    final asks = live.any(notifier.isTelnet) ||
        (_read(dangerousCommandProtectionProvider) && DangerousCommandService.checkFilled(text).isNotEmpty);
    if (asks) unawaited(focusMain());
    final result = await sendFromCommandWindow(
      container.read,
      text: text,
      targets: sessionIds,
      delayMs: _read(commandWindowDelayProvider),
    );
    // Kept with what the main window's command window sent (this device's,
    // never handed to a window: it can hold a secret typed there).
    if (result.anySent) container.read(commandWindowHistoryProvider.notifier).add(text, shown: result.shown);
    final stopped = result.stoppedLockedAfter;
    final say = stopped != null
        ? gl10n.commandWindowStoppedLocked(stopped, result.lineCount)
        : result.closed.isNotEmpty
        ? gl10n.commandWindowClosedMidSend(names(result.closed))
        : result.notConnected.isNotEmpty && !result.cancelled
            ? gl10n.commandWindowNotConnected(names(result.notConnected))
            : null;
    return (sent: result.anySent, say: say);
  }

  @override
  List<TermWindowPin> pinsOf(String sessionId) => [
        for (final p in _read(sessionPinnedHighlightsProvider(sessionId)))
          TermWindowPin(
            id: p.id,
            text: p.text,
            label: Redactable.freeText(p.text).display,
            regex: p.regex,
            caseSensitive: p.caseSensitive,
            wholeWord: p.wholeWord,
            color: p.colorIndex,
          ),
      ];

  @override
  List<TermWindowMark> marksOf(String sessionId) {
    final host = sessions[sessionId]?.connectionId;
    // As a tab's terminal draws them (TriggerHighlightBinder).
    final rules = effectiveHighlightRules(
      triggerRules: _read(triggerRuntimeProvider).highlightRulesFor(host),
      setRules: _read(hostHighlightSetRulesProvider(host)),
    );
    return [
      for (final r in rules)
        if (r.drawnLook case final look when !look.isEmpty)
          TermWindowMark(
            pattern: r.regex.pattern,
            caseSensitive: r.regex.isCaseSensitive,
            multiLine: r.regex.isMultiLine,
            dotAll: r.regex.isDotAll,
            unicode: r.regex.isUnicode,
            maxLine: r.maxLine,
            foreground: look.foreground,
            background: look.background,
            bold: look.bold,
            underline: look.underline,
            reverse: look.reverse,
          ),
    ];
  }

  @override
  TermWindowDone pin(String sessionId, String text, {required bool caseSensitive, required bool wholeWord}) {
    final refusal = container
        .read(pinnedHighlightsProvider.notifier)
        .pin(sessionId, text, caseSensitive: caseSensitive, wholeWord: wholeWord);
    return refusal == null ? TermWindowDone.none : TermWindowDone(say: pinRefusalText(gl10n, refusal));
  }

  @override
  void unpin(String sessionId, int pinId) => container.read(pinnedHighlightsProvider.notifier).unpin(sessionId, pinId);

  /// The logon actions' strip of the session [sessionId] (LogonActionsStrip
  /// in the main window): what it says and the buttons it offers now. With
  /// what Copy details copies, which stays here.
  ({TermWindowStrip strip, String? details})? _logonStrip(String sessionId) {
    final view = _read(logonRunViewProvider(sessionId));
    if (view == null) return null;
    final text = logonStripText(gl10n, view);
    final code = view.code;
    final stopped = view.phase == LogonRunPhase.stopped;
    return (
      strip: TermWindowStrip(
        kind: 'logon',
        text: text,
        icon: switch (view.phase) {
          LogonRunPhase.waiting => 'hourglass',
          LogonRunPhase.sent => 'keyboard',
          LogonRunPhase.done => 'check',
          LogonRunPhase.stopped => code == null ? 'stop' : 'warning',
        },
        warning: stopped && code != null,
        actions: [
          if (view.running) TermWindowStripAction('stop', gl10n.logonStop),
          if (stopped && code != null) TermWindowStripAction('details', gl10n.desktopShellCopyDetails, quiet: true),
          if (stopped) TermWindowStripAction('again', gl10n.logonRunAgain),
          if (stopped) TermWindowStripAction('dismiss', gl10n.logonDismiss, quiet: true),
        ],
      ),
      details: stopped && code != null
          ? ErrorReport.build(what: text, where: 'Logon actions, as a session connected', details: view.details())
          : null,
    );
  }

  /// ZMODEM's strip of the session [sessionId] (ZmodemStrip in the main
  /// window, a computer's): the question, the file under way with how far
  /// it is, how it ended, and the buttons it offers now.
  ({TermWindowStrip strip, String? details})? _zmodemStrip(String sessionId) {
    final view = _read(zmodemViewProvider(sessionId));
    if (view == null) return null;
    final download = view.direction == ZmodemDirection.download;
    final text = zmodemStripText(gl10n, view, phone: false);
    final end = view.end;
    final failed = end != null && zmodemEndCode(end) != null;
    final asking = view.stage == ZmodemStage.asking;
    final running = view.stage == ZmodemStage.running;
    final ended = view.stage == ZmodemStage.ended;
    final length = view.length;
    return (
      strip: TermWindowStrip(
        kind: 'zmodem',
        text: text,
        icon: ended ? (failed ? 'warning' : (end == ZmodemEnd.done ? 'check' : 'stop')) : (download ? 'download' : 'upload'),
        warning: asking || failed,
        progress: running ? (length != null && length > 0 ? (view.done / length).clamp(0.0, 1.0) : -1) : null,
        actions: [
          if (asking && download) ...[
            TermWindowStripAction('save', gl10n.zmodemSaveInDownloads, primary: true),
            TermWindowStripAction('folder', gl10n.zmodemChooseFolder),
          ],
          if (asking && !download) TermWindowStripAction('files', gl10n.zmodemChooseFiles, primary: true),
          if (asking) TermWindowStripAction('decline', gl10n.zmodemDecline, quiet: true),
          if (running) TermWindowStripAction('cancel', gl10n.cancel, danger: true),
          if (ended && view.lastSaved != null && download) TermWindowStripAction('show', gl10n.zmodemShowFolder),
          if (ended && failed) TermWindowStripAction('details', gl10n.desktopShellCopyDetails, quiet: true),
          if (ended) TermWindowStripAction('dismiss', gl10n.zmodemDismiss, quiet: true),
        ],
      ),
      details: ended && failed ? zmodemReport(view, text) : null,
    );
  }

  /// Shows [path] in the system's file manager (a test's stand-in).
  Future<bool> Function(String path) revealFile = TranscriptActions.revealInFileManager;

  /// A press on ZMODEM's strip, done as the main window's does it. The
  /// folder and file pickers are the main window's.
  Future<TermWindowDone> _zmodemAction(String sessionId, String id) async {
    final zmodem = _zmodemStrip(sessionId);
    if (zmodem == null || !zmodem.strip.actions.any((a) => a.id == id)) return TermWindowDone.none;
    final link = container.read(activeSessionsProvider.notifier).zmodemOf(sessionId);
    if (link == null) return TermWindowDone.none;
    try {
      switch (id) {
        case 'save':
          await zmodemAcceptDownload(link, choose: false, folderTitle: gl10n.zmodemFolderTitle);
        case 'folder':
          unawaited(focusMain());
          await zmodemAcceptDownload(link, choose: true, folderTitle: gl10n.zmodemFolderTitle);
        case 'files':
          unawaited(focusMain());
          await zmodemAcceptUpload(link);
        case 'decline':
          link.decline();
        case 'cancel':
          link.cancel();
        case 'dismiss':
          link.dismiss();
        case 'show':
          final saved = _read(zmodemViewProvider(sessionId))?.lastSaved;
          if (saved != null && !await revealFile(saved)) return TermWindowDone(say: gl10n.logViewCouldNotOpenFolder);
        case 'details':
          return await _copyReport(zmodem.details);
      }
    } catch (e) {
      AppLogger.warning('ZMODEM from a terminal window: a file or a folder could not be chosen (${errorKind(e)})');
      return TermWindowDone(say: gl10n.zmodemLocalError);
    }
    return TermWindowDone.none;
  }

  /// Copy details, pressed in a window: copied here (the report is not
  /// handed to a window), which then says Copied.
  Future<TermWindowDone> _copyReport(String? report) async {
    await Clipboard.setData(ClipboardData(text: ReportScrub.scrub(report ?? '')));
    return TermWindowDone(say: gl10n.migrationErrorCopied);
  }

  /// The question whether to start tmux control mode in the session
  /// [sessionId], where its output asked for that with nobody having asked
  /// for tmux (TmuxStartQuestion in the main window). The output waits for
  /// the answer: before a window showed this, it waited for ever there.
  TermWindowStrip? _tmuxStrip(String sessionId) {
    if (!_read(tmuxStartQuestionProvider(sessionId))) return null;
    return TermWindowStrip(
      kind: 'tmux',
      icon: 'grid',
      text: gl10n.tmuxStartQuestion,
      warning: true,
      actions: [
        // No is the plain answer, as in the main window.
        TermWindowStripAction('no', gl10n.tmuxStartQuestionNo, primary: true),
        TermWindowStripAction('yes', gl10n.tmuxStartQuestionYes),
      ],
    );
  }

  @override
  List<TermWindowStrip> stripsOf(String sessionId) => [
        ?_tmuxStrip(sessionId),
        ?_logonStrip(sessionId)?.strip,
        ?_zmodemStrip(sessionId)?.strip,
        ?_dictationStrip(sessionId),
      ];

  @override
  Future<TermWindowDone> stripAction(String sessionId, String kind, String id,
      {Future<void> Function()? toMain}) async {
    if (kind == 'tmux') {
      if (_tmuxStrip(sessionId) == null || (id != 'no' && id != 'yes')) return TermWindowDone.none;
      final notifier = container.read(activeSessionsProvider.notifier);
      if (id == 'yes') {
        // tmux's workspace is drawn by the main window alone: the session's
        // tab goes back there first, in front, and then tmux mode starts.
        await toMain?.call();
        unawaited(focusMain());
      }
      notifier.answerTmuxStart(sessionId, id == 'yes');
      return TermWindowDone.none;
    }
    if (kind == 'zmodem') return _zmodemAction(sessionId, id);
    if (kind == 'dictation') {
      // Stop listening: only for the session it listens for.
      if (id == 'stop' && _dictationStrip(sessionId) != null) await container.read(dictationProvider.notifier).stop();
      return TermWindowDone.none;
    }
    if (kind != 'logon') return TermWindowDone.none;
    final logon = _logonStrip(sessionId);
    // Only a button the strip offers now.
    if (logon == null || !logon.strip.actions.any((a) => a.id == id)) return TermWindowDone.none;
    final notifier = container.read(activeSessionsProvider.notifier);
    switch (id) {
      case 'stop':
        notifier.stopLogonActions(sessionId);
      case 'again':
        // (Actions that came from somewhere else are asked about first: in
        // the main window, as a session's questions are.)
        unawaited(notifier.runLogonActionsAgain(sessionId));
      case 'dismiss':
        notifier.dismissLogonActions(sessionId);
      case 'details':
        return _copyReport(logon.details);
    }
    return TermWindowDone.none;
  }

  @override
  Future<TermWindowDone> pressButton(String sessionId, String buttonId) async {
    final button = _read(sessionButtonBarProvider(sessionId)).buttons.where((b) => b.id == buttonId).firstOrNull;
    return button == null ? TermWindowDone.none : _run(sessionId, button.action);
  }

  @override
  Future<TermWindowDone> pressSendKey(String sessionId, Map<String, dynamic> key) async {
    final pressed = ShortcutKey.fromJson(key);
    final mapping = _read(keyMappingsProvider).where((m) => m.key == pressed).firstOrNull;
    return mapping == null ? TermWindowDone.none : _run(sessionId, mapping.action);
  }

  /// The app's actions a window does itself, for the tab and the terminal
  /// its person is in.
  static const _theWindows = {
    ShortcutAction.findInTerminal,
    ShortcutAction.copySelection,
    ShortcutAction.paste,
    ShortcutAction.closeTab,
    ShortcutAction.nextTab,
    ShortcutAction.previousTab,
    ShortcutAction.commandWindow,
  };

  /// The app's actions that are the main window's, which comes to the front
  /// for them.
  static const _theMainWindows = {
    ShortcutAction.commandPalette,
    ShortcutAction.quickConnect,
    ShortcutAction.newConnection,
    ShortcutAction.settings,
    ShortcutAction.supportHub,
    ShortcutAction.reopenLastTab,
    ShortcutAction.toggleSidebar,
    ShortcutAction.toggleHostPanel,
    ShortcutAction.toggleSftpPanel,
    ShortcutAction.toggleAiPanel,
    ShortcutAction.toggleSessionInfo,
  };

  /// The app's actions that are the whole app's.
  static const _theApps = {ShortcutAction.lockApp, ShortcutAction.toggleRecordingMode};

  /// How long an action may take before a question about it is taken to be
  /// open in the main window (a risky command, a snippet's variables, a
  /// workflow's question), which then comes to the front.
  static const askedAfter = Duration(milliseconds: 400);

  /// Brings the main window to the front (a test's stand-in).
  Future<void> Function() focusMain = _focusMainWindow;

  static Future<void> _focusMainWindow() async {
    try {
      await windowManager.show();
      await windowManager.focus();
    } catch (e) {
      AppLogger.warning('The main window could not be brought to the front (${errorKind(e)})');
    }
  }

  /// Runs [action], pressed in a window for the session [sessionId] that it
  /// shows: one of the window's own actions is handed back to it; one of the
  /// main window's is done there, in front; anything else runs as a button
  /// of the main window runs it (runZestAction), its questions asked there.
  /// A pane's actions (a split, full screen, broadcast, tmux) are not a
  /// window's yet: said.
  Future<TermWindowDone> _run(String sessionId, ZestAction action) async {
    if (action.kind == ZestActionKind.app) {
      final app = action.appAction!;
      if (_theWindows.contains(app)) return TermWindowDone(act: app.name);
      switch (app) {
        case ShortcutAction.zoomIn:
          zoom(1);
          return TermWindowDone.none;
        case ShortcutAction.zoomOut:
          zoom(-1);
          return TermWindowDone.none;
        case ShortcutAction.resetZoom:
          zoom(0);
          return TermWindowDone.none;
        default:
      }
      final mains = _theMainWindows.contains(app);
      if ((mains || _theApps.contains(app)) && _read(appActionRunnerProvider).run(app)) {
        if (mains) unawaited(focusMain());
        return TermWindowDone.none;
      }
      return TermWindowDone(say: gl10n.buttonBarActionUnavailable(shortcutName(gl10n, app)));
    }
    final run = _read(sessionActionRunnerProvider).handler;
    if (run == null) return TermWindowDone.none;
    String? refused;
    var answered = false;
    final ran = run(action, sessionId, (why) {
      if (answered) return false;
      refused = why;
      return true;
    });
    // A script's plan and questions open as it starts. Anything else that
    // has not ended in a moment waits for an answer in the main window.
    final asked = action.kind == ZestActionKind.script
        ? await ran
        : await Future.any([ran.then((_) => false), Future<bool>.delayed(askedAfter, () => true)]);
    answered = true;
    if (refused != null) return TermWindowDone(say: refused);
    if (!asked) return TermWindowDone.none;
    unawaited(focusMain());
    return TermWindowDone(say: gl10n.termWindowAskedInMain);
  }

  @override
  List<int>? themeOf(String? connectionId) => encodeTerminalTheme(_read(hostTerminalThemeProvider(connectionId)));

  @override
  String labelOf(SessionState s) => Redactable.host(s.connectionLabel).display;

  @override
  String nameOf(String text) => Redactable.freeText(text).display;

  @override
  void dangerGuardOff() {
    container.read(settingsUpdaterProvider).setDangerousCommandProtection(false);
  }

  /// The terminals' font size where zoom has not changed it.
  static const double defaultFontSize = 14;

  @override
  void zoom(int step) {
    final size = clampTerminalFontSize(step == 0 ? defaultFontSize : _read(terminalFontSizeProvider) + step);
    // At once, so that a key held down counts every step; then kept and
    // synced as Settings does it. Every window follows (listenLook).
    container.read(terminalFontSizeProvider.notifier).state = size;
    container.read(settingsUpdaterProvider).setTerminalFontSize(size);
  }

  @override
  String? readFrames() {
    final prefs = _read(sharedPreferencesProvider);
    return prefs.getString(kTerminalWindowFrames);
  }

  @override
  void writeFrames(String json) {
    final prefs = _read(sharedPreferencesProvider);
    prefs.setString(kTerminalWindowFrames, json);
  }
}
