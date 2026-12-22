import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:zestssh/database/database.dart' show ScheduledTask;
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/models/redactable.dart';
import 'package:zestssh/models/scheduled_task.dart';
import 'package:zestssh/models/workflow.dart' show Workflow;
import 'package:zestssh/providers/automation_provider.dart';
import 'package:zestssh/providers/connection_providers.dart';
import 'package:zestssh/providers/scheduled_task_providers.dart';
import 'package:zestssh/providers/workflow_provider.dart';
import 'package:zestssh/theme/app_colors.dart';
import 'package:zestssh/theme/zest_tokens.dart';
import 'package:zestssh/ui/screens/automation/scheduled_tasks_screen.dart';
import 'package:zestssh/ui/widgets/menu_dots_button.dart';
import 'package:zestssh/ui/widgets/redacted_text.dart';
import 'package:zestssh/ui/widgets/zest_button.dart';
import 'package:zestssh/ui/widgets/zest_pressable.dart' show minTapTarget;
import 'package:zestssh/ui/widgets/zest_switch.dart';

/// The line above a computer's scheduled tasks: when they run.
class SchedulesBanner extends StatelessWidget {
  const SchedulesBanner({super.key, required this.text});

  final String text;

  @override
  Widget build(BuildContext context) => Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
        decoration: BoxDecoration(
          color: ZestTokens.surfaceRaisedAlt,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: ZestTokens.borderSubtle),
        ),
        child: Row(
          children: [
            ExcludeSemantics(child: Icon(LucideIcons.clock, size: 16, color: ZestTokens.textTertiary)),
            const SizedBox(width: 10),
            Expanded(
              child: Text(text, style: TextStyle(fontSize: 13, height: 1.35, color: ZestTokens.textSecondary)),
            ),
          ],
        ),
      );
}

/// A computer's scheduled tasks, as the Schedules tab of Automation shows
/// them: a table of what each runs, when, on which host, its last run (how
/// long it took, or why it failed, with Details and Try again), its next
/// run, then Run now, its switch and a menu. A window too narrow for the
/// columns gets the phone's cards.
class SchedulesTable extends ConsumerWidget {
  const SchedulesTable({super.key, required this.tasks, this.demo = false});

  final List<ScheduledTask> tasks;

  /// Made-up tasks on the page before Squeezed is bought: nothing in them
  /// acts.
  final bool demo;

  /// The least width the columns are drawn at; a narrower window shows cards.
  static const double kLeastWidth = 820;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final computer = ScheduledTasksScreen.computerRunsThem;
    final banner = SchedulesBanner(text: computer ? l10n.schedTaskComputerBanner : l10n.schedTaskBackgroundBanner);
    return LayoutBuilder(builder: (context, c) {
      final scale = MediaQuery.textScalerOf(context).scale(1);
      if (c.maxWidth < kLeastWidth * scale.clamp(1, 1.4)) {
        return ListView(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
          children: [
            banner,
            const SizedBox(height: 12),
            for (final t in tasks)
              ScheduledTaskCard(
                task: t,
                demo: demo,
                onDelete: demo ? null : () => deleteScheduledTaskFromPage(context, ref, t),
              ),
          ],
        );
      }
      return SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(24, 16, 24, 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            banner,
            const SizedBox(height: 14),
            Container(
              clipBehavior: Clip.antiAlias,
              decoration: BoxDecoration(
                color: ZestTokens.surfaceRaisedAlt,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: ZestTokens.borderSubtle),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _HeadRow(showNext: computer),
                  for (final t in tasks) ...[
                    Divider(height: 1, thickness: 1, color: ZestTokens.borderSubtle),
                    _ScheduleRow(task: t, demo: demo, showNext: computer),
                  ],
                ],
              ),
            ),
          ],
        ),
      );
    });
  }
}

/// The widths of the columns, as flex: the same for the head and each row.
const _flexWhat = 30;
const _flexWhen = 14;
const _flexOn = 11;
const _flexLast = 18;
const _flexNext = 12;

/// The room the actions take: Run now (or Try again), the switch, the menu.
const double _actionsWidth = 236;

class _HeadRow extends StatelessWidget {
  const _HeadRow({required this.showNext});

  final bool showNext;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    Widget cap(String text, int flex) => Expanded(
          flex: flex,
          child: Text(
            text.toUpperCase(),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w600, letterSpacing: 1.1, color: ZestTokens.textTertiary),
          ),
        );
    return Container(
      constraints: const BoxConstraints(minHeight: 34),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 9),
      child: Row(
        children: [
          cap(l10n.schedColSchedule, _flexWhat),
          cap(l10n.schedColRuns, _flexWhen),
          cap(l10n.schedColOn, _flexOn),
          cap(l10n.schedColLastRun, _flexLast),
          if (showNext) cap(l10n.schedColNext, _flexNext),
          const SizedBox(width: _actionsWidth),
        ],
      ),
    );
  }
}

class _ScheduleRow extends ConsumerWidget {
  const _ScheduleRow({required this.task, required this.demo, required this.showNext});

  final ScheduledTask task;
  final bool demo;
  final bool showNext;

  IconData get _icon => switch (ScheduledTaskAction.fromKey(task.action)) {
        ScheduledTaskAction.execute => LucideIcons.terminal,
        ScheduledTaskAction.snippet => LucideIcons.code,
        ScheduledTaskAction.workflow => LucideIcons.play,
      };

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final workflows = ref.watch(automationWorkflowsProvider).valueOrNull ?? const <Workflow>[];
    final connections = ref.watch(connectionsWithDetailsProvider).valueOrNull ?? const [];
    final running = ref.watch(scheduledTasksRunningProvider).contains(task.id);
    final needsKey = !demo && !ref.watch(automationKeysProvider).any((k) => k.id == task.apiKeyId);
    final outcome = task.lastRunAt == null ? null : ScheduledRunOutcome.parse(task.lastResult);
    final failed = outcome != null && !outcome.ok;
    final off = !task.enabled;
    final action = ScheduledTaskAction.fromKey(task.action);
    final what = scheduledTaskWhat(l10n, task, workflows);
    final host = demo ? 'web-01' : scheduledTaskHost(l10n, ref, task, connections, workflows);

    final cellStyle = TextStyle(fontSize: 13, color: off ? ZestTokens.textTertiary : ZestTokens.textSecondary);
    final subStyle = TextStyle(fontSize: 12.5, color: ZestTokens.textTertiary);

    // ── What it runs ──
    final whatCell = Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 2),
          child: ExcludeSemantics(
            child: Icon(_icon, size: 16, color: off ? ZestTokens.textTertiary : AppColors.v3AccentInk),
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                task.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: off ? ZestTokens.textTertiary : ZestTokens.textPrimary,
                ),
              ),
              if (what.isNotEmpty) ...[
                const SizedBox(height: 2),
                // A command is masked while a screen is recorded: it can name a host or hold a secret.
                if (action == ScheduledTaskAction.execute)
                  RedactedText(
                    Redactable.command(what),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: subStyle.copyWith(fontFamily: 'JetBrainsMono', fontSize: 12),
                  )
                else
                  Text(what, maxLines: 1, overflow: TextOverflow.ellipsis, style: subStyle),
              ],
              if (needsKey) ...[
                const SizedBox(height: 4),
                Text(
                  l10n.schedTaskNeedsApiKey,
                  key: ValueKey('sched-needs-key-${task.id}'),
                  style: TextStyle(fontSize: 12, height: 1.35, color: AppColors.v3Error),
                ),
              ],
            ],
          ),
        ),
      ],
    );

    // ── Its host ──
    final onCell = Align(
      alignment: AlignmentDirectional.centerStart,
      child: Container(
        key: ValueKey('sched-host-${task.id}'),
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
        decoration: BoxDecoration(color: ZestTokens.surfaceChip, borderRadius: BorderRadius.circular(5)),
        child: Text(
          host,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(fontFamily: 'JetBrainsMono', fontSize: 11.5, color: ZestTokens.textSecondary),
        ),
      ),
    );

    // ── Its last run ──
    final Widget lastCell;
    if (outcome == null) {
      lastCell = Text(l10n.schedNotRunYet, key: ValueKey('sched-last-${task.id}'), style: subStyle.copyWith(fontSize: 13));
    } else {
      final when = scheduledRunWhen(l10n, task.lastRunAt!);
      lastCell = Column(
        key: ValueKey('sched-last-${task.id}'),
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              ExcludeSemantics(
                child: Icon(
                  failed ? LucideIcons.alertCircle : LucideIcons.checkCircle2,
                  size: 14,
                  color: failed ? AppColors.v3Error : AppColors.v3Success,
                ),
              ),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  failed ? l10n.schedFailedAt(when) : when,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: failed ? FontWeight.w600 : FontWeight.w400,
                    color: failed ? AppColors.v3Error : ZestTokens.textSecondary,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 2),
          if (failed)
            Wrap(
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 6,
              children: [
                // Masked while a screen is recorded: what a host said can name it.
                RedactedText(
                  Redactable.freeText(scheduledRunReasonLine(l10n, outcome)),
                  key: ValueKey('sched-reason-${task.id}'),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: subStyle,
                ),
                if (!demo)
                  TextButton(
                    key: ValueKey('sched-details-${task.id}'),
                    onPressed: () => showScheduledRunDetails(context, ref, task),
                    style: TextButton.styleFrom(
                      foregroundColor: AppColors.v3AccentInk,
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      minimumSize: Size(0, minTapTarget(context)),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      textStyle: const TextStyle(fontFamily: 'GeistSans', fontSize: 12, fontWeight: FontWeight.w600),
                    ),
                    child: Text(l10n.schedDetails),
                  ),
              ],
            )
          else if (outcome.took != null)
            Text(scheduledRunTook(l10n, outcome.took!), style: subStyle),
        ],
      );
    }

    // ── Its next run ──
    String nextText() {
      if (off) return l10n.schedNextOff;
      if (demo) return scheduledRunWhen(l10n, DateTime.now().add(const Duration(hours: 5)));
      final next = ref.read(computerTaskSchedulerProvider).nextDue(task);
      if (!next.isAfter(DateTime.now())) return l10n.schedWithinMinute;
      return scheduledRunWhen(l10n, next);
    }

    // ── Run now (Try again after a failure), the switch, the menu ──
    final runLabel = running ? l10n.schedRunning : (failed ? l10n.schedTryAgain : l10n.schedRunNow);
    final canRun = !demo && !off && !running;
    final runButton = Tooltip(
      message: off ? l10n.schedRunNowOff : l10n.schedRunNowNamed(task.name),
      waitDuration: const Duration(milliseconds: 500),
      child: ZestButton(
        key: ValueKey('sched-run-${task.id}'),
        label: runLabel,
        icon: failed ? LucideIcons.refreshCw : LucideIcons.play,
        isLoading: running,
        variant: ZestButtonVariant.secondary,
        onPressed: canRun ? () => runScheduledTaskFromPage(context, ref, task) : null,
      ),
    );
    final actions = SizedBox(
      width: _actionsWidth,
      child: Row(
        mainAxisAlignment: MainAxisAlignment.end,
        children: [
          Flexible(child: FittedBox(fit: BoxFit.scaleDown, child: runButton)),
          const SizedBox(width: 10),
          ZestSwitch(
            key: ValueKey('sched-task-on-${task.id}'),
            value: task.enabled,
            semanticLabel: task.name,
            onChanged: demo ? null : (on) => switchScheduledTaskFromPage(context, ref, task, on),
          ),
          const SizedBox(width: 6),
          SizedBox(
            width: 32,
            child: demo
                ? null
                : MenuDotsButton(
                    key: ValueKey('sched-more-${task.id}'),
                    tooltip: l10n.zestCommonMoreActions,
                    onOpen: (position) => _openMenu(context, ref, position),
                  ),
          ),
        ],
      ),
    );

    return Container(
      key: ValueKey('sched-row-${task.id}'),
      // (No red tint behind a failed row: the red of its words lost its
      // contrast on it in the light theme.)
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Expanded(flex: _flexWhat, child: Padding(padding: const EdgeInsetsDirectional.only(end: 12), child: whatCell)),
          Expanded(
            flex: _flexWhen,
            child: Padding(
              padding: const EdgeInsetsDirectional.only(end: 12),
              child: Text(
                describeSchedule(
                  context,
                  ScheduleType.fromKey(task.scheduleType),
                  intervalMinutes: task.intervalMinutes,
                  hour: task.hour,
                  minute: task.minute,
                  dayOfWeek: task.dayOfWeek,
                ),
                style: cellStyle,
              ),
            ),
          ),
          Expanded(flex: _flexOn, child: Padding(padding: const EdgeInsetsDirectional.only(end: 12), child: onCell)),
          Expanded(flex: _flexLast, child: Padding(padding: const EdgeInsetsDirectional.only(end: 12), child: lastCell)),
          if (showNext)
            Expanded(
              flex: _flexNext,
              child: Text(nextText(), key: ValueKey('sched-task-next-${task.id}'), style: cellStyle),
            ),
          actions,
        ],
      ),
    );
  }

  /// The row's menu: Delete, after asking.
  Future<void> _openMenu(BuildContext context, WidgetRef ref, RelativeRect position) async {
    final l10n = AppLocalizations.of(context)!;
    final picked = await showMenu<String>(
      context: context,
      position: position,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
      color: ZestTokens.surfaceElevated,
      items: [
        PopupMenuItem(
          key: ValueKey('sched-delete-${task.id}'),
          value: 'delete',
          child: Text(l10n.schedTaskDeleteNamed(task.name), style: TextStyle(color: ZestTokens.statusCritical)),
        ),
      ],
    );
    if (picked != 'delete' || !context.mounted) return;
    await deleteScheduledTaskFromPage(context, ref, task);
  }
}
