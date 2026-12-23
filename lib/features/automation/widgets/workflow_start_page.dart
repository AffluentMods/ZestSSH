import 'package:collection/collection.dart';
import 'package:flutter/material.dart';
import 'package:lucide_icons/lucide_icons.dart';

import '../../../l10n/generated/app_localizations.dart';
import '../../../theme/zest_tokens.dart';
import '../../../ui/widgets/zest_button.dart';
import '../workflow_templates.dart';

/// The Automation page while there is no workflow yet: what a workflow is, New
/// workflow and Make one from your history, then the templates with the steps
/// each holds and Use this. Nothing is open beside it until the person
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
    final lines = {for (final t in WorkflowTemplate.values) t: templateStepLines(t, l10n)};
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
          // The page's own action before the templates: under them it was out of
          // sight in a low window.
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
          const SizedBox(height: 20),
          LayoutBuilder(builder: (context, c) {
            // Four beside one another where a card holds its title and most of
            // a command; at 1000 each was cut after three words.
            final columns = c.maxWidth >= 1240
                ? 4
                : c.maxWidth >= 560
                    ? 2
                    : 1;
            // The cards beside one another have one height: the tallest's.
            return Column(
              children: [
                for (final (i, row) in WorkflowTemplate.values.slices(columns).indexed)
                  Padding(
                    padding: EdgeInsets.only(top: i == 0 ? 0 : 14),
                    child: IntrinsicHeight(
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          for (final (j, t) in row.indexed) ...[
                            if (j > 0) const SizedBox(width: 14),
                            Expanded(
                              child: _TemplateCard(
                                template: t,
                                steps: lines[t]!,
                                inUse: templateInUse == t,
                                onUse: () => onTemplate(t),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
              ],
            );
          }),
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
    required this.inUse,
    required this.onUse,
  });

  final WorkflowTemplate template;
  final List<String> steps;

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
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w600, color: ZestTokens.textPrimary),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          // Its steps, numbered, a line each: what it will run, before it is
          // chosen.
          Column(
            key: ValueKey('automation-template-steps-${template.name}'),
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (final (i, line) in steps.indexed)
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SizedBox(width: 18, child: Text('${i + 1}', style: mono.copyWith(color: ZestTokens.textTertiary))),
                    Expanded(child: Text(line, maxLines: 2, overflow: TextOverflow.ellipsis, style: mono)),
                  ],
                ),
            ],
          ),
          const SizedBox(height: 10),
          Text(
            template.body(l10n),
            style: TextStyle(fontSize: 12.5, height: 1.4, color: ZestTokens.textTertiary),
          ),
          const SizedBox(height: 12),
          // At the foot of the card, level with the ones beside it.
          const Spacer(),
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
