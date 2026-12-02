import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';

import '../../../l10n/generated/app_localizations.dart';
import '../../../models/workflow.dart';
import '../../../providers/core_providers.dart' show activeSpaceProvider;
import '../../../providers/workflow_provider.dart';
import '../../orchards/spaces.dart' show OrchardSpace;
import '../../../theme/zest_tokens.dart';
import '../../../ui/widgets/zest_status.dart';
import '../state/workflow_run_status.dart';
import 'package:zestssh/ui/widgets/zest_list_search_field.dart';
import '../workflow_templates.dart';
import 'workflow_events_section.dart' show confirmTurnOffWorkflowEvents;
import 'workflow_start_page.dart';

/// The left-hand workflow list of the 1.7 Automation master/detail. Each row
/// carries a last-run status pill (sourced from the session run summaries, with
/// a fallback to the persisted last-run time) so a failed run is visible
/// without opening the workflow.
class WorkflowListPane extends ConsumerStatefulWidget {
  const WorkflowListPane({
    super.key,
    required this.selectedId,
    required this.onSelect,
    required this.onCreate,
    this.onTemplate,
    this.onFromHistory,
    this.templateInUse,
  });

  /// Currently-open workflow id (or the new-workflow sentinel), for highlight.
  final String? selectedId;
  final ValueChanged<String> onSelect;

  /// Rebind the detail pane to a fresh new workflow. Drives the secondary
  /// "New workflow" affordances in this pane (the header button + the empty
  /// state) - the solid-orange PRIMARY create stays in the detail pane so this
  /// pane keeps to at most one primary action (it has none).
  final VoidCallback onCreate;

  /// Open a template in the editor (the empty page's cards); none, no cards.
  final ValueChanged<WorkflowTemplate>? onTemplate;

  /// Make a workflow from commands of the history (the empty page's).
  final VoidCallback? onFromHistory;

  /// The template open in the editor beside the list, outlined.
  final WorkflowTemplate? templateInUse;

  @override
  ConsumerState<WorkflowListPane> createState() => _WorkflowListPaneState();
}

class _WorkflowListPaneState extends ConsumerState<WorkflowListPane> {
  String _query = '';

  /// The list's mark on a workflow that starts on events: asks, then turns its events off.
  Future<void> _turnOffEvents(Workflow wf) async {
    if (!await confirmTurnOffWorkflowEvents(context, wf.name) || !mounted) return;
    await ref.read(workflowsProvider.notifier).turnOffEvents(wf.id);
  }

  @override
  Widget build(BuildContext context) {
    final workflows = ref.watch(workflowsProvider);
    // Events start the person's own workflows: a team's space shows no mark.
    final personal = ref.watch(activeSpaceProvider) is! OrchardSpace;
    final lastRuns = ref.watch(workflowLastRunProvider);

    final q = _query.trim().toLowerCase();
    final filtered = q.isEmpty
        ? workflows
        : workflows.where((w) => w.name.toLowerCase().contains(q)).toList();

    return Container(
      color: ZestTokens.surfaceBase,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // With no workflow yet the page is the templates, and there is
          // nothing to search.
          if (workflows.isNotEmpty) ...[
            _Header(
              query: _query,
              onQuery: (v) => setState(() => _query = v),
            ),
            Divider(height: 1, color: ZestTokens.border),
          ],
          Expanded(
            child: workflows.isEmpty && widget.onTemplate != null
                ? _templates(context)
                : filtered.isEmpty
                ? _emptyList(context)
                : ListView.builder(
                    padding: const EdgeInsets.fromLTRB(12, 12, 12, 16),
                    itemCount: filtered.length,
                    itemBuilder: (context, index) {
                      final wf = filtered[index];
                      return _WorkflowRow(
                        workflow: wf,
                        summary: lastRuns[wf.id],
                        selected: widget.selectedId == wf.id,
                        onTap: () => widget.onSelect(wf.id),
                        onTurnOffEvents:
                            personal && wf.onEvents.any((t) => t.enabled) ? () => _turnOffEvents(wf) : null,
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }

  /// The empty page beside the editor (a template, a new workflow or one
  /// from the history was chosen): the same page as before anything was,
  /// the template open beside it outlined.
  Widget _templates(BuildContext context) => WorkflowStartPage(
        onTemplate: widget.onTemplate!,
        onCreate: widget.onCreate,
        onFromHistory: widget.onFromHistory ?? () {},
        templateInUse: widget.templateInUse,
        editorOpen: true,
      );

  Widget _emptyList(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    // The detail pane on the right already shows a ready-to-fill new-workflow
    // form, but the list's tier-2 empty state still carries a SECONDARY create
    // affordance so the fill path is discoverable from this pane too (the solid
    // primary create stays on the right).
    // Scrolls where the pane is less tall than it (at a window's least
    // height it ran over its foot).
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // The empty state's look, as every page's (ZestEmptyState).
            Icon(
              LucideIcons.workflow,
              size: 48,
              color: ZestTokens.textSecondary.withValues(alpha: 0.35),
            ),
            const SizedBox(height: 16),
            Text(
              l10n.zestAutoListEmptyTitle,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w600,
                color: ZestTokens.textPrimary,
              ),
            ),
            const SizedBox(height: 8),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 360),
              child: Text(
                l10n.zestAutoListEmptyBody,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 13,
                  height: 1.5,
                  color: ZestTokens.textTertiary,
                ),
              ),
            ),
            // (No button here: New workflow is at the top of this list,
            // and a new workflow's form is open beside it.)
          ],
        ),
      ),
    );
  }
}

class _Header extends StatelessWidget {
  const _Header({
    required this.query,
    required this.onQuery,
  });

  final String query;
  final ValueChanged<String> onQuery;

  @override
  Widget build(BuildContext context) {
    // The search. (New workflow is the page head's.)
    //
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 12),
      child: _SearchField(query: query, onChanged: onQuery),
    );
  }
}

class _SearchField extends StatefulWidget {
  const _SearchField({required this.query, required this.onChanged});

  final String query;
  final ValueChanged<String> onChanged;

  @override
  State<_SearchField> createState() => _SearchFieldState();
}

class _SearchFieldState extends State<_SearchField> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.query,
  );
  final FocusNode _focus = FocusNode();

  @override
  void dispose() {
    _controller.dispose();
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // The one list-pane search field of the app: a single box with its
    // glyph inside, the text centred, the placeholder muted.
    return ZestListSearchField(
      controller: _controller,
      focusNode: _focus,
      hintText: MaterialLocalizations.of(context).searchFieldLabel,
      onChanged: widget.onChanged,
    );
  }
}

class _WorkflowRow extends StatefulWidget {
  const _WorkflowRow({
    required this.workflow,
    required this.summary,
    required this.selected,
    required this.onTap,
    this.onTurnOffEvents,
  });

  final Workflow workflow;
  final WorkflowRunSummary? summary;
  final bool selected;
  final VoidCallback onTap;

  /// Not null where the workflow starts by itself on events: what its mark does when pressed.
  final VoidCallback? onTurnOffEvents;

  @override
  State<_WorkflowRow> createState() => _WorkflowRowState();
}

class _WorkflowRowState extends State<_WorkflowRow> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final wf = widget.workflow;
    final selected = widget.selected;
    // The last-run state drives BOTH the left accent bar and the outcome text
    // colour, so a failed workflow reads as failed at a glance. Selection
    // changes the background/border but leaves the state bar its own colour -
    // a selected failed row still reads failed.
    final outcome = resolveWorkflowOutcome(
      l10n,
      widget.summary,
      fallbackLastRun: wf.lastRunAt,
    );
    final barColor = zestStatusColor(outcome.kind);

    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: GestureDetector(
          onTap: widget.onTap,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 120),
            decoration: BoxDecoration(
              color: selected
                  ? ZestTokens.brandSubtle
                  : (_hover ? ZestTokens.surfaceHover : Colors.transparent),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(
                color: selected ? ZestTokens.brandBorder : ZestTokens.border,
              ),
            ),
            child: IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // 3px last-run state accent bar, flush on the leading edge.
                  Container(
                    width: 3,
                    decoration: BoxDecoration(
                      color: barColor,
                      borderRadius: const BorderRadius.only(
                        topLeft: Radius.circular(8),
                        bottomLeft: Radius.circular(8),
                      ),
                    ),
                  ),
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(11, 9, 11, 9),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          // Line 1: name + last-run outcome (right).
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  wf.name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 13.5,
                                    fontWeight: FontWeight.w600,
                                    color: ZestTokens.textPrimary,
                                  ),
                                ),
                              ),
                              if (!wf.enabled) ...[
                                const SizedBox(width: 6),
                                Icon(
                                  LucideIcons.pause,
                                  size: 12,
                                  color: ZestTokens.textTertiary,
                                ),
                              ],
                              if (widget.onTurnOffEvents != null) ...[
                                const SizedBox(width: 4),
                                IconButton(
                                  key: ValueKey('workflow-events-off-${wf.id}'),
                                  tooltip: l10n.wfEventsListTooltip,
                                  padding: EdgeInsets.zero,
                                  constraints: const BoxConstraints.tightFor(width: 22, height: 22),
                                  iconSize: 13,
                                  icon: Icon(LucideIcons.zap, color: ZestTokens.brandInk),
                                  onPressed: widget.onTurnOffEvents,
                                ),
                              ],
                              if (outcome.label.isNotEmpty) ...[
                                const SizedBox(width: 8),
                                Text(
                                  outcome.label,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w600,
                                    color: barColor,
                                  ),
                                ),
                              ],
                            ],
                          ),
                          const SizedBox(height: 3),
                          // Line 2: step count + plain-language schedule +
                          // relative time (right).
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  widget.onTurnOffEvents == null
                                      ? _metaLine(l10n, wf)
                                      : '${_metaLine(l10n, wf)} · ${l10n.wfEventsListBadge}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 11,
                                    color: ZestTokens.textTertiary,
                                  ),
                                ),
                              ),
                              if (outcome.relative != null) ...[
                                const SizedBox(width: 8),
                                Text(
                                  outcome.relative!,
                                  style: TextStyle(
                                    fontSize: 11,
                                    fontFamily: 'JetBrainsMono',
                                    color: ZestTokens.textTertiary,
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// "N steps".
  String _metaLine(AppLocalizations l10n, Workflow wf) => l10n.zestAutoRowStepCount(wf.steps.length);
}
