import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:lucide_icons/lucide_icons.dart';
import 'package:zestssh/features/scripting/script_record.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/l10n/time_ago.dart';
import 'package:zestssh/theme/app_colors.dart';
import 'package:zestssh/ui/widgets/top_snackbar.dart';
import 'package:zestssh/ui/widgets/zest_dialog.dart';
import 'package:zestssh/utils/hidden_characters.dart';

/// A script's run as the person watches it (5.0, step 3): how long it has run and how many steps
/// it has taken, what it printed, and Stop; then how it ended. A dialog on a computer, a sheet on a
/// phone (showZestModal). Its look may change with the Scripts page's approved mockup.

/// The most lines of output the panel keeps (the earliest are let go of, and counted).
const kScriptPanelLines = 1000;

/// What the panel lays out of the output it keeps: its last lines, [kScriptPanelLinesShown] of
/// them and [kScriptPanelShown] characters at most, each line cut at [kScriptPanelLineShown]. The
/// text is laid out again whenever a line comes, which takes as long as the text is long (over a
/// second for one line of 250,000 characters): what is drawn is bounded, so a script that prints a
/// lot never keeps its own Stop button from answering. Copy gives all that is kept.
const kScriptPanelLinesShown = 200;
const kScriptPanelShown = 16000;
const kScriptPanelLineShown = 2000;

/// What the panel draws of [lines] (the last of them, within the limits above): the lines as they
/// are shown, each over [kScriptPanelLineShown] cut with [cut] saying how many characters more it
/// had, and how many lines before them are not drawn.
({List<String> lines, int before}) scriptPanelShown(List<String> lines, String Function(int more) cut) {
  final shown = <String>[];
  var room = kScriptPanelShown;
  var i = lines.length;
  while (i > 0 && shown.length < kScriptPanelLinesShown) {
    final line = lines[i - 1];
    final length = line.length > kScriptPanelLineShown ? kScriptPanelLineShown : line.length;
    // (The newest line is always drawn.)
    if (shown.isNotEmpty && length > room) break;
    room -= length;
    // Each line as it would show: what reorders or hides text written as its code.
    shown.add(line.length > kScriptPanelLineShown
        ? '${visibleCommand(line.substring(0, kScriptPanelLineShown), keepLines: true)} ${cut(line.length - kScriptPanelLineShown)}'
        : visibleCommand(line, keepLines: true));
    i--;
  }
  return (lines: shown.reversed.toList(), before: i);
}

/// What the panel shows, as the run goes ([startScript] fills it).
class ScriptRunPanelController extends ChangeNotifier {
  ScriptRunPanelController({required this.name, DateTime Function()? clock}) : _clock = clock ?? DateTime.now;

  /// The script's name.
  final String name;
  final DateTime Function() _clock;

  /// What it printed, the last [kScriptPanelLines] lines, and how many before them were let go of.
  final lines = <String>[];
  var linesCut = 0;

  ScriptRunRecord? _record;
  void Function()? _stop;
  Timer? _tick;
  var _closed = false;

  /// Stop was asked for, and the run has not ended yet.
  var stopping = false;

  /// How it ended (ScriptRunRecord.endedAs), once it has; and the script's error, where it threw.
  String? endedAs;
  String? error;
  DateTime? _ended;

  bool get running => _record != null && endedAs == null;

  /// How long it has run, or ran.
  Duration get elapsed {
    final r = _record;
    if (r == null) return Duration.zero;
    return (_ended ?? _clock()).difference(r.started);
  }

  /// How many calls it has made so far.
  int get steps => (_record?.calls.length ?? 0) + (_record?.unlisted ?? 0);

  void _changed() {
    if (!_closed) notifyListeners();
  }

  /// A line it printed.
  void add(String line) {
    lines.add(line);
    if (lines.length > kScriptPanelLines) {
      lines.removeAt(0);
      linesCut++;
    }
    _changed();
  }

  /// The run itself started (the plan said Run): [record] fills as it goes, [stop] stops it.
  void start(ScriptRunRecord record, void Function() stop) {
    _record = record;
    _stop = stop;
    _tick = Timer.periodic(const Duration(seconds: 1), (_) => _changed());
    _changed();
  }

  /// Stop, from the panel.
  void stop() {
    if (!running || stopping) return;
    stopping = true;
    _stop?.call();
    _changed();
  }

  /// The run is over, as [record] says.
  void end(ScriptRunRecord record) {
    _record ??= record;
    endedAs = record.endedAs ?? 'error';
    error = record.error;
    _ended = record.ended ?? _clock();
    stopping = false;
    _tick?.cancel();
    _changed();
  }

  @override
  void dispose() {
    _closed = true;
    _tick?.cancel();
    super.dispose();
  }
}

/// Shows [panel] until the person closes it. While its run goes, closing it (its close button,
/// Esc, a phone's back) asks first: Stop the script (it ends, its record says stopped, and the
/// panel closes) or Keep watching (the panel stays). No run goes on unseen with no way back to it.
/// A click beside it, or a phone's sheet pulled down, closes nothing.
Future<void> showScriptRunPanel(BuildContext context, ScriptRunPanelController panel) => showZestModal<void>(
      context: context,
      size: ZestModalSize.large,
      barrierDismissible: false,
      child: ScriptRunPanel(panel),
    );

/// The words for how a run ended.
String scriptEndedWords(AppLocalizations l10n, String endedAs) => switch (endedAs) {
      'ok' => l10n.scriptEndedOk,
      'stopped' => l10n.scriptEndedStopped,
      'timeout' => l10n.scriptEndedTimeout,
      'locked' => l10n.scriptEndedLocked,
      _ => l10n.scriptEndedError,
    };

class ScriptRunPanel extends StatefulWidget {
  const ScriptRunPanel(this.panel, {super.key});

  final ScriptRunPanelController panel;

  @override
  State<ScriptRunPanel> createState() => _ScriptRunPanelState();
}

class _ScriptRunPanelState extends State<ScriptRunPanel> {
  final _scroll = ScrollController();
  var _asking = false;

  /// All the output the panel keeps, as the script printed it, to the clipboard (what is drawn is
  /// its end, with long lines cut).
  Future<void> _copy() async {
    final p = widget.panel;
    final l10n = AppLocalizations.of(context)!;
    await Clipboard.setData(ClipboardData(text: [
      if (p.linesCut > 0) l10n.scriptRunOutputCut(p.linesCut),
      ...p.lines,
    ].join('\n')));
    if (mounted) showTopSnackBar(context, l10n.mcpCopied, isSuccess: true);
  }

  /// Closing while the run goes: Stop the script, or Keep watching. Asked in the panel's place
  /// (no dialog over a dialog); a run that ends meanwhile is over either way, and Keep watching
  /// shows how it ended.
  Future<void> _askToClose() async {
    final p = widget.panel;
    if (_asking || !p.running) return;
    _asking = true;
    final l10n = AppLocalizations.of(context)!;
    final stop = await ZestConfirmDialog.show(
      context,
      tone: ZestDialogTone.neutral,
      icon: LucideIcons.fileCode,
      title: l10n.scriptRunCloseTitle,
      body: l10n.scriptRunCloseBody,
      confirmLabel: l10n.scriptRunStop,
      cancelLabel: l10n.scriptRunKeepWatching,
      autofocusConfirm: false,
    );
    _asking = false;
    if (stop != true || !mounted) return;
    p.stop();
    Navigator.of(context).pop();
  }

  @override
  void initState() {
    super.initState();
    widget.panel.addListener(_follow);
  }

  @override
  void dispose() {
    widget.panel.removeListener(_follow);
    _scroll.dispose();
    super.dispose();
  }

  /// Keeps the newest output in sight, where the person has not scrolled up.
  void _follow() {
    if (!_scroll.hasClients) return;
    final atEnd = _scroll.position.pixels >= _scroll.position.maxScrollExtent - 24;
    if (!atEnd) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) _scroll.jumpTo(_scroll.position.maxScrollExtent);
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return ListenableBuilder(
      listenable: widget.panel,
      builder: (context, _) {
        final p = widget.panel;
        final note = TextStyle(fontFamily: 'GeistSans', fontSize: 12.5, height: 1.4, color: AppColors.v3TextSecondary);
        final label = TextStyle(fontFamily: 'GeistSans', fontSize: 12, fontWeight: FontWeight.w600, color: AppColors.v3TextSecondary);
        final code = TextStyle(fontFamily: 'JetBrainsMono', fontSize: 12.5, height: 1.45, color: AppColors.v3TextPrimary);
        final time = durationWords(l10n, p.elapsed, seconds: true);
        final status = p.running
            ? (p.stopping ? l10n.scriptRunStopping : l10n.scriptRunGoing(time, p.steps))
            : l10n.scriptRunEnded(scriptEndedWords(l10n, p.endedAs ?? 'error'), time);
        final ended = p.endedAs;
        final tone = switch (ended) {
          null => ZestDialogTone.neutral,
          'ok' => ZestDialogTone.success,
          _ => ZestDialogTone.warning,
        };
        final error = p.error;
        // The end of the output, bounded: laid out again at every line that comes.
        final shown = scriptPanelShown(p.lines, l10n.scriptRunLineCut);
        final before = p.linesCut + shown.before;
        // While the run goes, closing asks first ([_askToClose]).
        return PopScope(
          canPop: !p.running,
          // (Asked once the route is done with its own handlers: the question takes the panel's
          // place, which takes this one out of the list the route is going through.)
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop) scheduleMicrotask(_askToClose);
          },
          // Focus in the panel, from its start and again after the question: Esc reaches the
          // modal's own key, under the route's scope, which the scope itself never passes it to.
          child: Focus(
            autofocus: true,
            child: ZestDialogShell(
          size: ZestModalSize.large,
          tone: tone,
          icon: LucideIcons.fileCode,
          title: p.name,
          onClose: () => Navigator.of(context).maybePop(),
          body: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              // A run that did not end well says so in the dialog's one amber sentence.
              if (ended != null && ended != 'ok')
                ZestCallout(status, key: const ValueKey('script-run-status'))
              else
                Text(status, key: const ValueKey('script-run-status'), style: note),
              if (error != null) ...[
                const SizedBox(height: 10),
                Text(l10n.scriptRunErrorNote, style: note),
                const SizedBox(height: 4),
                // The script's own words, in a box of their own: not the app's.
                Container(
                  key: const ValueKey('script-run-error'),
                  width: double.infinity,
                  padding: const EdgeInsets.fromLTRB(10, 6, 10, 6),
                  decoration: BoxDecoration(
                    color: AppColors.v3Background,
                    borderRadius: BorderRadius.circular(6),
                    border: Border(left: BorderSide(color: AppColors.v3BorderSubtle, width: 3)),
                  ),
                  child: Text(commandForQuestion(error, max: 400), style: code),
                ),
              ],
              const SizedBox(height: 12),
              Text(l10n.scriptRunOutput, style: label),
              const SizedBox(height: 4),
              Container(
                key: const ValueKey('script-run-output'),
                width: double.infinity,
                constraints: const BoxConstraints(minHeight: 80, maxHeight: 320),
                decoration: BoxDecoration(
                  color: AppColors.v3Background,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: AppColors.v3BorderSubtle),
                ),
                child: p.lines.isEmpty
                    ? Padding(
                        padding: const EdgeInsets.all(10),
                        child: Text(l10n.scriptRunNoOutput, style: note),
                      )
                    : Scrollbar(
                        controller: _scroll,
                        thumbVisibility: true,
                        child: SingleChildScrollView(
                          controller: _scroll,
                          padding: const EdgeInsets.fromLTRB(10, 8, 14, 8),
                          child: SelectableText(
                            [
                              if (before > 0) l10n.scriptRunOutputCut(before),
                              ...shown.lines,
                            ].join('\n'),
                            style: code,
                          ),
                        ),
                      ),
              ),
            ],
          ),
          primaryAction: p.running
              ? (label: l10n.scriptRunStop, onPressed: p.stopping ? null : p.stop, icon: LucideIcons.square)
              : (label: l10n.close, onPressed: () => Navigator.of(context).maybePop(), icon: null),
          primaryDanger: p.running,
          // Everything it printed that the panel keeps, whole: what is drawn above is its end.
          tertiaryAction: p.lines.isEmpty ? null : (label: l10n.copy, onPressed: _copy),
          tertiaryKey: const ValueKey('script-run-copy'),
            ),
          ),
        );
      },
    );
  }
}
