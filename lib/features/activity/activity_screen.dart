import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/activity/activity_log.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/models/redactable.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/theme/app_colors.dart';
import 'package:zestssh/ui/widgets/zest_dialog.dart';

/// The one activity log (5.0, step 5.7), newest first; none while ZestSSH is locked.
final activityLogProvider = StreamProvider<List<ActivityLogEntry>>((ref) {
  if (!ref.watch(dbReadyProvider)) return Stream.value(const []);
  return ref.watch(treeDatabaseProvider).activityLogDao.watchAll();
});

/// Who did it, in the person's words.
String activityActorWords(AppLocalizations l10n, String key) => switch (ActivityActor.fromKey(key)) {
      ActivityActor.person => l10n.activityWhoPerson,
      ActivityActor.script => l10n.activityWhoScript,
      ActivityActor.aiApp => l10n.activityWhoAiApp,
      ActivityActor.trigger => l10n.activityWhoTrigger,
      ActivityActor.schedule => l10n.activityWhoSchedule,
      ActivityActor.logonActions => l10n.activityWhoLogonActions,
      null => key,
    };

/// What kind of thing it was, in the person's words (automation history's, and the shared API's).
String activityKindWords(AppLocalizations l10n, ActivityKind kind) => switch (kind) {
      ActivityKind.command => l10n.automationHistoryActionExecute,
      ActivityKind.snippet => l10n.automationHistoryActionSnippet,
      ActivityKind.batch => l10n.automationHistoryActionBatch,
      ActivityKind.connect => l10n.commonConnect,
      ActivityKind.open => l10n.automationHistoryActionOpen,
      ActivityKind.workflow => l10n.automationHistoryActionWorkflow,
      ActivityKind.script => l10n.activityKindScript,
      ActivityKind.task => l10n.activityKindTask,
      ActivityKind.other => l10n.activityKindOther,
    };

String? activityApprovalWords(AppLocalizations l10n, String? key) => switch (key) {
      'asked' => l10n.activityApprovalAsked,
      'plan' => l10n.activityApprovalPlan,
      'unattended' => l10n.activityApprovalUnattended,
      'key' => l10n.activityApprovalKey,
      'none' => l10n.activityApprovalNone,
      _ => null,
    };

/// Everything done through the shared API on this device, on one screen (in place of automation's
/// history): what was searched for, who did it, what kind of thing it was and how it ended, as filters.
class ActivityScreen extends ConsumerStatefulWidget {
  const ActivityScreen({super.key, this.who});

  /// Who did it, to show first (an [ActivityActor]'s key: AI apps' settings open it with theirs).
  final String? who;

  @override
  ConsumerState<ActivityScreen> createState() => _ActivityScreenState();
}

class _ActivityScreenState extends ConsumerState<ActivityScreen> {
  String _search = '';
  late String? _who = ActivityActor.fromKey(widget.who ?? '')?.key;
  ActivityKind? _kind;
  String? _outcome;

  List<ActivityLogEntry> _filtered(List<ActivityLogEntry> all) {
    final q = _search.trim().toLowerCase();
    return [
      for (final e in all)
        if ((_who == null || e.actor == _who) &&
            (_kind == null || activityKind(e.action) == _kind) &&
            (_outcome == null || e.outcome == _outcome) &&
            (q.isEmpty || [e.detail ?? '', e.action, e.actorName ?? '', e.hostName ?? ''].join(' ').toLowerCase().contains(q)))
          e,
    ];
  }

  Future<void> _clear(AppLocalizations l10n) async {
    final sure = await ZestConfirmDialog.show(
      context,
      tone: ZestDialogTone.destructive,
      title: l10n.activityClearTitle,
      body: l10n.activityClearBody,
      confirmLabel: l10n.automationHistoryClearAllButton,
      cancelLabel: l10n.cancel,
    );
    if (sure == true) await ref.read(treeDatabaseProvider).activityLogDao.deleteAll();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final all = ref.watch(activityLogProvider).valueOrNull ?? const <ActivityLogEntry>[];
    final shown = _filtered(all);
    final loc = MaterialLocalizations.of(context);
    Widget chip(String label, bool on, VoidCallback tap, String key) => Padding(
          padding: const EdgeInsets.only(right: 6, bottom: 6),
          child: ChoiceChip(key: ValueKey(key), label: Text(label), selected: on, onSelected: (_) => tap()),
        );
    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.activityTitle),
        actions: [
          if (all.isNotEmpty)
            IconButton(
              key: const ValueKey('activity-clear'),
              tooltip: l10n.automationHistoryClearAllButton,
              icon: const Icon(LucideIcons.trash2),
              onPressed: () => _clear(l10n),
            ),
        ],
      ),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
            child: Semantics(label: l10n.activitySearchHint, child: TextField(
              key: const ValueKey('activity-search'),
              decoration: InputDecoration(hintText: l10n.activitySearchHint, prefixIcon: const Icon(LucideIcons.search, size: 18)),
              onChanged: (v) => setState(() => _search = v),
            )),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Wrap(children: [
              chip(l10n.automationHistoryFilterAll, _who == null, () => setState(() => _who = null), 'activity-who-all'),
              for (final a in ActivityActor.values)
                chip(activityActorWords(l10n, a.key), _who == a.key, () => setState(() => _who = a.key), 'activity-who-${a.key}'),
            ]),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Wrap(children: [
              chip(l10n.automationHistoryFilterAll, _kind == null, () => setState(() => _kind = null), 'activity-kind-all'),
              for (final k in ActivityKind.values)
                chip(activityKindWords(l10n, k), _kind == k, () => setState(() => _kind = k), 'activity-kind-${k.name}'),
            ]),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Wrap(children: [
              chip(l10n.automationHistoryFilterAll, _outcome == null, () => setState(() => _outcome = null), 'activity-outcome-all'),
              chip(l10n.automationHistoryStatusSuccess, _outcome == 'ok', () => setState(() => _outcome = 'ok'), 'activity-outcome-ok'),
              chip(l10n.automationHistoryStatusFailed, _outcome == 'failed', () => setState(() => _outcome = 'failed'), 'activity-outcome-failed'),
              chip(l10n.activityOutcomeRefused, _outcome == 'refused', () => setState(() => _outcome = 'refused'), 'activity-outcome-refused'),
            ]),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 2, 16, 4),
            child: Text(l10n.automationHistoryResultCount(shown.length, all.length),
                style: TextStyle(fontSize: 12, color: AppColors.v3TextSecondary)),
          ),
          Expanded(
            child: shown.isEmpty
                ? Center(child: Text(l10n.activityEmpty, key: const ValueKey('activity-empty')))
                : ListView.builder(
                    key: const ValueKey('activity-list'),
                    itemCount: shown.length,
                    itemBuilder: (context, i) {
                      final e = shown[i];
                      final when = '${loc.formatShortDate(e.at)} ${loc.formatTimeOfDay(TimeOfDay.fromDateTime(e.at))}';
                      final approval = activityApprovalWords(l10n, e.approval);
                      return ListTile(
                        key: ValueKey('activity-${e.id}'),
                        dense: true,
                        leading: Icon(
                          e.outcome == 'ok' ? LucideIcons.check : (e.outcome == 'refused' ? LucideIcons.ban : LucideIcons.x),
                          size: 16,
                          color: e.outcome == 'ok' ? AppColors.success : AppColors.v3TextSecondary,
                        ),
                        title: Text(e.detail ?? e.action, maxLines: 2, overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontFamily: 'JetBrainsMono', fontSize: 12.5)),
                        subtitle: Text([
                          when,
                          [activityActorWords(l10n, e.actor), ?e.actorName].join(': '),
                          if (e.hostName != null) Redactable.host(e.hostName!).display,
                          ?approval,
                          if (e.exitCode != null) l10n.zestAutoRunExitCode(e.exitCode!),
                        ].join('  ·  ')),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}
