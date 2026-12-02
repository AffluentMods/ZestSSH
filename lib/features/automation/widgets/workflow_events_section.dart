import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../l10n/generated/app_localizations.dart';
import '../../../models/workflow.dart';
import '../../../providers/core_providers.dart' show activeSpaceProvider;
import '../../../providers/purchase_providers.dart' show isProProvider;
import '../../../theme/zest_tokens.dart';
import '../../../ui/widgets/zest_button.dart';
import '../../../ui/widgets/zest_dialog.dart';
import '../../../ui/widgets/zest_section_header.dart';
import '../../../ui/widgets/zest_switch.dart';
import '../../orchards/spaces.dart' show OrchardSpace;
import '../../../providers/terminal_providers.dart' show noTerminalReason;
import 'step_targets_dialog.dart';

/// An event's name, as the workflow's editor and its lists say it.
String workflowEventLabel(AppLocalizations l10n, WorkflowEvent event) => switch (event) {
      WorkflowEvent.hostConnected => l10n.wfEventHostConnected,
      WorkflowEvent.sessionClosed => l10n.wfEventSessionClosed,
      WorkflowEvent.commandFailed => l10n.wfEventCommandFailed,
      WorkflowEvent.scheduledTaskFailed => l10n.wfEventScheduledTaskFailed,
      WorkflowEvent.backupOrSyncFailed => l10n.wfEventBackupOrSyncFailed,
      WorkflowEvent.monitorAlert => l10n.wfEventMonitorAlert,
    };

/// One line of what an event is: what this device must see for it.
String workflowEventMeaning(AppLocalizations l10n, WorkflowEvent event) => switch (event) {
      WorkflowEvent.hostConnected => l10n.wfEventHostConnectedHelp,
      WorkflowEvent.sessionClosed => l10n.wfEventSessionClosedHelp,
      WorkflowEvent.commandFailed => l10n.wfEventCommandFailedHelp,
      WorkflowEvent.scheduledTaskFailed => l10n.wfEventScheduledTaskFailedHelp,
      WorkflowEvent.backupOrSyncFailed => l10n.wfEventBackupOrSyncFailedHelp,
      WorkflowEvent.monitorAlert => l10n.wfEventMonitorAlertHelp,
    };

/// Asks whether [name] should stop starting by itself, and says how it is turned on again. True
/// for yes. What a workflow list's "Starts on events" mark does when pressed.
Future<bool> confirmTurnOffWorkflowEvents(BuildContext context, String name) async {
  final l10n = AppLocalizations.of(context)!;
  final yes = await ZestConfirmDialog.show(
    context,
    tone: ZestDialogTone.neutral,
    title: l10n.wfEventsTurnOffTitle(name),
    body: l10n.wfEventsTurnOffBody,
    confirmLabel: l10n.wfEventsTurnOffAction,
  );
  return yes == true;
}

/// Starts when: the events that start a workflow by itself (events as triggers), in its editor on a
/// computer and on a phone. One switch for each event, none on by default, with one line of what
/// the event is; under an event of a host, the hosts it is for (every host of the person's own
/// until some are chosen). It says the limit and the loop rule, that starting by itself is
/// Squeezed's, that a workflow set to run only by hand is not started, and that a team's space
/// starts none (events start the person's own workflows).
class WorkflowEventsSection extends ConsumerWidget {
  const WorkflowEventsSection({
    super.key,
    required this.triggers,
    required this.onChanged,
    required this.workflowOn,
  });

  /// The workflow's triggers as the form has them.
  final List<WorkflowEventTrigger> triggers;
  final ValueChanged<List<WorkflowEventTrigger>> onChanged;

  /// Whether the workflow runs other than by hand ([Workflow.enabled]): where it does not, events
  /// do not start it, and the section says so.
  final bool workflowOn;

  Future<void> _chooseHosts(BuildContext context, WorkflowEvent event) async {
    final l10n = AppLocalizations.of(context)!;
    final now = triggers.where((t) => t.event == event && t.enabled).firstOrNull;
    if (now == null) return;
    final picked = await showStepTargets(
      context,
      current: StepTargets(
        hosts: now.hostIds,
        groupId: now.groupIds.firstOrNull,
        all: now.hostIds.isEmpty && now.groupIds.isEmpty,
      ),
      title: l10n.wfEventScopeTitle,
      subtitle: workflowEventLabel(l10n, event),
      allHelp: l10n.wfEventScopeAllHelp,
      unavailable: noTerminalReason,
    );
    if (picked == null) return;
    onChanged(WorkflowEventTrigger.watching(
      triggers,
      event,
      hostIds: picked.all ? const [] : picked.hosts,
      groupIds: picked.all || picked.groupId == null ? const [] : [picked.groupId!],
    ));
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final inTeamSpace = ref.watch(activeSpaceProvider) is OrchardSpace;
    final anyOn = triggers.any((t) => t.enabled);
    // (Squeezed is asked only where an event is on: the note is for that case alone.)
    final squeezed = !anyOn || ref.watch(isProProvider);
    final quiet = TextStyle(fontSize: 12, height: 1.45, color: ZestTokens.textTertiary);
    Widget note(Key key, String text) => Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Text(text, key: key, style: TextStyle(fontSize: 12, height: 1.45, color: ZestTokens.textSecondary)),
        );
    return Column(
      key: const ValueKey('workflow-events'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ZestSectionHeader(label: l10n.wfEventsSection),
        const SizedBox(height: 8),
        if (inTeamSpace)
          // Events start the person's own workflows: nothing is offered here, and the triggers a
          // workflow has are kept as they are.
          Text(l10n.wfEventsTeamSpace, key: const ValueKey('workflow-events-team'), style: quiet)
        else ...[
          Text(l10n.wfEventsHelp(kWorkflowEventMaxPerHour), style: quiet),
          if (!squeezed) note(const ValueKey('workflow-events-squeezed'), l10n.wfEventsNeedSqueezed),
          if (!workflowOn && anyOn)
            note(const ValueKey('workflow-events-off'), l10n.wfEventsWorkflowOff),
          const SizedBox(height: 4),
          for (final event in WorkflowEvent.values) _row(context, ref, l10n, event),
        ],
      ],
    );
  }

  Widget _row(BuildContext context, WidgetRef ref, AppLocalizations l10n, WorkflowEvent event) {
    final on = WorkflowEventTrigger.startsOn(triggers, event);
    final label = workflowEventLabel(l10n, event);
    final trigger = triggers.where((t) => t.event == event && t.enabled).firstOrNull;
    void set(bool value) => onChanged(WorkflowEventTrigger.ticked(triggers, event, value));
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          MouseRegion(
            cursor: SystemMouseCursors.click,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => set(!on),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(label,
                            style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w500, color: ZestTokens.textPrimary)),
                        const SizedBox(height: 2),
                        Text(workflowEventMeaning(l10n, event),
                            style: TextStyle(fontSize: 12, height: 1.4, color: ZestTokens.textTertiary)),
                      ],
                    ),
                  ),
                  const SizedBox(width: 12),
                  ZestSwitch(
                    key: ValueKey('workflow-event-${event.key}'),
                    value: on,
                    semanticLabel: label,
                    onChanged: set,
                  ),
                ],
              ),
            ),
          ),
          // An event of a host: the hosts it is for.
          if (trigger != null && event.ofAHost)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Wrap(
                spacing: 8,
                runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(
                    l10n.wfEventScopeFor(_scopeWords(l10n, ref, trigger)),
                    key: ValueKey('workflow-event-scope-${event.key}'),
                    style: TextStyle(fontSize: 12, color: ZestTokens.textSecondary),
                  ),
                  ZestButton(
                    key: ValueKey('workflow-event-hosts-${event.key}'),
                    label: l10n.wfEventScopeChoose,
                    variant: ZestButtonVariant.ghost,
                    onPressed: () => _chooseHosts(context, event),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  /// What a trigger watches, in a few words: every host, a group, some hosts, or hosts and groups.
  String _scopeWords(AppLocalizations l10n, WidgetRef ref, WorkflowEventTrigger t) {
    if (t.hostIds.isEmpty && t.groupIds.isEmpty) return l10n.wfEventScopeAll;
    final parts = [
      if (t.hostIds.isNotEmpty) l10n.wfTargetHosts(t.hostIds.length),
      for (final g in t.groupIds) manyTargetsWords(l10n, ref, all: false, groupId: g) ?? l10n.wfTargetKindGroup,
    ];
    return parts.join(', ');
  }
}
