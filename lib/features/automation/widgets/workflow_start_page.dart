import 'package:flutter/material.dart';
import 'package:lucide_icons/lucide_icons.dart';

import '../../../l10n/generated/app_localizations.dart';
import '../../../theme/zest_tokens.dart';
import '../../../ui/widgets/zest_button.dart';
import '../workflow_templates.dart';

/// The Automation page while there is no workflow yet: what a workflow is,
/// the templates with the steps each holds and Use this, then New workflow
/// and Make one from your history. Nothing is open beside it until the person
/// chooses one of those; once they have, it stays as the list beside the
/// editor, the template open there outlined.
class WorkflowStartPage extends StatelessWidget {
  const WorkflowStartPage({
    super.key,
    required this.onTemplate,
    required this.onCreate,
    required this.onFromHistory,
    this.templateInUse,
    this.editorOpen = false,
  });

  final ValueChanged<WorkflowTemplate> onTemplate;
  final VoidCallback onCreate;
  final VoidCallback onFromHistory;

  /// The template open in the editor beside the page, outlined.
  final WorkflowTemplate? templateInUse;

  /// The editor is open beside the page: its Run is the view's one orange
  /// button, so New workflow is not orange too.
  final bool editorOpen;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    // Every card keeps room for the most steps any template has, so the cards
    // beside one another keep one height.
    final lines = {for (final t in WorkflowTemplate.values) t: templateStepLines(t, l10n)};
    final mostSteps = lines.values.fold<int>(1, (m, l) => l.length > m ? l.length : m);
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(40, 28, 40, 28),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            l10n.autoStartTitle,
            key: const ValueKey('automation-start-title'),
            style: TextStyle(fontSize: 22, fontWeight: FontWeight.w600, letterSpacing: -0.2, color: ZestTokens.textPrimary),
          ),
          const SizedBox(height: 6),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 760),
            child: Text(
              l10n.autoStartBody,
              style: TextStyle(fontSize: 14, height: 1.5, color: ZestTokens.textTertiary),
            ),
          ),
          const SizedBox(height: 20),
          LayoutBuilder(builder: (context, c) {
            final columns = c.maxWidth >= 1000
                ? 4
                : c.maxWidth >= 560
                    ? 2
                    : 1;
            final width = (c.maxWidth - (columns - 1) * 14) / columns;
            return Wrap(
              spacing: 14,
              runSpacing: 14,
              children: [
                for (final t in WorkflowTemplate.values)
                  SizedBox(
                    width: width,
                    child: _TemplateCard(
                      template: t,
                      steps: lines[t]!,
                      stepRows: mostSteps,
                      inUse: templateInUse == t,
                      onUse: () => onTemplate(t),
                    ),
                  ),
              ],
            );
          }),
          const SizedBox(height: 20),
          Wrap(
            spacing: 12,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              ZestButton(
                key: const ValueKey('automation-start-new'),
                label: l10n.zestAutoNewLabel,
                icon: LucideIcons.plus,
                variant: editorOpen ? ZestButtonVariant.secondary : ZestButtonVariant.primary,
                onPressed: onCreate,
              ),
              Text(l10n.emptyStartOr, style: TextStyle(fontSize: 12.5, color: ZestTokens.textTertiary)),
              ZestButton(
                key: const ValueKey('automation-from-history'),
                label: l10n.autoFromHistory,
                icon: LucideIcons.history,
                variant: ZestButtonVariant.ghost,
                onPressed: onFromHistory,
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// A template: its icon and title, its steps a line each, what it does, and
/// Use this (or, where it is the one open beside the page, that it is).
class _TemplateCard extends StatelessWidget {
  const _TemplateCard({
    required this.template,
    required this.steps,
    required this.stepRows,
    required this.inUse,
    required this.onUse,
  });

  final WorkflowTemplate template;
  final List<String> steps;

  /// The step lines every card keeps room for.
  final int stepRows;
  final bool inUse;
  final VoidCallback onUse;

  IconData get _icon => switch (template) {
        WorkflowTemplate.updatePackages => LucideIcons.packageCheck,
        WorkflowTemplate.restartContainer => LucideIcons.box,
        WorkflowTemplate.checkDiskSpace => LucideIcons.hardDrive,
        WorkflowTemplate.backUpFolder => LucideIcons.folderSync,
      };

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final scale = MediaQuery.textScalerOf(context);
    final mono = TextStyle(fontFamily: 'JetBrainsMono', fontSize: 12, height: 1.5, color: ZestTokens.textSecondary);
    return Container(
      key: ValueKey('automation-template-${template.name}'),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: inUse ? ZestTokens.brandSubtle : ZestTokens.surfaceRaised,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: inUse ? ZestTokens.brandBorder : ZestTokens.border, width: inUse ? 1.5 : 1),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(_icon, size: 18, color: ZestTokens.brandInk),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  template.title(l10n),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w600, color: ZestTokens.textPrimary),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          // Its steps, numbered, a line each: what it will run, before it is
          // chosen.
          // A pixel more than a line's 18 each: at 1.25 times the text size a
          // line came to a pixel more than the box when the box was its exact
          // height.
          SizedBox(
            height: scale.scale(19) * stepRows,
            child: Column(
              key: ValueKey('automation-template-steps-${template.name}'),
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final (i, line) in steps.indexed)
                  Row(
                    children: [
                      SizedBox(width: 18, child: Text('${i + 1}', style: mono.copyWith(color: ZestTokens.textTertiary))),
                      Expanded(child: Text(line, maxLines: 1, overflow: TextOverflow.ellipsis, style: mono)),
                    ],
                  ),
              ],
            ),
          ),
          const SizedBox(height: 10),
          // Two lines tall whatever the system's text size, so the cards
          // beside one another keep one height.
          SizedBox(
            height: scale.scale(36),
            child: Text(
              template.body(l10n),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 12.5, height: 1.4, color: ZestTokens.textTertiary),
            ),
          ),
          const SizedBox(height: 12),
          if (inUse)
            SizedBox(
              height: 32,
              child: Row(
                children: [
                  Icon(LucideIcons.arrowRight, size: 14, color: ZestTokens.brandInk),
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text(l10n.autoTplEditingRight,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: ZestTokens.brandInk)),
                  ),
                ],
              ),
            )
          else
            ZestButton(
              label: l10n.autoTplUse,
              variant: ZestButtonVariant.secondary,
              onPressed: onUse,
            ),
        ],
      ),
    );
  }
}
