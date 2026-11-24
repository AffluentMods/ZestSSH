import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart' show Ticker;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:xterm/xterm.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/l10n/time_ago.dart' show durationWords;
import 'package:zestssh/l10n/time_text.dart';
import 'package:zestssh/models/redactable.dart';
import 'package:zestssh/providers/desktop_providers.dart';
import 'package:zestssh/providers/settings_providers.dart';
import 'package:zestssh/services/session_transcript_service.dart';
import 'package:zestssh/services/transcript_file.dart';
import 'package:zestssh/theme/app_colors.dart';
import 'package:zestssh/theme/zest_tokens.dart';
import 'package:zestssh/ui/screens/replay/replay_index.dart';
import 'package:zestssh/ui/widgets/load_error_state.dart';
import 'package:zestssh/ui/widgets/responsive_scaffold.dart';
import 'package:zestssh/ui/widgets/terminal_paste.dart';
import 'package:zestssh/ui/widgets/top_snackbar.dart';
import 'package:zestssh/ui/widgets/zest_button.dart';
import 'package:zestssh/ui/widgets/zest_list_search_field.dart';
import 'package:zestssh/ui/widgets/zest_sheet.dart';
import 'package:zestssh/utils/byte_size.dart';
import 'package:zestssh/utils/platform_utils.dart';

/// Data class passed via route extras to [SessionReplayScreen].
class SessionReplayData {
  final String sessionId;
  final String connectionLabel;
  final DateTime startedAt;
  final List<RecordingEntry> entries;

  /// Where the session was connected (user@host), when known.
  final String address;

  /// How big the recording is: its file's size when it was read from one.
  final int? sizeBytes;

  const SessionReplayData({
    required this.sessionId,
    required this.connectionLabel,
    required this.startedAt,
    required this.entries,
    this.address = '',
    this.sizeBytes,
  });

  /// Total duration of the recording.
  Duration get duration =>
      entries.isNotEmpty ? entries.last.timestamp : Duration.zero;

  /// How big it is, in bytes: its file's size, else its output's.
  int get size => sizeBytes ?? entries.fold(0, (n, e) => n + utf8.encode(e.data).length);

  /// A saved recording's text ([whole]) as a replay, or null when it keeps
  /// no timing to play. [startedAt] stands in where its header has no start.
  static SessionReplayData? fromTranscript(String whole, {required int sizeBytes, required DateTime startedAt}) {
    final frames = TranscriptFile.frames(whole);
    if (frames == null) return null;
    final header = TranscriptHeader.parse(whole);
    return SessionReplayData(
      sessionId: '',
      connectionLabel: header?.host ?? '',
      address: header?.address ?? '',
      startedAt: header?.startedAt ?? startedAt,
      sizeBytes: sizeBytes,
      entries: [for (final (at, data) in frames) RecordingEntry(timestamp: at, data: data)],
    );
  }
}

/// A saved recording, opened from its file and played: what Transcripts
/// opens for one marked Replay. One that does not open says why, with the
/// details to copy.
class SavedReplayScreen extends ConsumerStatefulWidget {
  const SavedReplayScreen({super.key, required this.path});

  final String path;

  @override
  ConsumerState<SavedReplayScreen> createState() => _SavedReplayScreenState();
}

class _SavedReplayScreenState extends ConsumerState<SavedReplayScreen> {
  Object? _why;
  late final Future<SessionReplayData?> _data = _load();

  Future<SessionReplayData?> _load() async {
    final text = await SessionTranscriptService.readFromFile(widget.path);
    _why = SessionTranscriptService.lastReadError;
    if (text == null) return null;
    final file = File(widget.path);
    final data = SessionReplayData.fromTranscript(text,
        sizeBytes: await file.length(), startedAt: await file.lastModified());
    if (data == null) _why = StateError('This transcript keeps no timing of its output to play back');
    return data;
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return FutureBuilder<SessionReplayData?>(
      future: _data,
      builder: (context, snap) {
        final data = snap.data;
        if (snap.connectionState == ConnectionState.done && data != null) {
          return SessionReplayScreen(data: data);
        }
        return ResponsiveScaffold(
          title: l10n.replayTitleNoHost,
          body: snap.connectionState == ConnectionState.done
              ? LoadErrorState(
                  icon: LucideIcons.lock,
                  message: l10n.replayNotOpened,
                  hint: l10n.transcriptNotOpenedHint,
                  where: 'Opening a saved replay',
                  error: _why ?? snap.error ?? 'Not opened',
                )
              : const Center(child: CircularProgressIndicator()),
        );
      },
    );
  }
}

/// A recorded terminal session, played back.
///
/// What it is at once: the host, where, when, how long and how big, with
/// Find, Copy text and Save as file beside it. The commands typed at a prompt
/// are its chapters ([ReplayIndex]): a click jumps there, and one whose
/// output looks like an error is marked, on the timeline too. Back and
/// forward a command, speeds to pick, and Skip pauses (a long idle stretch
/// plays in a moment). The terminal takes the window. A phone has the same
/// with the header in two lines, the chapters in a sheet, and the speeds in
/// the row of Play.
class SessionReplayScreen extends ConsumerStatefulWidget {
  final SessionReplayData data;

  const SessionReplayScreen({super.key, required this.data});

  /// The speeds to pick from.
  static const speeds = [0.5, 1.0, 2.0, 4.0];

  /// With Skip pauses, the longest a stretch with no output plays for, in
  /// the recording's time.
  static const idleCap = Duration(seconds: 1);

  @override
  ConsumerState<SessionReplayScreen> createState() => _SessionReplayScreenState();
}

class _SessionReplayScreenState extends ConsumerState<SessionReplayScreen> with SingleTickerProviderStateMixin {
  late Terminal _terminal = Terminal(maxLines: 5000);
  int _terminalGeneration = 0;
  final TerminalController _terminalController = TerminalController();
  final _copyOnRelease = CopyOnRelease();

  late final ReplayIndex _index = ReplayIndex.build(widget.data.entries);

  /// How many pieces of output the terminal has been given.
  int _written = 0;

  /// Where the playback is, in the recording's time.
  Duration _position = Duration.zero;
  bool _playing = false;
  double _speed = 1.0;
  bool _skipPauses = false;

  /// Moves the playback on with each frame drawn, by the time since the last.
  late final Ticker _ticker;
  Duration _lastTick = Duration.zero;

  @override
  void initState() {
    super.initState();
    _ticker = createTicker(_tick);
  }

  final _find = TextEditingController();
  final _findFocus = FocusNode();
  List<int> _matches = const [];
  int _match = -1;
  bool _findOpen = false;
  TerminalHighlight? _highlight;

  List<RecordingEntry> get _frames => widget.data.entries;
  List<ReplayChapter> get _chapters => _index.chapters;

  @override
  void dispose() {
    _ticker.dispose();
    _highlight?.dispose();
    _terminalController.dispose();
    _find.dispose();
    _findFocus.dispose();
    super.dispose();
  }

  // ── Playback ────────────────────────────────────────────────────────

  void _play() {
    if (_frames.isEmpty) return;
    if (_written >= _frames.length && _position >= widget.data.duration) _showFrames(0);
    _lastTick = Duration.zero;
    if (!_ticker.isActive) _ticker.start();
    setState(() => _playing = true);
  }

  void _pause() {
    _ticker.stop();
    setState(() => _playing = false);
  }

  void _tick(Duration elapsed) {
    if (!mounted) return;
    final step = elapsed - _lastTick;
    _lastTick = elapsed;
    var position = _position + step * _speed;
    if (_skipPauses && _written < _frames.length) {
      final last = _written == 0 ? Duration.zero : _frames[_written - 1].timestamp;
      final next = _frames[_written].timestamp;
      if (position - last > SessionReplayScreen.idleCap && next > position) position = next;
    }
    _writeUpTo(position);
    if (_written >= _frames.length) {
      position = widget.data.duration;
      _ticker.stop();
      _playing = false;
    }
    setState(() => _position = position);
  }

  void _writeUpTo(Duration t) {
    while (_written < _frames.length && _frames[_written].timestamp <= t) {
      _terminal.write(_frames[_written].data);
      _written++;
    }
  }

  /// Shows the first [count] pieces of output: onward from where it is, or
  /// from the start in a fresh terminal of the same size when going back
  /// (a cleared one keeps the modes and colours it was left in).
  void _showFrames(int count) {
    count = count.clamp(0, _frames.length);
    _clearHighlight();
    if (count < _written) {
      final fresh = Terminal(maxLines: 5000);
      fresh.resize(_terminal.viewWidth, _terminal.viewHeight);
      _terminal = fresh;
      _terminalGeneration++;
      _written = 0;
    }
    while (_written < count) {
      _terminal.write(_frames[_written].data);
      _written++;
    }
    _position = count == 0 ? Duration.zero : _frames[count - 1].timestamp;
    setState(() {});
  }

  void _seekTo(Duration t) {
    var lo = 0, hi = _frames.length;
    while (lo < hi) {
      final mid = (lo + hi) >> 1;
      if (_frames[mid].timestamp <= t) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    _showFrames(lo);
    setState(() => _position = t);
  }

  void _setSpeed(double speed) => setState(() => _speed = speed);

  // ── Chapters ────────────────────────────────────────────────────────

  /// The chapter the playback is in: the last whose command has been shown.
  int get _currentChapter {
    var current = -1;
    for (var i = 0; i < _chapters.length; i++) {
      if (_chapters[i].frame < _written) current = i;
    }
    return current;
  }

  void _jumpTo(int chapter) => _showFrames(_chapters[chapter].frame + 1);

  void _previousChapter() {
    final current = _currentChapter;
    if (current < 0) return _showFrames(0);
    // Two seconds into a command, back goes to its start; else to the one
    // before, as a player's back does.
    if (_position - _chapters[current].at > const Duration(seconds: 2)) return _jumpTo(current);
    if (current == 0) return _showFrames(0);
    _jumpTo(current - 1);
  }

  void _nextChapter() {
    for (var i = 0; i < _chapters.length; i++) {
      if (_chapters[i].frame + 1 > _written) return _jumpTo(i);
    }
  }

  // ── Find ────────────────────────────────────────────────────────────

  void _onFind(String query) {
    final matches = _index.find(query);
    var first = -1;
    if (matches.isNotEmpty) {
      // The first match from where the playback is, else the first of all.
      first = matches.indexWhere((f) => f + 1 >= _written);
      if (first < 0) first = 0;
    }
    setState(() {
      _matches = matches;
      _match = first;
    });
    if (first >= 0) {
      _goToMatch(first);
    } else {
      _clearHighlight();
    }
  }

  void _stepMatch(int by) {
    if (_matches.isEmpty) return;
    final next = (_match + by) % _matches.length;
    setState(() => _match = next < 0 ? next + _matches.length : next);
    _goToMatch(_match);
  }

  void _goToMatch(int i) {
    _showFrames(_matches[i] + 1);
    _highlightLast(_find.text.trim());
  }

  void _clearHighlight() {
    _highlight?.dispose();
    _highlight = null;
  }

  /// Marks the last place on the screen [query] is (the match just shown is
  /// the newest output).
  void _highlightLast(String query) {
    _clearHighlight();
    if (query.isEmpty) return;
    final q = query.toLowerCase();
    final buffer = _terminal.buffer;
    for (var y = buffer.lines.length - 1; y >= 0; y--) {
      final text = buffer.lines[y].toString().toLowerCase();
      final x = text.lastIndexOf(q);
      if (x < 0) continue;
      try {
        _highlight = _terminalController.highlight(
          p1: buffer.createAnchor(x, y),
          p2: buffer.createAnchor(x + q.length, y),
          color: AppColors.brandOrange.withValues(alpha: 0.45),
        );
      } catch (_) {
        // A line that changed under it: nothing marked.
      }
      return;
    }
  }

  // ── Copy and save ───────────────────────────────────────────────────

  /// The whole recording as text, drawn by a terminal of its own as wide as
  /// this one, so a line written over or wrapped reads as it was shown.
  Terminal _wholeTerminal() {
    final t = Terminal(maxLines: 1 << 17);
    t.resize(math.max(_terminal.viewWidth, 80), math.max(_terminal.viewHeight, 24));
    for (final f in _frames) {
      t.write(f.data);
    }
    return t;
  }

  Future<void> _copyText() async {
    final l10n = AppLocalizations.of(context)!;
    final text = SessionTranscriptService.getBufferText(_wholeTerminal()).trimRight();
    await Clipboard.setData(ClipboardData(text: text));
    if (mounted) showTopSnackBar(context, l10n.replayTextCopied, isSuccess: true);
  }

  Future<void> _saveFile() async {
    final l10n = AppLocalizations.of(context)!;
    final label = widget.data.connectionLabel;
    final text = SessionTranscriptService.bufferAsTranscript(_wholeTerminal(), connectionLabel: label);
    final name = SessionTranscriptService.suggestedFileNameFor(label, encrypt: false);
    try {
      final bytes = utf8.encode(text);
      final mobile = isMobilePlatform;
      final path = await FilePicker.platform.saveFile(
        dialogTitle: l10n.replaySaveFile,
        fileName: name,
        type: FileType.custom,
        allowedExtensions: const ['txt'],
        bytes: mobile ? bytes : null,
        initialDirectory: mobile ? null : await SessionTranscriptService.defaultTranscriptsDirPath(),
        lockParentWindow: true,
      );
      if (path == null) return; // cancelled
      if (!mobile) await File(path).writeAsBytes(bytes, flush: true);
      if (mounted) {
        showTopSnackBar(context, l10n.replaySavedTo(Redactable.freeText(path).display), isSuccess: true);
      }
    } catch (e) {
      if (mounted) showTopSnackBar(context, l10n.replayNotSaved, isError: true, details: '$e');
    }
  }

  // ── Building ────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    // The host and the address are masked by a plain function: rebuilt when
    // recording mode flips.
    ref.watch(recordingModeProvider);
    final size = MediaQuery.sizeOf(context);
    final phone = size.shortestSide < 600 || size.width < 720;
    final body = phone ? _phone(l10n) : _computer(l10n);
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.space): () => _playing ? _pause() : _play(),
        const SingleActivator(LogicalKeyboardKey.keyF, control: true): _openFind,
        const SingleActivator(LogicalKeyboardKey.keyF, meta: true): _openFind,
      },
      child: Focus(
        autofocus: true,
        child: Scaffold(backgroundColor: AppColors.background, body: body),
      ),
    );
  }

  void _openFind() {
    setState(() => _findOpen = true);
    _findFocus.requestFocus();
  }

  String get _host =>
      widget.data.connectionLabel.isEmpty ? '' : Redactable.host(widget.data.connectionLabel).display;

  String get _address =>
      widget.data.address.isEmpty ? '' : Redactable.address(widget.data.address).display;

  /// The host's name as the page's title, which a screen reader reads as
  /// what the page is ("Replay of web-01").
  Widget _hostTitle(AppLocalizations l10n, {required double fontSize}) => Semantics(
        container: true,
        header: true,
        label: _host.isEmpty ? l10n.replayTitleNoHost : l10n.replayTitle(_host),
        excludeSemantics: true,
        child: Text(
          _host.isEmpty ? l10n.replayTitleNoHost : _host,
          key: const ValueKey('replay-host'),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(fontSize: fontSize, fontWeight: FontWeight.w700, color: ZestTokens.textPrimary),
        ),
      );

  String _when(AppLocalizations l10n) =>
      DateFormat.MMMEd(l10n.localeName).add_Hm().formatPlain(widget.data.startedAt);

  String _lengthAndSize(AppLocalizations l10n) =>
      '${durationWords(l10n, widget.data.duration, seconds: true)} · ${formatByteSize(widget.data.size, l10n: l10n)}';

  Widget _computer(AppLocalizations l10n) {
    final canPop = Navigator.of(context).canPop();
    return Column(
      children: [
        Container(
          key: const ValueKey('replay-header'),
          height: 56,
          padding: const EdgeInsets.symmetric(horizontal: 16),
          decoration: BoxDecoration(border: Border(bottom: BorderSide(color: ZestTokens.borderSubtle))),
          child: Row(
            children: [
              if (canPop) ...[
                IconButton(
                  tooltip: MaterialLocalizations.of(context).backButtonTooltip,
                  icon: const Icon(LucideIcons.arrowLeft, size: 18),
                  onPressed: () => Navigator.of(context).maybePop(),
                ),
                const SizedBox(width: 4),
              ],
              _hostTitle(l10n, fontSize: 15),
              if (_address.isNotEmpty) ...[
                const SizedBox(width: 10),
                _Badge(_address),
              ],
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  '${l10n.replayRecordedAt(_when(l10n))} · ${_lengthAndSize(l10n)}',
                  key: const ValueKey('replay-facts'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12.5, color: ZestTokens.textTertiary),
                ),
              ),
              const SizedBox(width: 12),
              SizedBox(
                width: 260,
                child: ZestListSearchField(
                  key: const ValueKey('replay-find'),
                  controller: _find,
                  focusNode: _findFocus,
                  hintText: l10n.replayFindHint,
                  onChanged: _onFind,
                  onSubmitted: (_) => _stepMatch(1),
                ),
              ),
              if (_find.text.trim().isNotEmpty) _findSteps(l10n),
              const SizedBox(width: 8),
              _HeaderButton(
                key: const ValueKey('replay-copy-text'),
                icon: LucideIcons.copy,
                label: l10n.replayCopyText,
                onPressed: _frames.isEmpty ? null : _copyText,
              ),
              const SizedBox(width: 8),
              _HeaderButton(
                key: const ValueKey('replay-save-file'),
                icon: LucideIcons.download,
                label: l10n.replaySaveFile,
                onPressed: _frames.isEmpty ? null : _saveFile,
              ),
            ],
          ),
        ),
        Expanded(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(child: _terminalView()),
              Container(
                width: 300,
                decoration: BoxDecoration(
                  color: ZestTokens.surfacePanel,
                  border: Border(left: BorderSide(color: ZestTokens.borderSubtle)),
                ),
                child: _chapterList(l10n),
              ),
            ],
          ),
        ),
        _controls(l10n, phone: false),
      ],
    );
  }

  Widget _phone(AppLocalizations l10n) {
    final canPop = Navigator.of(context).canPop();
    // When, how long and how big first: on a narrow screen the address is
    // what the line's end cuts.
    final facts = [
      _when(l10n),
      _lengthAndSize(l10n),
      if (_address.isNotEmpty) _address,
    ].join(' · ');
    return SafeArea(
      child: Column(
        children: [
          Container(
            key: const ValueKey('replay-header'),
            padding: const EdgeInsets.fromLTRB(4, 6, 4, 6),
            decoration: BoxDecoration(border: Border(bottom: BorderSide(color: ZestTokens.borderSubtle))),
            child: Row(
              children: [
                if (canPop)
                  IconButton(
                    tooltip: MaterialLocalizations.of(context).backButtonTooltip,
                    icon: const Icon(LucideIcons.arrowLeft, size: 20),
                    onPressed: () => Navigator.of(context).maybePop(),
                  )
                else
                  const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _hostTitle(l10n, fontSize: 16),
                      const SizedBox(height: 2),
                      Text(
                        facts,
                        key: const ValueKey('replay-facts'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 12, color: ZestTokens.textTertiary),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  key: const ValueKey('replay-find-open'),
                  tooltip: l10n.replayFindHint,
                  icon: const Icon(LucideIcons.search, size: 20),
                  onPressed: _findOpen
                      ? () => setState(() {
                            _findOpen = false;
                            _find.clear();
                            _matches = const [];
                            _match = -1;
                            _clearHighlight();
                          })
                      : _openFind,
                ),
                IconButton(
                  key: const ValueKey('replay-copy-text'),
                  tooltip: l10n.replayCopyText,
                  icon: const Icon(LucideIcons.copy, size: 20),
                  onPressed: _frames.isEmpty ? null : _copyText,
                ),
                IconButton(
                  key: const ValueKey('replay-save-file'),
                  tooltip: l10n.replaySaveFile,
                  icon: const Icon(LucideIcons.download, size: 20),
                  onPressed: _frames.isEmpty ? null : _saveFile,
                ),
              ],
            ),
          ),
          if (_findOpen)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
              child: Row(
                children: [
                  Expanded(
                    child: ZestListSearchField(
                      key: const ValueKey('replay-find'),
                      controller: _find,
                      focusNode: _findFocus,
                      hintText: l10n.replayFindHint,
                      onChanged: _onFind,
                      onSubmitted: (_) => _stepMatch(1),
                    ),
                  ),
                  if (_find.text.trim().isNotEmpty) _findSteps(l10n),
                ],
              ),
            ),
          Expanded(child: _terminalView()),
          _controls(l10n, phone: true),
        ],
      ),
    );
  }

  /// "2 of 5" and the arrows to the previous and next match, or that there
  /// is none.
  Widget _findSteps(AppLocalizations l10n) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        const SizedBox(width: 8),
        Text(
          _matches.isEmpty ? l10n.terminalSearchNoResults : l10n.replayFindCount(_match + 1, _matches.length),
          key: const ValueKey('replay-find-count'),
          style: TextStyle(
            fontSize: 12,
            fontFamily: 'JetBrainsMono',
            color: _matches.isEmpty ? ZestTokens.statusCritical : ZestTokens.textTertiary,
          ),
        ),
        IconButton(
          key: const ValueKey('replay-find-previous'),
          tooltip: l10n.terminalSearchPreviousMatch,
          icon: const Icon(LucideIcons.chevronUp, size: 18),
          onPressed: _matches.isEmpty ? null : () => _stepMatch(-1),
        ),
        IconButton(
          key: const ValueKey('replay-find-next'),
          tooltip: l10n.terminalSearchNextMatch,
          icon: const Icon(LucideIcons.chevronDown, size: 18),
          onPressed: _matches.isEmpty ? null : () => _stepMatch(1),
        ),
      ],
    );
  }

  Widget _terminalView() {
    final theme = ref.watch(terminalThemeProvider);
    final style = ref.watch(terminalStyleProvider);
    return ColoredBox(
      color: theme.background,
      child: Listener(
        onPointerDown: _copyOnRelease.down,
        onPointerUp: (e) {
          // PuTTY-style copy on highlight: here it copies text out of a
          // recorded session, a mouse's selection alone.
          if (!_copyOnRelease.up(e)) return;
          copySelectionIfEnabled(ref, _terminal, _terminalController);
        },
        child: TerminalView(
          _terminal,
          key: ValueKey('replay-terminal-$_terminalGeneration'),
          controller: _terminalController,
          theme: theme,
          textStyle: style,
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
          readOnly: true,
          autofocus: false,
          cursorBlink: ref.watch(cursorBlinkProvider),
        ),
      ),
    );
  }

  Widget _chapterList(AppLocalizations l10n, {void Function(int)? onPicked}) {
    final current = _currentChapter;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: onPicked == null ? MainAxisSize.max : MainAxisSize.min,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
          child: Text(
            l10n.replayChapters.toUpperCase(),
            style: TextStyle(
              fontSize: 10.5,
              fontWeight: FontWeight.w600,
              letterSpacing: 1.2,
              color: ZestTokens.textTertiary,
            ),
          ),
        ),
        if (_chapters.isEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
            child: Text(
              l10n.replayChaptersNone,
              key: const ValueKey('replay-chapters-none'),
              style: TextStyle(fontSize: 12.5, height: 1.45, color: ZestTokens.textTertiary),
            ),
          )
        else
          Flexible(
            child: ListView.builder(
              key: const ValueKey('replay-chapters'),
              shrinkWrap: onPicked != null,
              padding: const EdgeInsets.fromLTRB(8, 0, 8, 12),
              itemCount: _chapters.length,
              itemBuilder: (context, i) => _ChapterRow(
                key: ValueKey('replay-chapter-$i'),
                chapter: _chapters[i],
                current: i == current,
                onTap: () {
                  if (onPicked != null) return onPicked(i);
                  _jumpTo(i);
                },
              ),
            ),
          ),
      ],
    );
  }

  Future<void> _openChapterSheet(AppLocalizations l10n) async {
    final picked = await showZestSheet<int>(
      context: context,
      child: ZestSheetFrame(
        child: _chapterList(l10n, onPicked: (i) => Navigator.of(context).pop(i)),
      ),
    );
    if (picked != null && mounted) _jumpTo(picked);
  }

  Widget _controls(AppLocalizations l10n, {required bool phone}) {
    final duration = widget.data.duration;
    final total = duration.inMilliseconds;
    final fraction = total == 0 ? (_written > 0 ? 1.0 : 0.0) : (_position.inMilliseconds / total).clamp(0.0, 1.0);
    final marks = [
      for (final c in _chapters) (total == 0 ? 0.0 : c.at.inMilliseconds / total, c.failed),
    ];
    final time = Text(
      '${_clockText(_position)} / ${_clockText(duration)}',
      key: const ValueKey('replay-time'),
      style: TextStyle(fontSize: 12, fontFamily: 'JetBrainsMono', color: ZestTokens.textTertiary),
    );
    final transport = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        _RoundIcon(
          key: const ValueKey('replay-previous-command'),
          icon: LucideIcons.skipBack,
          tooltip: l10n.replayPreviousCommand,
          onPressed: _frames.isEmpty ? null : _previousChapter,
        ),
        const SizedBox(width: 8),
        _PlayButton(
          playing: _playing,
          tooltip: _playing ? l10n.replayPause : l10n.replayPlay,
          onPressed: _frames.isEmpty ? null : (_playing ? _pause : _play),
        ),
        const SizedBox(width: 8),
        _RoundIcon(
          key: const ValueKey('replay-next-command'),
          icon: LucideIcons.skipForward,
          tooltip: l10n.replayNextCommand,
          onPressed: _chapters.any((c) => c.frame + 1 > _written) ? _nextChapter : null,
        ),
      ],
    );
    final speeds = Semantics(
      label: l10n.replayPlaybackSpeed,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final s in SessionReplayScreen.speeds) ...[
            if (s != SessionReplayScreen.speeds.first) SizedBox(width: phone ? 4 : 6),
            _Chip(
              key: ValueKey('replay-speed-$s'),
              label: '${s == s.roundToDouble() ? s.toInt() : s}x',
              selected: _speed == s,
              compact: phone,
              onTap: () => _setSpeed(s),
            ),
          ],
        ],
      ),
    );
    final skip = Tooltip(
      message: l10n.replaySkipPausesHint,
      child: _Chip(
        key: const ValueKey('replay-skip-pauses'),
        label: l10n.replaySkipPauses,
        selected: _skipPauses,
        compact: phone,
        onTap: () => setState(() => _skipPauses = !_skipPauses),
      ),
    );
    final timeline = _Timeline(
      key: const ValueKey('replay-timeline'),
      fraction: fraction,
      marks: marks,
      onSeek: _frames.isEmpty ? null : (f) => _seekTo(duration * f),
    );
    return Container(
      padding: EdgeInsets.fromLTRB(phone ? 12 : 18, 8, phone ? 12 : 18, phone ? 8 : 12),
      decoration: BoxDecoration(
        color: ZestTokens.surfacePanel,
        border: Border(top: BorderSide(color: ZestTokens.borderSubtle)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          timeline,
          const SizedBox(height: 6),
          if (phone) ...[
            // What does not fit at a large text size is drawn smaller, not
            // cut off.
            Row(children: [
              time,
              const SizedBox(width: 12),
              Expanded(
                child: Align(
                  alignment: Alignment.centerRight,
                  child: FittedBox(fit: BoxFit.scaleDown, child: skip),
                ),
              ),
            ]),
            const SizedBox(height: 8),
            Row(
              children: [
                _RoundIcon(
                  key: const ValueKey('replay-chapters-open'),
                  icon: LucideIcons.listOrdered,
                  tooltip: l10n.replayChapters,
                  badge: _chapters.isEmpty ? null : '${_chapters.length}',
                  onPressed: () => _openChapterSheet(l10n),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [transport, const SizedBox(width: 12), speeds],
                    ),
                  ),
                ),
              ],
            ),
          ] else
            Row(
              children: [
                Expanded(child: Align(alignment: Alignment.centerLeft, child: time)),
                transport,
                Expanded(
                  child: Align(
                    alignment: Alignment.centerRight,
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Row(mainAxisSize: MainAxisSize.min, children: [speeds, const SizedBox(width: 10), skip]),
                    ),
                  ),
                ),
              ],
            ),
        ],
      ),
    );
  }

  static String _clockText(Duration d) {
    final m = d.inMinutes.remainder(60).toString().padLeft(2, '0');
    final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    return d.inHours > 0 ? '${d.inHours}:$m:$s' : '$m:$s';
  }
}

// ── Pieces ──────────────────────────────────────────────────────────────

class _Badge extends StatelessWidget {
  const _Badge(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Container(
        key: const ValueKey('replay-address'),
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
        decoration: BoxDecoration(color: ZestTokens.surfaceChip, borderRadius: BorderRadius.circular(5)),
        child: Text(
          text,
          maxLines: 1,
          style: TextStyle(fontSize: 11, fontFamily: 'JetBrainsMono', color: ZestTokens.textSecondary),
        ),
      );
}

class _HeaderButton extends StatelessWidget {
  const _HeaderButton({super.key, required this.icon, required this.label, required this.onPressed});

  final IconData icon;
  final String label;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => ZestButton(label: label, icon: icon, onPressed: onPressed);
}

class _RoundIcon extends StatelessWidget {
  const _RoundIcon({super.key, required this.icon, required this.tooltip, required this.onPressed, this.badge});

  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;
  final String? badge;

  @override
  Widget build(BuildContext context) {
    final button = IconButton(
      tooltip: tooltip,
      onPressed: onPressed,
      icon: Icon(icon, size: 16),
      style: IconButton.styleFrom(
        foregroundColor: ZestTokens.textPrimary,
        minimumSize: const Size(36, 36),
        fixedSize: const Size(36, 36),
        padding: EdgeInsets.zero,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(8),
          side: BorderSide(color: ZestTokens.border),
        ),
      ),
    );
    if (badge == null) return button;
    return Stack(
      clipBehavior: Clip.none,
      children: [
        button,
        Positioned(
          right: -4,
          top: -4,
          child: IgnorePointer(
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
              decoration: BoxDecoration(color: ZestTokens.surfaceChipStrong, borderRadius: BorderRadius.circular(8)),
              child: Text(badge!, style: TextStyle(fontSize: 10, fontWeight: FontWeight.w600, color: ZestTokens.textPrimary)),
            ),
          ),
        ),
      ],
    );
  }
}

class _PlayButton extends StatelessWidget {
  const _PlayButton({required this.playing, required this.tooltip, required this.onPressed});

  final bool playing;
  final String tooltip;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => Tooltip(
        message: tooltip,
        child: Material(
          key: const ValueKey('replay-play'),
          color: onPressed == null ? ZestTokens.disabledFill : ZestTokens.brand,
          borderRadius: BorderRadius.circular(8),
          child: InkWell(
            borderRadius: BorderRadius.circular(8),
            onTap: onPressed,
            child: SizedBox(
              width: 48,
              height: 36,
              child: Icon(
                playing ? LucideIcons.pause : LucideIcons.play,
                size: 17,
                color: onPressed == null ? ZestTokens.disabledInk : ZestTokens.onBrand,
              ),
            ),
          ),
        ),
      );
}

class _Chip extends StatelessWidget {
  const _Chip({super.key, required this.label, required this.selected, required this.onTap, this.compact = false});

  final String label;
  final bool selected;
  final VoidCallback onTap;
  final bool compact;

  @override
  Widget build(BuildContext context) => Semantics(
        selected: selected,
        button: true,
        child: Material(
          color: selected ? ZestTokens.brandFill : ZestTokens.surfaceChip,
          shape: StadiumBorder(side: BorderSide(color: selected ? ZestTokens.brandBorder : ZestTokens.borderSubtle)),
          child: InkWell(
            customBorder: const StadiumBorder(),
            onTap: onTap,
            child: Container(
              height: compact ? 30 : 28,
              padding: EdgeInsets.symmetric(horizontal: compact ? 8 : 11),
              alignment: Alignment.center,
              child: Text(
                label,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: selected ? ZestTokens.brandInk : ZestTokens.textSecondary,
                ),
              ),
            ),
          ),
        ),
      );
}

class _ChapterRow extends StatelessWidget {
  const _ChapterRow({super.key, required this.chapter, required this.current, required this.onTap});

  final ReplayChapter chapter;
  final bool current;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final m = chapter.at.inMinutes.toString().padLeft(2, '0');
    final s = chapter.at.inSeconds.remainder(60).toString().padLeft(2, '0');
    final why = !chapter.failed
        ? null
        : chapter.exitCode != null
            ? l10n.replayChapterExitCode(chapter.exitCode!)
            : chapter.errorLine;
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Material(
        color: current ? ZestTokens.brandFill : Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(8),
          side: BorderSide(color: current ? ZestTokens.brandBorder : Colors.transparent),
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(8),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  width: 44,
                  child: Padding(
                    padding: const EdgeInsets.only(top: 1),
                    child: Text('$m:$s',
                        style: TextStyle(fontSize: 12, fontFamily: 'JetBrainsMono', color: ZestTokens.textTertiary)),
                  ),
                ),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        chapter.command,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 12.5, fontFamily: 'JetBrainsMono', color: ZestTokens.textPrimary),
                      ),
                      if (why != null) ...[
                        const SizedBox(height: 3),
                        Row(
                          key: const ValueKey('replay-chapter-failed'),
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Padding(
                              padding: const EdgeInsets.only(top: 1),
                              child: Icon(LucideIcons.alertCircle, size: 12, color: ZestTokens.statusCritical),
                            ),
                            const SizedBox(width: 5),
                            Expanded(
                              child: Text(
                                why,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(fontSize: 12, color: ZestTokens.statusCritical),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The recording's length as a bar: how far it has played, a tick where each
/// command was typed (red for one that looks like it failed), and a knob. A
/// tap or a drag goes there.
class _Timeline extends StatelessWidget {
  const _Timeline({
    super.key,
    required this.fraction,
    required this.marks,
    required this.onSeek,
  });

  final double fraction;
  final List<(double, bool)> marks;
  final void Function(double fraction)? onSeek;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, constraints) {
      final width = constraints.maxWidth;
      void seek(Offset local) => onSeek?.call((local.dx / width).clamp(0.0, 1.0));
      return Semantics(
        slider: true,
        value: '${(fraction * 100).round()}%',
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapDown: onSeek == null ? null : (d) => seek(d.localPosition),
          onHorizontalDragUpdate: onSeek == null ? null : (d) => seek(d.localPosition),
          child: SizedBox(
            height: 28,
            width: width,
            child: CustomPaint(
              painter: _TimelinePainter(
                fraction: fraction,
                marks: marks,
                track: ZestTokens.surfaceChip,
                done: ZestTokens.brand,
                tick: ZestTokens.textTertiary,
                failed: ZestTokens.statusCritical,
              ),
            ),
          ),
        ),
      );
    });
  }
}

class _TimelinePainter extends CustomPainter {
  _TimelinePainter({
    required this.fraction,
    required this.marks,
    required this.track,
    required this.done,
    required this.tick,
    required this.failed,
  });

  final double fraction;
  final List<(double, bool)> marks;
  final Color track, done, tick, failed;

  @override
  void paint(Canvas canvas, Size size) {
    final mid = size.height / 2;
    final bar = RRect.fromLTRBR(0, mid - 2, size.width, mid + 2, const Radius.circular(2));
    canvas.drawRRect(bar, Paint()..color = track);
    canvas.drawRRect(
      RRect.fromLTRBR(0, mid - 2, size.width * fraction, mid + 2, const Radius.circular(2)),
      Paint()..color = done,
    );
    // The failed ones drawn last, over a plain one at the same place.
    for (final failedPass in [false, true]) {
      for (final (at, isFailed) in marks) {
        if (isFailed != failedPass) continue;
        final x = (size.width * at).clamp(1.0, size.width - 1);
        canvas.drawRect(
          Rect.fromLTWH(x - 1, mid - 8, 2, 16),
          Paint()..color = isFailed ? failed : tick,
        );
      }
    }
    canvas.drawCircle(Offset(size.width * fraction, mid), 7, Paint()..color = done);
  }

  @override
  bool shouldRepaint(_TimelinePainter old) =>
      old.fraction != fraction || old.marks != marks || old.done != done || old.track != track;
}
