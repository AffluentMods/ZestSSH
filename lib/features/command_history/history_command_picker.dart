import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';

import '../../database/database.dart' show CommandHistoryEntry;
import '../../l10n/generated/app_localizations.dart';
import '../../l10n/time_ago.dart';
import '../../models/redactable.dart';
import '../../providers/command_history_providers.dart';
import '../../providers/settings_providers.dart' show recordingModeProvider;
import '../../theme/zest_tokens.dart';
import '../../ui/widgets/redacted_text.dart';
import '../../ui/widgets/zest_dialog.dart';

/// The commands of the person's history to choose from: each command once
/// per host it ran on, newest first, at most [limit] of them.
List<CommandHistoryEntry> historyCommandChoices(List<CommandHistoryEntry> entries, {int limit = 200}) {
  final sorted = [...entries]..sort((a, b) => b.createdAt.compareTo(a.createdAt));
  final seen = <String>{};
  final out = <CommandHistoryEntry>[];
  for (final e in sorted) {
    final command = e.command.trim();
    if (command.isEmpty) continue;
    if (!seen.add('${e.connectionId ?? ''}\n$command')) continue;
    out.add(e);
    if (out.length == limit) break;
  }
  return out;
}

/// Asks which commands of the history on this device to take, ticked one by
/// one; null when the person backs out. What comes back is in the order they
/// were ticked (a workflow runs its steps in that order).
///
/// The history is the device's own (Command history); nothing is read from
/// anywhere else. While the screen is recorded the commands are not shown,
/// as the History page offers nothing that carries a command out then.
Future<List<CommandHistoryEntry>?> pickHistoryCommands(
  BuildContext context, {
  required String title,
  required String body,
  required String Function(int count) actionLabel,
}) =>
    showZestModal<List<CommandHistoryEntry>>(
      context: context,
      size: ZestModalSize.large,
      child: _HistoryPicker(title: title, body: body, actionLabel: actionLabel),
    );

class _HistoryPicker extends ConsumerStatefulWidget {
  const _HistoryPicker({required this.title, required this.body, required this.actionLabel});

  final String title;
  final String body;
  final String Function(int count) actionLabel;

  @override
  ConsumerState<_HistoryPicker> createState() => _HistoryPickerState();
}

class _HistoryPickerState extends ConsumerState<_HistoryPicker> {
  /// The ids ticked, in the order they were.
  final List<String> _ticked = [];

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final recording = ref.watch(recordingModeProvider);
    final keeping = ref.watch(commandHistoryEnabledProvider);
    final loaded = ref.watch(recentCommandHistoryProvider);
    final choices = recording ? const <CommandHistoryEntry>[] : historyCommandChoices(loaded.valueOrNull ?? const []);
    final byId = {for (final e in choices) e.id: e};
    final picked = [for (final id in _ticked) ?byId[id]];

    final Widget content;
    if (recording) {
      content = _Note(l10n.cmdhOffWhileRecording);
    } else if (loaded.isLoading && !loaded.hasValue) {
      content = const Padding(
        padding: EdgeInsets.symmetric(vertical: 32),
        child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
      );
    } else if (choices.isEmpty) {
      content = _Note(keeping ? l10n.histPickNone : l10n.histPickNoneOff, key: const ValueKey('history-pick-none'));
    } else {
      content = ListView.separated(
        key: const ValueKey('history-pick-list'),
        shrinkWrap: true,
        itemCount: choices.length,
        separatorBuilder: (_, _) => const SizedBox(height: 4),
        itemBuilder: (context, i) {
          final e = choices[i];
          final on = _ticked.contains(e.id);
          return _ChoiceRow(
            entry: e,
            ticked: on,
            noHost: l10n.histPickNoHost,
            when: timeAgoWords(l10n, e.createdAt),
            onChanged: (v) => setState(() {
              _ticked.remove(e.id);
              if (v) _ticked.add(e.id);
            }),
          );
        },
      );
    }

    return ZestDialogShell(
      size: ZestModalSize.large,
      tone: ZestDialogTone.neutral,
      icon: LucideIcons.history,
      title: widget.title,
      subtitle: widget.body,
      bodyScrolls: false,
      body: content,
      primaryKey: const ValueKey('history-pick-take'),
      primaryAction: (
        label: widget.actionLabel(picked.length),
        icon: LucideIcons.check,
        onPressed: picked.isEmpty ? null : () => Navigator.of(context).pop(picked),
      ),
      secondaryAction: (label: l10n.cancel, onPressed: () => Navigator.of(context).pop()),
    );
  }
}

class _Note extends StatelessWidget {
  const _Note(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 20),
        child: Text(text, style: TextStyle(fontSize: 13, height: 1.5, color: ZestTokens.textSecondary)),
      );
}

/// One command to tick: the command, where it ran and when.
class _ChoiceRow extends StatelessWidget {
  const _ChoiceRow({
    required this.entry,
    required this.ticked,
    required this.noHost,
    required this.when,
    required this.onChanged,
  });

  final CommandHistoryEntry entry;
  final bool ticked;
  final String noHost;
  final String when;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final host = entry.hostLabel;
    return Semantics(
      checked: ticked,
      child: InkWell(
        key: ValueKey('history-pick-${entry.id}'),
        borderRadius: BorderRadius.circular(8),
        onTap: () => onChanged(!ticked),
        child: Container(
          padding: const EdgeInsets.fromLTRB(4, 4, 12, 4),
          decoration: BoxDecoration(
            color: ticked ? ZestTokens.textPrimary.withValues(alpha: 0.04) : Colors.transparent,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: ZestTokens.borderSubtle),
          ),
          child: Row(
            children: [
              SizedBox(
                width: 32,
                height: 32,
                child: Checkbox(
                  value: ticked,
                  activeColor: ZestTokens.brand,
                  checkColor: ZestTokens.onBrand,
                  side: BorderSide(color: ZestTokens.borderStrong),
                  onChanged: (v) => onChanged(v ?? false),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  entry.command.trim(),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontFamily: 'JetBrainsMono', fontSize: 12.5, color: ZestTokens.textPrimary),
                ),
              ),
              const SizedBox(width: 12),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 140),
                child: host == null || host.isEmpty
                    ? Text(noHost,
                        maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12, color: ZestTokens.textTertiary))
                    : RedactedText(Redactable.host(host),
                        maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12, color: ZestTokens.textSecondary)),
              ),
              const SizedBox(width: 10),
              Text(when, style: TextStyle(fontSize: 11.5, color: ZestTokens.textTertiary)),
            ],
          ),
        ),
      ),
    );
  }
}
