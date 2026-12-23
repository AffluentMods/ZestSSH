import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:zestssh/core/errors/error_codes.dart';
import 'package:zestssh/features/assistant/assistant_service.dart';
import 'package:zestssh/features/help/guides/guide_entry.dart';
import 'package:zestssh/features/help/guides/guide_markdown.dart';
import 'package:zestssh/features/tickets/support_setup.dart' show setupComputerLabelFor;
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/models/redactable.dart';
import 'package:zestssh/providers/settings_jump_provider.dart';
import 'package:zestssh/services/cloud/cloud_failure.dart';
import 'package:zestssh/theme/app_colors.dart';
import 'package:zestssh/theme/zest_tokens.dart';
import 'package:zestssh/ui/screens/desktop/widgets/settings_inline_view.dart' show settingRowNameFor;
import 'package:zestssh/ui/screens/help/contact_support_screen.dart';
import 'package:zestssh/ui/screens/help/guide_markdown_view.dart';
import 'package:zestssh/ui/screens/help/help_form_parts.dart';
import 'package:zestssh/ui/screens/help/report_issue_screen.dart' show ScreenshotCapture;
import 'package:zestssh/ui/screens/help/support_setup_collect.dart';
import 'package:zestssh/ui/screens/profile/profile_screen.dart';
import 'package:zestssh/ui/screens/settings/settings_screen.dart' show phoneSettingSearchFor;
import 'package:zestssh/ui/widgets/button_spinner.dart';
import 'package:zestssh/ui/widgets/copy_details_button.dart';
import 'package:zestssh/ui/widgets/recording_masked_controller.dart';
import 'package:zestssh/ui/widgets/redacted_text.dart';
import 'package:zestssh/ui/widgets/top_snackbar.dart';
import 'package:zestssh/ui/widgets/zest_a11y.dart';
import 'package:zestssh/ui/widgets/zest_dialog.dart' show ZestDialogShell, ZestDialogTone;
import 'package:zestssh/ui/widgets/zest_modal.dart' show ZestModalSize, showZestModal;
import 'package:zestssh/ui/widgets/zest_pressable.dart';
import 'package:zestssh/utils/error_report.dart';
import 'package:zestssh/utils/platform_utils.dart' show canBeLargeScreen, desktopShellInUse, isTouchLayout;
import 'package:zestssh/utils/report_scrub.dart';

/// Ask Astryx (4.0, a named preview): a question to Astryx, ZestSSH's help
/// assistant, answered from the docs with links to the pages it used.
///
/// One shape from start to finish (4.2.x): the conversation on top, the box
/// at the bottom. What it promises, and keeps:
///   * Paid plans and team members only, decided by ZestSSH Cloud; the panel
///     shows whatever the server says (signed out, free, today's questions
///     used, paused for the month, switched off) with what still works.
///   * The person sends a question by pressing send (or Enter on a
///     computer), never anything else. What goes is shown by "What is sent",
///     after the app's own redaction (ReportScrub); a screenshot is the
///     redacted capture the tickets use. Phones take no screenshot.
///   * The setup details (the Setup lines of a ticket's diagnostics: the
///     device, the settings changed from their defaults, the session in
///     front; never a host, a name, a key or anything typed) go only where
///     the person turned on Share my setup, or answered Astryx's request for
///     them with Share and answer. Asking for them is not counted.
///   * The question goes through ZestSSH to Anthropic (Claude); ZestSSH keeps
///     neither. The conversation lives in this panel and goes with it.
///   * "Did that fix it?": Yes or No is counted on ZestSSH's side by model
///     and by whether setup details went, nothing else; No offers a private
///     support ticket filled with the question, the answer and the setup
///     details, all editable, sent only when the person sends it.
///   * Nothing here stands between anyone and SSH: it is a help panel.
class AskAstryxScreen extends ConsumerStatefulWidget {
  const AskAstryxScreen({
    super.key,
    this.embedded = false,
    this.captureScreenshot,
    required this.onOpenTicket,
    this.onSearchGuides,
    this.onContactSupport,
    this.onOpenGuide,
    this.onOpenSettings,
    this.initialQuestion,
  });

  /// A level inside the desktop Help panel; else a phone screen of its own.
  final bool embedded;

  /// The app's redacted screenshot (computers); null where there is none.
  final ScreenshotCapture? captureScreenshot;

  /// The support form, after [seedContactSupportFromAstryx] filled it in.
  final VoidCallback onOpenTicket;
  final VoidCallback? onSearchGuides;
  final VoidCallback? onContactSupport;

  /// A link in an answer to a guide the app has: open it in the reader.
  final ValueChanged<String>? onOpenGuide;

  /// Opens Settings where it is a page (a phone); a computer's Settings is
  /// the pop-up, asked for through [settingsPopupOpenProvider].
  final VoidCallback? onOpenSettings;

  /// A question typed in Help's Ask Astryx card: asked as soon as the panel
  /// can ask.
  final String? initialQuestion;

  @override
  ConsumerState<AskAstryxScreen> createState() => _AskAstryxScreenState();
}

/// One question and what came of it.
class _Exchange {
  _Exchange({required this.question, required this.sent, this.image, this.setup});

  /// As typed (shown back, masked in recording mode).
  final String question;

  /// As it went, after ReportScrub (what a ticket is filled in with).
  final String sent;

  /// The redacted screenshot that went with it (and goes again with it).
  final Uint8List? image;

  int get screenshots => image == null ? 0 : 1;

  /// The setup lines that went with it; null where none did.
  List<String>? setup;
  AssistantAnswer? answer;

  /// Yes or No to "Did that fix it?"; null before either.
  bool? fixed;

  /// Astryx asked for the setup details and the person chose (the card goes).
  bool setupAnswered = false;
}

class _AskAstryxScreenState extends ConsumerState<AskAstryxScreen> {
  final _question = RecordingMaskedController();
  final _questionFocus = FocusNode();
  final _scroll = ScrollController();
  final List<_Exchange> _exchanges = [];

  Uint8List? _screenshot;
  bool _capturing = false;
  bool _asking = false;
  bool _submitted = false;

  /// Share my setup: off until the person turns it on. Once setup details
  /// went in this conversation it stays on for the follow-ups (shown, and
  /// turned off with a tap); a new question starts it off again.
  bool _shareSetup = false;
  AssistantFailure? _failure;
  int? _leftToday;
  int? _dailyLimit;

  /// [AskAstryxScreen.initialQuestion], until it was asked.
  String? _pendingQuestion;

  /// A new question on its way, shown as it was sent (the box may change).
  _Exchange? _inFlight;

  /// The last failure was of a question already in the conversation (an
  /// answer to Astryx's request, a Try again): its own card has the way on,
  /// so the failure's Try again (for what is in the box) is not shown.
  bool _failedInPlace = false;

  @override
  void initState() {
    super.initState();
    final q = widget.initialQuestion?.trim();
    if (q != null && q.isNotEmpty) _pendingQuestion = q;
    _question.addListener(() {
      if (mounted) setState(() {});
    });
    // The box's edge follows the focus.
    _questionFocus.addListener(() {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _question.dispose();
    _questionFocus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  /// The answered turns before [until] (all of them where null): what a
  /// question carries as its history.
  List<AssistantTurn> _historyBefore(_Exchange? until) {
    final out = <AssistantTurn>[];
    for (final e in _exchanges) {
      if (identical(e, until)) break;
      final a = e.answer;
      if (a != null && a.kind == AssistantAnswerKind.ok) {
        out
          ..add(AssistantTurn.user(e.question))
          ..add(AssistantTurn.astryx(a.text));
      }
    }
    return out;
  }

  AssistantStatus? get _status => ref.read(assistantStatusProvider).valueOrNull;

  bool get _takesSetup => _status?.takesSetup ?? false;

  /// The setup lines could not be gathered: said, and nothing is sent.
  void _setupFailed() {
    setState(() => _asking = false);
    showTopSnackBar(context, AppLocalizations.of(context)!.astryxSetupFailed);
  }

  /// The Setup lines as things are now (in memory; nothing is sent here).
  Future<List<String>?> _setupLines() async {
    try {
      final setup = await collectSupportSetup(context, ref);
      return setup.lines();
    } catch (_) {
      return null;
    }
  }

  Future<void> _capture() async {
    final cap = widget.captureScreenshot;
    if (cap == null) return;
    final l10n = AppLocalizations.of(context)!;
    final max = ref.read(assistantStatusProvider).valueOrNull?.imageMaxBytes ?? 2621440;
    setState(() => _capturing = true);
    Uint8List? png;
    try {
      // Always the redacted one: a secret on screen must not go to Anthropic.
      png = await cap(redacted: true);
    } catch (_) {
      png = null;
    }
    if (!mounted) return;
    if (png != null && png.length > max) png = null;
    setState(() {
      _capturing = false;
      _screenshot = png;
    });
    if (png == null) showTopSnackBar(context, l10n.recModeCopyScreenshotFailed);
  }

  /// Asks what is in the box (with the screenshot, and the setup details
  /// where Share my setup is on).
  Future<void> _ask() async {
    if (_asking) return;
    final typed = _question.text.trim();
    final shot = _screenshot;
    setState(() {
      _submitted = true;
      _failure = null;
      _failedInPlace = false;
    });
    if (typed.isEmpty && shot == null) {
      _questionFocus.requestFocus();
      return;
    }
    // Busy from here: a second Enter while the setup lines are gathered
    // sends nothing more.
    setState(() => _asking = true);
    List<String>? setup;
    if (_shareSetup && _takesSetup) {
      setup = await _setupLines();
      if (!mounted) return;
      if (setup == null) return _setupFailed();
    }
    final exchange = _Exchange(question: typed, sent: ReportScrub.scrub(typed), image: shot, setup: setup);
    setState(() => _inFlight = exchange);
    await _send(exchange, fresh: true);
  }

  /// Asks [e] again after Astryx asked for the setup details: with them
  /// ([share]) or without, its screenshot again with it. The request took the
  /// question; this answer to it is not counted again.
  Future<void> _answerSetupRequest(_Exchange e, {required bool share, List<String>? lines}) async {
    if (_asking) return;
    setState(() {
      _asking = true;
      _failure = null;
      _failedInPlace = false;
    });
    List<String>? setup;
    if (share) {
      setup = lines ?? await _setupLines();
      if (!mounted) return;
      if (setup == null) return _setupFailed();
    }
    setState(() {
      e.setupAnswered = true;
      e.setup = setup;
    });
    await _send(e, fresh: false, declined: !share);
  }

  /// Try again on an answer no model gave (the closest docs): the same
  /// question, in its place, with what went with it.
  Future<void> _askAgain(_Exchange e) async {
    if (_asking) return;
    setState(() {
      _asking = true;
      _failure = null;
      _failedInPlace = false;
    });
    await _send(e, fresh: false);
  }

  Future<void> _send(_Exchange e, {required bool fresh, bool declined = false}) async {
    final l10n = AppLocalizations.of(context)!;
    final history = _historyBefore(fresh ? null : e);
    final status = _status;
    setState(() => _asking = true);
    zestAnnounce(context, l10n.astryxThinking);
    try {
      final answer = await ref.read(assistantServiceProvider).ask(
            question: e.question,
            history: history,
            images: [?e.image],
            setup: e.setup ?? const [],
            setupCanShare: _takesSetup && e.setup == null && !declined && fresh,
            setupDeclined: declined,
            setupLinesMax: status?.setupLinesMax ?? AssistantService.setupLinesMax,
            setupLineMax: status?.setupLineMax ?? AssistantService.setupLineMax,
            setupTotalMax: status?.setupTotalMax ?? AssistantService.setupTotalMax,
          );
      if (!mounted) return;
      setState(() {
        e.answer = answer;
        if (fresh) {
          _exchanges.add(e);
          _inFlight = null;
          _submitted = false;
          // Only what went is taken away: a follow-up typed or a screenshot
          // taken while this one was on its way stays.
          if (identical(_screenshot, e.image)) _screenshot = null;
          if (_question.text.trim() == e.question) _question.clear();
        }
        // Shared once: the follow-ups go with it too, as the chip shows.
        if (e.setup != null) _shareSetup = true;
        _asking = false;
        if (answer.leftToday != null) _leftToday = answer.leftToday;
        if (answer.dailyLimit != null) _dailyLimit = answer.dailyLimit;
      });
      zestAnnounce(
        context,
        switch (answer.kind) {
          AssistantAnswerKind.degraded => l10n.astryxNotAnsweringTitle,
          AssistantAnswerKind.wantsSetup => '${l10n.astryxWantsTitle}. ${l10n.astryxWantsBody}',
          _ => '${l10n.astryxAnswered} ${answer.text}',
        },
      );
      _scrollToEnd();
    } on AssistantFailure catch (f) {
      if (!mounted) return;
      setState(() {
        _asking = false;
        _failure = f;
        _inFlight = null;
        _failedInPlace = !fresh;
        if (!fresh && e.answer?.kind == AssistantAnswerKind.wantsSetup) {
          // The request's card comes back, as it was.
          e.setupAnswered = false;
          e.setup = null;
        }
        if (f.block == AssistantBlock.dailyLimit) _leftToday = 0;
      });
      zestAnnounce(context, _failureTitle(l10n, f));
    }
  }

  void _scrollToEnd() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      _scroll.animateTo(
        _scroll.position.maxScrollExtent,
        duration: zestMotion(context, const Duration(milliseconds: 220)),
        curve: Curves.easeOut,
      );
    });
  }

  void _newQuestion() {
    setState(() {
      _exchanges.clear();
      _failure = null;
      _screenshot = null;
      _submitted = false;
      _shareSetup = false;
      _question.clear();
    });
    _questionFocus.requestFocus();
  }

  void _askSuggestion(String text) {
    _question.text = text;
    // ignore: discarded_futures
    _ask();
  }

  /// "Open a ticket with this": the support form, filled in.
  void _openTicket(_Exchange e) {
    final l10n = AppLocalizations.of(context)!;
    final firstLine = e.sent.split('\n').first.trim();
    final subject = firstLine.length > 120 ? '${firstLine.substring(0, 117)}...' : firstLine;
    final answer = e.answer;
    final b = StringBuffer(e.sent);
    if (answer != null && answer.kind == AssistantAnswerKind.ok && answer.text.isNotEmpty) {
      b
        ..write('\n\n')
        ..writeln(l10n.astryxTicketAnswerHeading(_modelName(answer.model)))
        ..write(answer.text);
    }
    final setup = e.setup;
    if (setup != null && setup.isNotEmpty) {
      b
        ..write('\n\n')
        ..writeln(l10n.astryxTicketSetupHeading)
        ..write(setup.join('\n'));
    }
    b
      ..write('\n\n')
      ..write(l10n.astryxTicketTriedHeading)
      ..write(' ');
    seedContactSupportFromAstryx(
      subject: subject.isEmpty ? l10n.astryxTitle : subject,
      message: b.toString(),
    );
    widget.onOpenTicket();
  }

  void _markFixed(_Exchange e, bool fixed) {
    if (e.fixed != null) return;
    setState(() => e.fixed = fixed);
    final l10n = AppLocalizations.of(context)!;
    zestAnnounce(context, fixed ? l10n.astryxGladItHelped : '${l10n.astryxNotFixedTitle}. ${l10n.astryxNotFixedBody}');
    // A count, nothing more; whether it was taken is not the person's concern.
    final token = e.answer?.feedbackToken;
    // ignore: discarded_futures
    if (token != null) ref.read(assistantServiceProvider).feedback(helpful: fixed, token: token);
    if (!fixed) _scrollToEnd();
  }

  Future<void> _copyAnswer(String text) async {
    final l10n = AppLocalizations.of(context)!;
    await Clipboard.setData(ClipboardData(text: text));
    if (mounted) showTopSnackBar(context, l10n.astryxCopied, isSuccess: true);
  }

  void _openLink(String url) {
    // ignore: discarded_futures
    launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
  }

  /// The row of Settings [label] names, as Settings names it in the language
  /// on screen, with the label a computer's Settings knows it by; null where
  /// Settings has no such row (Astryx's words are never shown as a button).
  (String name, String label)? _settingFor(AppLocalizations l10n, String label) {
    if (!desktopShellInUse) {
      // A phone's Settings: the name its search finds it by, or no button.
      final name = phoneSettingSearchFor(label, l10n, largeScreen: canBeLargeScreen(MediaQuery.sizeOf(context)));
      return name == null ? null : (name, label);
    }
    // A computer's: a row it shows here.
    final name = settingRowNameFor(label, l10n);
    if (name != null) return (name, label);
    final computer = setupComputerLabelFor(label);
    final other = computer == null ? null : settingRowNameFor(computer, l10n);
    return other == null ? null : (other, computer!);
  }

  void _openSetting(String label) {
    ref.read(settingsRowJumpProvider.notifier).state = label;
    if (desktopShellInUse) {
      ref.read(settingsPopupOpenProvider.notifier).state = true;
    } else if (widget.onOpenSettings != null) {
      widget.onOpenSettings!();
    } else {
      ref.read(settingsRowJumpProvider.notifier).state = null;
    }
  }

  /// What is sent: the question, the screenshot and the setup details as
  /// they would go now, each part with a way to leave it out.
  Future<void> _showWhatIsSent() async {
    final share = _shareSetup && _takesSetup;
    final lines = share ? await _setupLines() : null;
    if (!mounted) return;
    await showZestModal<void>(
      context: context,
      size: ZestModalSize.standard,
      child: _WhatIsSentDialog(
        question: _question.text,
        screenshot: _screenshot,
        setup: lines,
        history: _historyBefore(null),
        onRemoveScreenshot: () => setState(() => _screenshot = null),
        onRemoveSetup: () => setState(() => _shareSetup = false),
      ),
    );
  }

  /// "See them first" on Astryx's request: the setup lines, with Share and
  /// answer under them.
  Future<void> _seeSetupFirst(_Exchange e) async {
    final lines = await _setupLines();
    if (!mounted || lines == null) return;
    final share = await showZestModal<bool>(
      context: context,
      size: ZestModalSize.standard,
      child: _WhatIsSentDialog(
        question: e.question,
        screenshot: null,
        setup: lines,
        history: _historyBefore(e),
        shareAction: true,
      ),
    );
    if (share == true && mounted) await _answerSetupRequest(e, share: true, lines: lines);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    ref.maskWhileRecording([_question]);
    final status = ref.watch(assistantStatusProvider);
    final s = status.valueOrNull;
    final left = _leftToday ?? s?.leftToday;
    final limit = _dailyLimit ?? s?.dailyLimit;

    // What the panel can do now: a state that stops it, or the conversation.
    Widget? stopped;
    if (status.hasError) {
      final e = status.error;
      stopped = _stateFor(l10n, e is AssistantFailure ? e : const AssistantFailure(AssistantFailureKind.cloud),
          retry: () => ref.invalidate(assistantStatusProvider), error: e);
    } else if (s != null && !s.available && _exchanges.isEmpty) {
      stopped = _stateFor(l10n, AssistantFailure(AssistantFailureKind.blocked, block: s.block, resetsAt: s.capResetsAt),
          retry: () => ref.invalidate(assistantStatusProvider));
    }
    final blockedNow = _failure?.kind == AssistantFailureKind.blocked || _failure?.kind == AssistantFailureKind.notSignedIn;
    final canAsk = s != null && s.available && stopped == null && !blockedNow;

    // A question typed in Help's card: asked once the panel can ask.
    final pending = _pendingQuestion;
    if (pending != null && canAsk && !_asking) {
      _pendingQuestion = null;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _question.text = pending;
        // ignore: discarded_futures
        _ask();
      });
    } else if (pending != null && stopped != null) {
      // It cannot be asked here: left in the box for when it can (after the
      // frame: the box's listener rebuilds this panel).
      _pendingQuestion = null;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _question.text.isEmpty) _question.text = pending;
      });
    }

    final meter = left != null && limit != null && stopped == null ? _Meter(left: left, limit: limit) : null;

    final body = <Widget>[
      if (status.isLoading && s == null) ...[
        const SizedBox(height: 20),
        const Center(child: SizedBox(width: 18, height: 18, child: ButtonSpinner())),
      ],
      ?stopped,
      if (stopped == null && s != null && _exchanges.isEmpty && !_asking)
        _Empty(onSuggestion: canAsk ? _askSuggestion : null),
      for (final e in _exchanges) ...[_exchangeView(l10n, e), const SizedBox(height: 14)],
      if (_asking) ...[
        if (_inFlight case final e?) ...[
          _QuestionBubble(question: e.question, screenshot: e.image != null, setup: e.setup != null),
          const SizedBox(height: 10),
        ],
        Semantics(
          liveRegion: true,
          child: Row(children: [
            const SizedBox(width: 14, height: 14, child: ButtonSpinner()),
            const SizedBox(width: 10),
            Expanded(child: Text(l10n.astryxThinking, style: TextStyle(fontSize: 13, color: AppColors.v3TextSecondary))),
          ]),
        ),
      ],
      if (_failure != null) ...[
        const SizedBox(height: 4),
        // After a failed answer to Astryx's request for the setup, its card is
        // back to press again; Try again is for a question in the box.
        _stateFor(l10n, _failure!, retry: blockedNow || _failedInPlace ? null : _ask, error: _failure, inline: true),
      ],
    ];

    final list = ListView(
      controller: _scroll,
      padding: widget.embedded ? const EdgeInsets.fromLTRB(16, 12, 16, 16) : const EdgeInsets.fromLTRB(20, 8, 20, 24),
      children: body,
    );
    final column = Column(
      children: [
        if (widget.embedded && (meter != null || _exchanges.isNotEmpty))
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 8, 0),
            child: Row(
              children: [
                ?meter,
                const Spacer(),
                if (_exchanges.isNotEmpty)
                  TextButton.icon(
                    key: const ValueKey('astryx-new'),
                    onPressed: _asking ? null : _newQuestion,
                    icon: const Icon(LucideIcons.plus, size: 14),
                    label: Text(l10n.astryxNewQuestion, style: const TextStyle(fontSize: 12)),
                  ),
              ],
            ),
          ),
        Expanded(child: list),
        if (canAsk) _composer(l10n),
      ],
    );
    if (widget.embedded) return column;
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        title: Row(mainAxisSize: MainAxisSize.min, children: [
          Flexible(child: Text(l10n.astryxTitle)),
          const SizedBox(width: 8),
          const AstryxPreviewBadge(),
        ]),
        backgroundColor: Colors.transparent,
        elevation: 0,
        actions: [
          if (meter != null) Center(child: meter),
          if (_exchanges.isNotEmpty)
            IconButton(
              key: const ValueKey('astryx-new'),
              tooltip: l10n.astryxNewQuestion,
              icon: const Icon(LucideIcons.plus),
              onPressed: _asking ? null : _newQuestion,
            ),
          const SizedBox(width: 4),
        ],
      ),
      body: column,
    );
  }

  // ── The box at the bottom ──────────────────────────────────────

  Widget _composer(AppLocalizations l10n) {
    final touch = isTouchLayout;
    final setupShown = _takesSetup;
    final followUp = _exchanges.isNotEmpty;
    final missing = _submitted && _question.text.trim().isEmpty && _screenshot == null;
    final field = Semantics(label: followUp ? l10n.astryxFollowUpHint : l10n.astryxQuestionHint, child: TextField(
      key: const ValueKey('astryx-question'),
      controller: _question,
      focusNode: _questionFocus,
      minLines: 1,
      maxLines: 6,
      inputFormatters: [LengthLimitingTextInputFormatter(AssistantService.questionMax)],
      textInputAction: touch ? TextInputAction.newline : TextInputAction.send,
      style: const TextStyle(fontSize: 14, height: 1.4),
      decoration: InputDecoration(
        // The box about it is the field's: the theme's own fill and
        // outline drew a second one inside.
        isCollapsed: true,
        filled: false,
        border: InputBorder.none,
        enabledBorder: InputBorder.none,
        focusedBorder: InputBorder.none,
        disabledBorder: InputBorder.none,
        errorBorder: InputBorder.none,
        focusedErrorBorder: InputBorder.none,
        hintText: followUp ? l10n.astryxFollowUpHint : l10n.astryxQuestionHint,
        hintStyle: TextStyle(fontSize: 14, color: AppColors.v3TextTertiary),
      ),
    ));
    return Container(
      padding: EdgeInsets.fromLTRB(widget.embedded ? 12 : 16, 10, widget.embedded ? 12 : 16, 10),
      decoration: BoxDecoration(border: Border(top: BorderSide(color: AppColors.v3BorderSubtle))),
      child: SafeArea(
        top: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              padding: const EdgeInsets.fromLTRB(12, 10, 8, 8),
              decoration: BoxDecoration(
                color: AppColors.v3Surface,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: missing ? AppColors.v3Error : (_questionFocus.hasFocus ? ZestTokens.brandInk : AppColors.v3BorderSubtle),
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // A computer: Enter asks, Shift+Enter starts a new line.
                  if (touch)
                    field
                  else
                    CallbackShortcuts(
                      bindings: {
                        const SingleActivator(LogicalKeyboardKey.enter): _ask,
                        const SingleActivator(LogicalKeyboardKey.numpadEnter): _ask,
                      },
                      child: field,
                    ),
                  if (_screenshot != null) ...[
                    const SizedBox(height: 8),
                    _AttachedShot(
                      png: _screenshot!,
                      onRetake: _capturing ? null : _capture,
                      onRemove: () => setState(() => _screenshot = null),
                    ),
                  ],
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: Wrap(
                          spacing: 6,
                          runSpacing: 6,
                          children: [
                            if (widget.captureScreenshot != null)
                              _Chip(
                                key: const ValueKey('astryx-attach'),
                                icon: LucideIcons.crop,
                                label: l10n.astryxChipScreenshot,
                                tooltip: l10n.astryxAttach,
                                on: _screenshot != null,
                                busy: _capturing,
                                onTap: _capturing
                                    ? null
                                    : () => _screenshot == null ? _capture() : setState(() => _screenshot = null),
                              ),
                            if (setupShown)
                              _Chip(
                                key: const ValueKey('astryx-share-setup-chip'),
                                icon: LucideIcons.slidersHorizontal,
                                label: l10n.astryxChipSetup,
                                tooltip: _shareSetup ? l10n.astryxChipSetupOn : l10n.astryxChipSetupOff,
                                on: _shareSetup,
                                onTap: () => setState(() => _shareSetup = !_shareSetup),
                              ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      IconButton.filled(
                        key: const ValueKey('astryx-ask'),
                        tooltip: l10n.astryxTitle,
                        constraints: BoxConstraints.tightFor(width: touch ? 48 : 36, height: touch ? 48 : 36),
                        padding: EdgeInsets.zero,
                        style: IconButton.styleFrom(
                          backgroundColor: ZestTokens.brand,
                          foregroundColor: ZestTokens.onBrand,
                          disabledBackgroundColor: AppColors.v3Elevated,
                        ),
                        onPressed: _asking ? null : _ask,
                        icon: _asking
                            ? const SizedBox(width: 16, height: 16, child: ButtonSpinner())
                            : const Icon(LucideIcons.arrowUp, size: 18),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            if (missing) ...[
              const SizedBox(height: 4),
              Text(l10n.astryxQuestionMissing, style: TextStyle(fontSize: 12, color: AppColors.v3Error)),
            ],
            if (widget.captureScreenshot == null && !followUp) ...[
              const SizedBox(height: 6),
              Text(l10n.astryxPhoneNoScreenshot,
                  style: TextStyle(fontSize: 11.5, height: 1.4, color: AppColors.v3TextTertiary)),
            ],
            const SizedBox(height: 4),
            Row(
              children: [
                Icon(LucideIcons.lock, size: 12, color: AppColors.v3TextTertiary),
                const SizedBox(width: 6),
                Expanded(
                  child: Semantics(
                    // The whole promise for a screen reader; the line is its short form.
                    label: l10n.astryxPrivacy,
                    excludeSemantics: true,
                    child: Text(l10n.astryxPrivacyShort,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 11.5, color: AppColors.v3TextTertiary)),
                  ),
                ),
                TextButton(
                  key: const ValueKey('astryx-what-is-sent'),
                  onPressed: _showWhatIsSent,
                  style: TextButton.styleFrom(
                    minimumSize: Size(0, touch ? 48 : 32),
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  child: Text(l10n.astryxWhatIsSentLink, style: const TextStyle(fontSize: 12)),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  // ── The conversation ───────────────────────────────────────────

  Widget _exchangeView(AppLocalizations l10n, _Exchange e) {
    final a = e.answer;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (e.question.isNotEmpty || e.screenshots > 0)
          _QuestionBubble(question: e.question, screenshot: e.screenshots > 0, setup: e.setup != null),
        const SizedBox(height: 10),
        if (a != null) _answerView(l10n, e, a),
      ],
    );
  }

  Widget _answerView(AppLocalizations l10n, _Exchange e, AssistantAnswer a) {
    if (a.kind == AssistantAnswerKind.wantsSetup) {
      if (e.setupAnswered) return const SizedBox.shrink();
      return _SetupRequest(
        reason: a.setupReason,
        busy: _asking,
        onShare: () => _answerSetupRequest(e, share: true),
        onWithout: () => _answerSetupRequest(e, share: false),
        onSee: () => _seeSetupFirst(e),
      );
    }
    if (a.kind == AssistantAnswerKind.degraded) {
      return _StateCard(
        icon: LucideIcons.alertCircle,
        tone: _Tone.warn,
        title: l10n.astryxNotAnsweringTitle,
        body: l10n.astryxDocsInstead,
        code: ErrorCodes.assistantNotAnswering,
        links: [for (final d in a.docs) d],
        onLink: _openLink,
        actions: [
          FilledButton.icon(
            onPressed: _asking ? null : () => _askAgain(e),
            icon: const Icon(LucideIcons.refreshCw, size: 14),
            label: Text(l10n.astryxTryAgain),
          ),
          OutlinedButton.icon(
            onPressed: () => _openTicket(e),
            icon: const Icon(LucideIcons.messageSquare, size: 14),
            label: Text(l10n.astryxOpenTicket),
          ),
        ],
      );
    }
    final model = _modelName(a.model);
    final setup = e.setup ?? const <String>[];
    final used = [
      for (final i in a.setupUsed)
        if (i < setup.length && setup[i].trim().isNotEmpty && !setup[i].trimRight().endsWith(':')) setup[i].trim(),
    ];
    final settings = <(String, String)>[];
    for (final label in a.settings) {
      final found = _settingFor(l10n, label);
      if (found != null && !settings.any((s) => s.$2 == found.$2)) settings.add(found);
    }
    final ok = a.kind == AssistantAnswerKind.ok;
    final touch = isTouchLayout;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          key: const ValueKey('astryx-answer'),
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 6),
          decoration: BoxDecoration(
            color: AppColors.v3Surface,
            border: Border.all(color: AppColors.v3BorderSubtle),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (ok) ...[
                Row(children: [
                  Icon(LucideIcons.sparkles, size: 13, color: ZestTokens.brandInk),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      a.imagesRead ? '${l10n.astryxAnsweredBy(model)} · ${l10n.astryxReadScreenshot}' : l10n.astryxAnsweredBy(model),
                      style: TextStyle(fontSize: 12, color: AppColors.v3TextTertiary),
                    ),
                  ),
                ]),
                const SizedBox(height: 6),
              ],
              for (final note in [a.imageNote, ...a.imagesRefused])
                if (note.isNotEmpty) ...[
                  HelpNoticeLine(icon: LucideIcons.info, text: note),
                  const SizedBox(height: 6),
                ],
              if (a.removedSecrets.isNotEmpty) ...[
                _Warning(text: l10n.astryxRemovedSecrets(a.removedSecrets.join(', '))),
                const SizedBox(height: 8),
              ],
              if (a.imageSecrets.isNotEmpty) ...[
                _Warning(text: l10n.astryxImageSecrets(a.imageSecrets.join(', '))),
                const SizedBox(height: 8),
              ],
              GuideMarkdownView(
                blocks: parseGuideMarkdown(a.text),
                slug: 'index',
                fontSize: 13.5,
                onOpenGuide: widget.onOpenGuide ?? (slug) => _openLink(guidePageUri(slug).toString()),
              ),
              if (used.isNotEmpty) ...[
                const SizedBox(height: 10),
                _UsedSetup(lines: used),
              ],
              if (settings.isNotEmpty) ...[
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    for (final (name, label) in settings)
                      OutlinedButton.icon(
                        key: ValueKey('astryx-open-setting-$label'),
                        onPressed: () => _openSetting(label),
                        icon: const Icon(LucideIcons.settings2, size: 14),
                        label: Text(l10n.astryxOpenSetting(name)),
                      ),
                  ],
                ),
              ],
              if (a.sources.isNotEmpty) ...[
                const SizedBox(height: 10),
                Text(l10n.astryxFromTheDocs.toUpperCase(),
                    style: TextStyle(
                        fontSize: 10.5, letterSpacing: 1.2, fontWeight: FontWeight.w600, color: AppColors.v3TextTertiary)),
                const SizedBox(height: 2),
                for (final d in a.sources) _DocLink(doc: d, onOpen: _openLink),
              ],
              const SizedBox(height: 6),
              Divider(height: 1, color: AppColors.v3BorderSubtle),
              Wrap(
                crossAxisAlignment: WrapCrossAlignment.center,
                alignment: WrapAlignment.spaceBetween,
                runSpacing: 0,
                children: [
                  TextButton.icon(
                    key: const ValueKey('astryx-copy'),
                    onPressed: () => _copyAnswer(a.text),
                    style: TextButton.styleFrom(minimumSize: Size(0, touch ? 48 : 32)),
                    icon: const Icon(LucideIcons.copy, size: 14),
                    label: Text(l10n.astryxCopy, semanticsLabel: l10n.astryxCopyAnswer),
                  ),
                  if (ok) _FixedRow(fixed: e.fixed, onAnswer: (v) => _markFixed(e, v)),
                ],
              ),
            ],
          ),
        ),
        if (e.fixed == false) ...[
          const SizedBox(height: 10),
          _NotFixed(onOpen: () => _openTicket(e)),
        ],
      ],
    );
  }

  String _failureTitle(AppLocalizations l10n, AssistantFailure f) => switch (f.kind) {
        AssistantFailureKind.notSignedIn => l10n.astryxSignInTitle,
        AssistantFailureKind.cloud => l10n.astryxCloudTitle,
        AssistantFailureKind.refused => l10n.astryxRefusedTitle,
        AssistantFailureKind.busy => l10n.astryxBusyTitle,
        AssistantFailureKind.notAnswering => l10n.astryxNotAnsweringTitle,
        AssistantFailureKind.blocked => switch (f.block) {
            AssistantBlock.paidOnly => l10n.astryxPaidTitle,
            AssistantBlock.dailyLimit => l10n.astryxLimitTitle,
            AssistantBlock.capReached => l10n.astryxCapTitle,
            AssistantBlock.planUnknown => l10n.astryxPlanUnknownTitle,
            AssistantBlock.region => l10n.astryxRegionTitle,
            AssistantBlock.off || null => l10n.astryxOffTitle,
          },
      };

  /// What the panel says for [f]: what happened, what still works, what to do.
  Widget _stateFor(AppLocalizations l10n, AssistantFailure f,
      {VoidCallback? retry, Object? error, bool inline = false}) {
    final guides = widget.onSearchGuides;
    final support = widget.onContactSupport;
    Widget guidesButton() => OutlinedButton.icon(
          onPressed: guides,
          icon: const Icon(LucideIcons.search, size: 14),
          label: Text(l10n.guidesSearchHint),
        );
    Widget supportButton() => OutlinedButton.icon(
          onPressed: support,
          icon: const Icon(LucideIcons.lifeBuoy, size: 14),
          label: Text(l10n.helpContactSupport),
        );
    Widget retryButton() => FilledButton.icon(
          onPressed: retry,
          icon: const Icon(LucideIcons.refreshCw, size: 14),
          label: Text(l10n.astryxTryAgain),
        );
    Widget details() => CopyDetailsButton(
          detail: ErrorReport.build(
            what: f.code == null ? 'Ask Astryx' : '${f.code!.code} ${f.code!.title}',
            where: 'Help > Ask Astryx',
            error: error ?? f,
          ),
        );
    final title = _failureTitle(l10n, f);
    switch (f.kind) {
      case AssistantFailureKind.notSignedIn:
        return _StateCard(
          icon: LucideIcons.user,
          title: title,
          body: l10n.astryxSignInBody,
          actions: [
            FilledButton(
              onPressed: () => ProfileScreen.openAccount(context, ref),
              child: Text(l10n.profileSignIn),
            ),
            if (guides != null) guidesButton(),
          ],
        );
      case AssistantFailureKind.cloud:
        return _StateCard(
          icon: LucideIcons.cloudOff,
          tone: _Tone.error,
          title: title,
          body: (f.cloud ?? cloudNoAnswerNow()).message(l10n),
          actions: [if (retry != null) retryButton(), details()],
        );
      case AssistantFailureKind.refused:
        return _StateCard(
          icon: LucideIcons.alertCircle,
          tone: _Tone.warn,
          title: title,
          body: ErrorCodes.withCode(l10n.astryxRefusedBody, ErrorCodes.assistantRefused),
          actions: [details()],
        );
      case AssistantFailureKind.busy:
        return _StateCard(
          icon: LucideIcons.clock,
          tone: _Tone.warn,
          title: title,
          body: ErrorCodes.withCode(l10n.astryxBusyBody, ErrorCodes.assistantBusy),
          actions: [if (retry != null) retryButton()],
        );
      case AssistantFailureKind.notAnswering:
        return _StateCard(
          icon: LucideIcons.alertCircle,
          tone: _Tone.warn,
          title: title,
          body: ErrorCodes.withCode(l10n.astryxNotAnsweringBody, ErrorCodes.assistantNotAnswering),
          actions: [
            if (retry != null) retryButton(),
            if (_question.text.trim().isNotEmpty)
              OutlinedButton.icon(
                onPressed: () => _openTicket(
                    _Exchange(question: _question.text.trim(), sent: ReportScrub.scrub(_question.text.trim()))),
                icon: const Icon(LucideIcons.messageSquare, size: 14),
                label: Text(l10n.astryxOpenTicket),
              ),
            details(),
          ],
        );
      case AssistantFailureKind.blocked:
        final (icon, tone, body, actions) = switch (f.block) {
          AssistantBlock.paidOnly => (
              LucideIcons.sparkles,
              _Tone.neutral,
              l10n.astryxPaidBody,
              [if (guides != null) guidesButton(), if (support != null) supportButton()],
            ),
          AssistantBlock.dailyLimit => (
              LucideIcons.clock,
              _Tone.warn,
              ErrorCodes.withCode(l10n.astryxLimitBody, ErrorCodes.assistantDailyLimit),
              [if (guides != null) guidesButton(), if (support != null) supportButton()],
            ),
          AssistantBlock.capReached => (
              LucideIcons.power,
              _Tone.neutral,
              ErrorCodes.withCode(l10n.astryxCapBody, ErrorCodes.assistantCapReached),
              [if (support != null) supportButton(), if (guides != null) guidesButton()],
            ),
          AssistantBlock.planUnknown => (
              LucideIcons.alertCircle,
              _Tone.warn,
              ErrorCodes.withCode(l10n.astryxPlanUnknownBody, ErrorCodes.assistantPlanUnknown),
              [retryButtonFor(l10n), details()],
            ),
          AssistantBlock.region => (
              LucideIcons.globe,
              _Tone.neutral,
              l10n.astryxRegionBody,
              [if (guides != null) guidesButton(), if (support != null) supportButton()],
            ),
          AssistantBlock.off || null => (
              LucideIcons.power,
              _Tone.neutral,
              ErrorCodes.withCode(l10n.astryxOffBody, ErrorCodes.assistantOff),
              [if (guides != null) guidesButton(), if (support != null) supportButton()],
            ),
        };
        return _StateCard(icon: icon, tone: tone, title: title, body: body, actions: actions);
    }
  }

  Widget retryButtonFor(AppLocalizations l10n) => FilledButton.icon(
        onPressed: () {
          setState(() => _failure = null);
          ref.invalidate(assistantStatusProvider);
        },
        icon: const Icon(LucideIcons.refreshCw, size: 14),
        label: Text(l10n.astryxTryAgain),
      );
}

/// Which model answered, as people know it.
String _modelName(String? model) => switch (model) {
      'sonnet' => 'Claude Sonnet',
      'haiku' => 'Claude Haiku',
      _ => 'Claude',
    };

/// The Preview label, the same everywhere Ask Astryx is named.
class AstryxPreviewBadge extends StatelessWidget {
  const AstryxPreviewBadge({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
      decoration: BoxDecoration(color: ZestTokens.brandBadge, borderRadius: BorderRadius.circular(5)),
      child: Text(
        l10n.astryxPreview.toUpperCase(),
        style: TextStyle(
          fontFamily: 'JetBrainsMono',
          fontSize: 10.5,
          fontWeight: FontWeight.w500,
          letterSpacing: 0.6,
          color: ZestTokens.brandInk,
        ),
      ),
    );
  }
}

/// Help's Ask Astryx card (4.2.x): the question field itself, three
/// suggestions (the same for everyone), and how many are left today. Typing
/// and Enter (or send) opens Ask Astryx with the question asked.
class AstryxAskCard extends ConsumerStatefulWidget {
  const AstryxAskCard({super.key, required this.onAsk});

  /// Opens Ask Astryx with [question] to ask ('' opens it empty).
  final ValueChanged<String> onAsk;

  @override
  ConsumerState<AstryxAskCard> createState() => _AstryxAskCardState();
}

class _AstryxAskCardState extends ConsumerState<AstryxAskCard> {
  final _field = RecordingMaskedController();

  @override
  void dispose() {
    _field.dispose();
    super.dispose();
  }

  void _go([String? text]) {
    final q = (text ?? _field.text).trim();
    _field.clear();
    widget.onAsk(q);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    ref.maskWhileRecording([_field]);
    final status = ref.watch(assistantStatusProvider).valueOrNull;
    final touch = isTouchLayout;
    final suggestions = [l10n.astryxSuggestConnect, l10n.astryxSuggestSync, l10n.astryxSuggestTmux];
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      decoration: BoxDecoration(
        color: AppColors.v3Surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.v3BorderSubtle),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(LucideIcons.sparkles, size: 16, color: ZestTokens.brandInk),
              const SizedBox(width: 8),
              // The name takes the room there is, and wraps between words.
              Expanded(
                child: Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Semantics(
                      header: true,
                      child: Text(l10n.astryxTitle, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
                    ),
                    const AstryxPreviewBadge(),
                  ],
                ),
              ),
              if (status != null && status.available) ...[
                const SizedBox(width: 8),
                _Meter(left: status.leftToday, limit: status.dailyLimit),
              ],
            ],
          ),
          const SizedBox(height: 4),
          Text(l10n.astryxHomeBody, style: TextStyle(fontSize: 12.5, height: 1.4, color: AppColors.v3TextSecondary)),
          const SizedBox(height: 10),
          Container(
            padding: const EdgeInsets.only(left: 12),
            decoration: BoxDecoration(
              color: AppColors.v3Background,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: AppColors.v3BorderSubtle),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Semantics(label: l10n.astryxHomeHint, child: TextField(
                    key: const ValueKey('help-astryx-field'),
                    controller: _field,
                    textInputAction: TextInputAction.send,
                    onSubmitted: (_) => _go(),
                    inputFormatters: [LengthLimitingTextInputFormatter(AssistantService.questionMax)],
                    style: const TextStyle(fontSize: 13.5),
                    decoration: InputDecoration(
                      // The box about it is the field's: the theme's own fill and
                      // outline drew a second one inside.
                      isCollapsed: true,
                      filled: false,
                      border: InputBorder.none,
                      enabledBorder: InputBorder.none,
                      focusedBorder: InputBorder.none,
                      disabledBorder: InputBorder.none,
                      errorBorder: InputBorder.none,
                      focusedErrorBorder: InputBorder.none,
                      hintText: l10n.astryxHomeHint,
                      hintStyle: TextStyle(fontSize: 13.5, color: AppColors.v3TextTertiary),
                    ),
                  )),
                ),
                IconButton(
                  key: const ValueKey('help-astryx-send'),
                  tooltip: l10n.astryxTitle,
                  constraints: BoxConstraints.tightFor(width: touch ? 48 : 36, height: touch ? 48 : 36),
                  icon: Icon(LucideIcons.arrowUp, size: 17, color: ZestTokens.brandInk),
                  onPressed: _go,
                ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final s in suggestions) _Suggestion(text: s, onTap: () => _go(s)),
            ],
          ),
        ],
      ),
    );
  }
}

/// "N left": today's questions, small, where the conversation is.
class _Meter extends StatelessWidget {
  const _Meter({required this.left, required this.limit});

  final int left;
  final int limit;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return Semantics(
      liveRegion: true,
      label: l10n.astryxLeftToday(left, limit),
      excludeSemantics: true,
      child: Tooltip(
        message: l10n.astryxLeftToday(left, limit),
        child: Container(
          key: const ValueKey('astryx-meter'),
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
          decoration: BoxDecoration(
            color: AppColors.v3Elevated,
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: AppColors.v3BorderSubtle),
          ),
          child: Text(
            l10n.astryxLeftShort(left),
            style: TextStyle(
              fontSize: 11.5,
              fontFeatures: const [FontFeature.tabularFigures()],
              color: left == 0 ? AppColors.v3Warning : AppColors.v3TextSecondary,
            ),
          ),
        ),
      ),
    );
  }
}

/// An empty conversation: what Astryx does, and where to start.
class _Empty extends StatelessWidget {
  const _Empty({required this.onSuggestion});

  final ValueChanged<String>? onSuggestion;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final suggestions = [l10n.astryxSuggestConnect, l10n.astryxSuggestSync, l10n.astryxSuggestTmux];
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(color: ZestTokens.brandBadge, borderRadius: BorderRadius.circular(10)),
            child: Icon(LucideIcons.sparkles, size: 18, color: ZestTokens.brandInk),
          ),
          const SizedBox(height: 12),
          Semantics(
            header: true,
            child: Text(l10n.astryxEmptyTitle, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600)),
          ),
          const SizedBox(height: 6),
          Text(l10n.astryxIntro, style: TextStyle(fontSize: 13, height: 1.5, color: AppColors.v3TextSecondary)),
          const SizedBox(height: 14),
          if (onSuggestion != null)
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final s in suggestions) _Suggestion(text: s, onTap: () => onSuggestion!(s)),
              ],
            ),
        ],
      ),
    );
  }
}

class _Suggestion extends StatelessWidget {
  const _Suggestion({required this.text, required this.onTap});

  final String text;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return ZestPressable(
      onTap: onTap,
      semanticLabel: text,
      excludeChildSemantics: true,
      borderRadius: 20,
      child: Container(
        constraints: BoxConstraints(minHeight: minTapTarget(context) - 4),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
        decoration: BoxDecoration(
          color: AppColors.v3Elevated,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: AppColors.v3BorderSubtle),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(child: Text(text, style: TextStyle(fontSize: 12.5, color: AppColors.v3TextPrimary))),
          ],
        ),
      ),
    );
  }
}

/// A chip in the box: on (in the accent) or off, a tap turns it over.
class _Chip extends StatelessWidget {
  const _Chip({
    super.key,
    required this.icon,
    required this.label,
    required this.tooltip,
    required this.on,
    required this.onTap,
    this.busy = false,
  });

  final IconData icon;
  final String label;
  final String tooltip;
  final bool on;
  final bool busy;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final color = on ? ZestTokens.brandInk : AppColors.v3TextSecondary;
    return Tooltip(
      message: tooltip,
      child: ZestPressable(
        onTap: onTap,
        toggled: on,
        semanticLabel: label,
        semanticHint: tooltip,
        excludeChildSemantics: true,
        borderRadius: 20,
        child: Container(
          constraints: BoxConstraints(minHeight: minTapTarget(context) - 4),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          decoration: BoxDecoration(
            color: on ? ZestTokens.brandBadge : Colors.transparent,
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: on ? ZestTokens.brand.withValues(alpha: 0.55) : AppColors.v3BorderSubtle),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (busy)
                const SizedBox(width: 12, height: 12, child: ButtonSpinner())
              else
                Icon(on ? LucideIcons.check : icon, size: 13, color: color),
              const SizedBox(width: 6),
              Flexible(child: Text(label, style: TextStyle(fontSize: 12, color: color, fontWeight: FontWeight.w500))),
            ],
          ),
        ),
      ),
    );
  }
}

/// The screenshot in the box, small, with Retake and Remove.
class _AttachedShot extends StatelessWidget {
  const _AttachedShot({required this.png, required this.onRetake, required this.onRemove});

  final Uint8List png;
  final VoidCallback? onRetake;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return Row(
      key: const ValueKey('astryx-screenshot'),
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(4),
          child: Semantics(
            image: true,
            label: l10n.astryxScreenshotRedacted,
            child: SizedBox(
              width: 64,
              height: 40,
              child: Image.memory(png, fit: BoxFit.cover, errorBuilder: (_, _, _) => const SizedBox()),
            ),
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(l10n.astryxScreenshotRedacted, style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600)),
              Text(l10n.feedbackAttachRedacted,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11, height: 1.3, color: AppColors.v3TextSecondary)),
            ],
          ),
        ),
        IconButton(
          tooltip: l10n.feedbackAttachRetake,
          onPressed: onRetake,
          icon: const Icon(LucideIcons.refreshCw, size: 15),
        ),
        IconButton(
          key: const ValueKey('astryx-screenshot-remove'),
          tooltip: l10n.reportScreenshotRemove,
          onPressed: onRemove,
          icon: const Icon(LucideIcons.x, size: 16),
        ),
      ],
    );
  }
}

/// What the person asked, on the right, with what went with it.
class _QuestionBubble extends ConsumerWidget {
  const _QuestionBubble({required this.question, required this.screenshot, required this.setup});

  final String question;
  final bool screenshot;
  final bool setup;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    Widget tag(IconData icon, String text) => Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 12, color: AppColors.v3TextTertiary),
            const SizedBox(width: 4),
            Text(text, style: TextStyle(fontSize: 11.5, color: AppColors.v3TextTertiary)),
          ],
        );
    return Align(
      alignment: AlignmentDirectional.centerEnd,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520),
        child: Semantics(
          label: l10n.astryxYouAsked,
          child: Container(
            padding: const EdgeInsets.fromLTRB(12, 9, 12, 9),
            decoration: BoxDecoration(
              color: AppColors.v3Elevated,
              border: Border.all(color: AppColors.v3BorderSubtle),
              borderRadius: const BorderRadiusDirectional.only(
                topStart: Radius.circular(12),
                topEnd: Radius.circular(12),
                bottomStart: Radius.circular(12),
                bottomEnd: Radius.circular(4),
              ).resolve(Directionality.of(context)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (question.isNotEmpty)
                  SelectableText(Redactable.freeText(question).displayIn(ref),
                      style: const TextStyle(fontSize: 13.5, height: 1.45)),
                if (screenshot || setup) ...[
                  const SizedBox(height: 5),
                  Wrap(
                    spacing: 10,
                    runSpacing: 2,
                    children: [
                      if (screenshot) tag(LucideIcons.crop, l10n.astryxScreenshotRedacted),
                      if (setup) tag(LucideIcons.slidersHorizontal, l10n.astryxSetupTag),
                    ],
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

/// Astryx asks to read the setup details: what is in them, what never is,
/// and the three ways on. Nothing goes until one is pressed.
class _SetupRequest extends StatelessWidget {
  const _SetupRequest({
    required this.reason,
    required this.busy,
    required this.onShare,
    required this.onWithout,
    required this.onSee,
  });

  final String reason;
  final bool busy;
  final VoidCallback onShare;
  final VoidCallback onWithout;
  final VoidCallback onSee;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    Widget point(IconData icon, Color color, String text) => Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(padding: const EdgeInsets.only(top: 2), child: Icon(icon, size: 14, color: color)),
              const SizedBox(width: 8),
              Expanded(child: Text(text, style: TextStyle(fontSize: 12.5, height: 1.45, color: AppColors.v3TextSecondary))),
            ],
          ),
        );
    final share = FilledButton.icon(
      key: const ValueKey('astryx-share-setup'),
      onPressed: busy ? null : onShare,
      icon: const Icon(LucideIcons.slidersHorizontal, size: 14),
      label: Text(l10n.astryxWantsShare),
    );
    final without = OutlinedButton(
      key: const ValueKey('astryx-without-setup'),
      onPressed: busy ? null : onWithout,
      child: Text(l10n.astryxWantsWithout),
    );
    final see = TextButton(
      key: const ValueKey('astryx-see-setup'),
      onPressed: busy ? null : onSee,
      child: Text(l10n.astryxWantsSee),
    );
    return Semantics(
      container: true,
      child: Container(
        key: const ValueKey('astryx-wants-setup'),
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
        decoration: BoxDecoration(
          color: AppColors.v3Surface,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: ZestTokens.brand.withValues(alpha: 0.45)),
        ),
        child: LayoutBuilder(builder: (context, box) {
          final narrow = box.maxWidth < 380;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(children: [
                Icon(LucideIcons.sparkles, size: 13, color: ZestTokens.brandInk),
                const SizedBox(width: 6),
                Expanded(
                  child: Semantics(
                    header: true,
                    child: Text(l10n.astryxWantsTitle, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
                  ),
                ),
              ]),
              const SizedBox(height: 6),
              if (reason.isNotEmpty) ...[
                Text(reason, style: const TextStyle(fontSize: 13, height: 1.45)),
                const SizedBox(height: 4),
              ],
              Text(l10n.astryxWantsBody, style: const TextStyle(fontSize: 13, height: 1.45)),
              point(LucideIcons.check, AppColors.v3Success, l10n.astryxWantsHas),
              point(LucideIcons.x, AppColors.v3Error, l10n.astryxWantsNever),
              const SizedBox(height: 12),
              if (narrow) ...[
                share,
                const SizedBox(height: 6),
                without,
                see,
              ] else
                Wrap(spacing: 8, runSpacing: 6, children: [share, without, see]),
              const SizedBox(height: 4),
              Text(l10n.astryxWantsFree, style: TextStyle(fontSize: 11.5, color: AppColors.v3TextTertiary)),
            ],
          );
        }),
      ),
    );
  }
}

/// The setup lines an answer says it used, quoted as they went.
class _UsedSetup extends StatelessWidget {
  const _UsedSetup({required this.lines});

  final List<String> lines;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return Container(
      key: const ValueKey('astryx-used-setup'),
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
      decoration: BoxDecoration(
        color: AppColors.v3Background,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: AppColors.v3BorderSubtle),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            Icon(LucideIcons.slidersHorizontal, size: 12, color: AppColors.v3TextTertiary),
            const SizedBox(width: 6),
            Text(l10n.astryxFromYourSetup.toUpperCase(),
                style: TextStyle(
                    fontSize: 10.5, letterSpacing: 1.2, fontWeight: FontWeight.w600, color: AppColors.v3TextTertiary)),
          ]),
          const SizedBox(height: 4),
          for (final line in lines)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: SelectableText(line,
                  style: TextStyle(fontFamily: 'JetBrainsMono', fontSize: 11.5, height: 1.4, color: AppColors.v3TextPrimary)),
            ),
        ],
      ),
    );
  }
}

/// "Did that fix it?" with Yes and No; once answered, what was said.
class _FixedRow extends StatelessWidget {
  const _FixedRow({required this.fixed, required this.onAnswer});

  final bool? fixed;
  final ValueChanged<bool> onAnswer;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final touch = isTouchLayout;
    if (fixed == true) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8),
        child: Semantics(
          liveRegion: true,
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(LucideIcons.check, size: 14, color: AppColors.v3Success),
            const SizedBox(width: 6),
            Text(l10n.astryxGladItHelped, style: TextStyle(fontSize: 12.5, color: AppColors.v3TextSecondary)),
          ]),
        ),
      );
    }
    final style = TextButton.styleFrom(
      minimumSize: Size(touch ? 48 : 40, touch ? 48 : 32),
      padding: const EdgeInsets.symmetric(horizontal: 10),
    );
    // Wraps where the panel is narrow: the question, then its two answers.
    return Wrap(
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Padding(
          padding: const EdgeInsetsDirectional.only(start: 8, end: 4),
          child: Text(l10n.astryxDidItHelp, style: TextStyle(fontSize: 12.5, color: AppColors.v3TextSecondary)),
        ),
        TextButton.icon(
          key: const ValueKey('astryx-fixed-yes'),
          style: style,
          onPressed: fixed == null ? () => onAnswer(true) : null,
          icon: const Icon(LucideIcons.thumbsUp, size: 14),
          label: Text(l10n.astryxYes),
        ),
        TextButton.icon(
          key: const ValueKey('astryx-fixed-no'),
          style: style,
          onPressed: fixed == null ? () => onAnswer(false) : null,
          icon: const Icon(LucideIcons.thumbsDown, size: 14),
          label: Text(l10n.astryxNo),
        ),
      ],
    );
  }
}

/// After No: a private ticket, filled in.
class _NotFixed extends StatelessWidget {
  const _NotFixed({required this.onOpen});

  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
      decoration: BoxDecoration(
        color: AppColors.v3Surface,
        border: Border.all(color: AppColors.v3BorderSubtle),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(LucideIcons.lifeBuoy, size: 16, color: AppColors.v3TextTertiary),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(l10n.astryxNotFixedTitle, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                const SizedBox(height: 2),
                Text(l10n.astryxNotFixedBody,
                    style: TextStyle(fontSize: 12.5, height: 1.4, color: AppColors.v3TextSecondary)),
                const SizedBox(height: 8),
                OutlinedButton.icon(
                  key: const ValueKey('astryx-open-ticket'),
                  onPressed: onOpen,
                  icon: const Icon(LucideIcons.messageSquare, size: 14),
                  label: Text(l10n.astryxOpenTicket),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// What is sent, in plain sections: the question (as it goes, after
/// redaction), the screenshot (shown), the setup details (every line), each
/// with Remove; Copy as text; the request itself behind Show the request.
/// [shareAction]: shown from Astryx's request, with Share and answer.
class _WhatIsSentDialog extends ConsumerStatefulWidget {
  const _WhatIsSentDialog({
    required this.question,
    required this.screenshot,
    required this.setup,
    required this.history,
    this.onRemoveScreenshot,
    this.onRemoveSetup,
    this.shareAction = false,
  });

  final String question;
  final Uint8List? screenshot;
  final List<String>? setup;
  final List<AssistantTurn> history;
  final VoidCallback? onRemoveScreenshot;
  final VoidCallback? onRemoveSetup;
  final bool shareAction;

  @override
  ConsumerState<_WhatIsSentDialog> createState() => _WhatIsSentDialogState();
}

class _WhatIsSentDialogState extends ConsumerState<_WhatIsSentDialog> {
  late Uint8List? _shot = widget.screenshot;
  late List<String>? _setup = widget.setup;
  bool _raw = false;

  Map<String, dynamic> get _request {
    final status = ref.read(assistantStatusProvider).valueOrNull;
    return AssistantService.request(
      question: widget.question,
      history: widget.history,
      images: [?_shot],
      setup: _setup ?? const [],
      setupLinesMax: status?.setupLinesMax ?? AssistantService.setupLinesMax,
      setupLineMax: status?.setupLineMax ?? AssistantService.setupLineMax,
      setupTotalMax: status?.setupTotalMax ?? AssistantService.setupTotalMax,
    );
  }

  String _asText(AppLocalizations l10n) {
    final r = _request;
    final b = StringBuffer()
      ..writeln(l10n.astryxQuestionLabel)
      ..writeln(r['question']);
    if (_shot != null) {
      b
        ..writeln()
        ..writeln(l10n.astryxScreenshotRedacted);
    }
    final lines = r['setup'] as List? ?? const [];
    if (lines.isNotEmpty) {
      b
        ..writeln()
        ..writeln(l10n.astryxSentSetup);
      for (final l in lines) {
        b.writeln(l);
      }
    }
    return b.toString().trimRight();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final r = _request;
    final question = (r['question'] as String?) ?? '';
    final lines = [for (final l in (r['setup'] as List? ?? const [])) l as String];
    Widget heading(String text, {VoidCallback? onRemove, Key? removeKey}) => Padding(
          padding: const EdgeInsets.only(top: 14, bottom: 6),
          child: Row(
            children: [
              Expanded(
                child: Semantics(
                  header: true,
                  child: Text(text.toUpperCase(),
                      style: TextStyle(
                          fontSize: 10.5,
                          letterSpacing: 1.2,
                          fontWeight: FontWeight.w600,
                          color: AppColors.v3TextTertiary)),
                ),
              ),
              if (onRemove != null)
                TextButton(key: removeKey, onPressed: onRemove, child: Text(l10n.astryxSentRemove)),
            ],
          ),
        );
    final box = BoxDecoration(
      color: AppColors.v3Background,
      borderRadius: BorderRadius.circular(8),
      border: Border.all(color: AppColors.v3BorderSubtle),
    );
    final close = MaterialLocalizations.of(context);
    return ZestDialogShell(
      size: ZestModalSize.standard,
      tone: ZestDialogTone.info,
      icon: LucideIcons.eye,
      title: l10n.astryxSentTitle,
      onClose: () => Navigator.of(context).pop(),
      body: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(l10n.astryxWhatIsSentNote, style: TextStyle(fontSize: 12, height: 1.4, color: AppColors.v3TextSecondary)),
              heading(l10n.astryxQuestionLabel),
              Container(
                padding: const EdgeInsets.all(10),
                decoration: box,
                child: SelectableText(
                  question.isEmpty ? l10n.astryxSentNothing : Redactable.freeText(question).displayIn(ref),
                  style: TextStyle(fontSize: 13, height: 1.45, color: question.isEmpty ? AppColors.v3TextTertiary : null),
                ),
              ),
              if (_shot != null) ...[
                heading(l10n.astryxScreenshotRedacted,
                    removeKey: const ValueKey('astryx-sent-remove-shot'),
                    onRemove: widget.onRemoveScreenshot == null
                        ? null
                        : () {
                            widget.onRemoveScreenshot!();
                            setState(() => _shot = null);
                          }),
                ClipRRect(
                  borderRadius: BorderRadius.circular(6),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 180),
                    child: Image.memory(_shot!, fit: BoxFit.contain, errorBuilder: (_, _, _) => const SizedBox()),
                  ),
                ),
              ],
              if (lines.isNotEmpty) ...[
                heading(l10n.astryxSentSetup,
                    removeKey: const ValueKey('astryx-sent-remove-setup'),
                    onRemove: widget.onRemoveSetup == null
                        ? null
                        : () {
                            widget.onRemoveSetup!();
                            setState(() => _setup = null);
                          }),
                Container(
                  key: const ValueKey('astryx-sent-setup'),
                  padding: const EdgeInsets.all(10),
                  decoration: box,
                  child: SelectableText(
                    lines.join('\n'),
                    style: const TextStyle(fontFamily: 'JetBrainsMono', fontSize: 11.5, height: 1.45),
                  ),
                ),
              ],
              const SizedBox(height: 10),
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: TextButton(
                  key: const ValueKey('astryx-sent-raw'),
                  onPressed: () => setState(() => _raw = !_raw),
                  child: Text(l10n.astryxSentShowRequest),
                ),
              ),
              if (_raw)
                Container(
                  key: const ValueKey('astryx-payload'),
                  padding: const EdgeInsets.all(10),
                  decoration: box,
                  child: SelectableText(
                    // Masked in recording mode, as the box it came from is.
                    Redactable.freeText(AssistantService.previewOf(r)).displayIn(ref),
                    style: const TextStyle(fontFamily: 'JetBrainsMono', fontSize: 11, height: 1.4),
                  ),
                ),
            ],
          ),
      // A side option, bottom left: the parts as plain text, nothing more.
      tertiaryKey: const ValueKey('astryx-sent-copy'),
      tertiaryAction: (
        label: l10n.astryxSentCopy,
        onPressed: () async {
          await Clipboard.setData(ClipboardData(text: _asText(l10n)));
          if (context.mounted) showTopSnackBar(context, l10n.astryxSentCopied, isSuccess: true);
        },
      ),
      secondaryAction: widget.shareAction
          ? (label: close.cancelButtonLabel, onPressed: () => Navigator.of(context).pop(false))
          : null,
      primaryKey: ValueKey(widget.shareAction ? 'astryx-sent-share' : 'astryx-sent-close'),
      primaryAction: widget.shareAction
          ? (label: l10n.astryxWantsShare, onPressed: () => Navigator.of(context).pop(true), icon: null)
          : (label: close.closeButtonLabel, onPressed: () => Navigator.of(context).pop(), icon: null),
    );
  }
}

class _Warning extends StatelessWidget {
  const _Warning({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: AppColors.v3Error.withValues(alpha: 0.12),
        border: Border.all(color: AppColors.v3Error.withValues(alpha: 0.35)),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(LucideIcons.alertTriangle, size: 15, color: AppColors.v3Error),
          const SizedBox(width: 8),
          Expanded(child: Text(text, style: TextStyle(fontSize: 12.5, height: 1.4, color: AppColors.v3TextPrimary))),
        ],
      ),
    );
  }
}

class _DocLink extends StatelessWidget {
  const _DocLink({required this.doc, required this.onOpen});

  final AssistantDoc doc;
  final ValueChanged<String> onOpen;

  @override
  Widget build(BuildContext context) {
    return ZestPressable(
      link: true,
      onTap: () => onOpen(doc.url),
      semanticLabel: doc.name,
      excludeChildSemantics: true,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 2),
        child: Row(
          children: [
            Icon(LucideIcons.bookOpen, size: 15, color: ZestTokens.brandInk),
            const SizedBox(width: 8),
            Expanded(
              child: Text(doc.name, style: TextStyle(fontSize: 13, color: ZestTokens.brandInk)),
            ),
            Icon(LucideIcons.externalLink, size: 13, color: AppColors.v3TextTertiary),
          ],
        ),
      ),
    );
  }
}

enum _Tone { neutral, warn, error }

/// A state that stops the panel, or a failure under the conversation.
class _StateCard extends StatelessWidget {
  const _StateCard({
    required this.icon,
    required this.title,
    required this.body,
    this.tone = _Tone.neutral,
    this.actions = const [],
    this.code,
    this.links = const [],
    this.onLink,
  });

  final IconData icon;
  final String title;
  final String body;
  final _Tone tone;
  final List<Widget> actions;
  final ErrorCode? code;
  final List<AssistantDoc> links;
  final ValueChanged<String>? onLink;

  @override
  Widget build(BuildContext context) {
    final color = switch (tone) {
      _Tone.neutral => AppColors.v3TextSecondary,
      _Tone.warn => AppColors.v3Warning,
      _Tone.error => AppColors.v3Error,
    };
    final text = code == null ? body : ErrorCodes.withCode(body, code!);
    return Semantics(
      container: true,
      child: Container(
        key: const ValueKey('astryx-state'),
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 14),
        decoration: BoxDecoration(
          color: AppColors.v3Surface,
          border: Border.all(color: tone == _Tone.error ? AppColors.v3Error.withValues(alpha: 0.35) : AppColors.v3BorderSubtle),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(color: color.withValues(alpha: 0.13), borderRadius: BorderRadius.circular(10)),
              child: Icon(icon, size: 20, color: color),
            ),
            const SizedBox(height: 10),
            Semantics(
              header: true,
              child: Text(title, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600, height: 1.3)),
            ),
            const SizedBox(height: 6),
            SelectableText(text, style: TextStyle(fontSize: 13, height: 1.5, color: AppColors.v3TextSecondary)),
            if (links.isNotEmpty) ...[
              const SizedBox(height: 6),
              for (final d in links) _DocLink(doc: d, onOpen: onLink ?? (_) {}),
            ],
            if (actions.isNotEmpty) ...[
              const SizedBox(height: 12),
              Wrap(spacing: 8, runSpacing: 8, children: actions),
            ],
          ],
        ),
      ),
    );
  }
}
