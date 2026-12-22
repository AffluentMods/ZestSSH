import 'package:flutter/material.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:zestssh/features/mcp/widgets/mcp_dialogs.dart' show McpCommandBox;
import 'package:zestssh/features/scripting/script_approvals.dart';
import 'package:zestssh/features/scripting/script_plan.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/theme/app_colors.dart';
import 'package:zestssh/ui/widgets/zest_dialog.dart';
import 'package:zestssh/utils/hidden_characters.dart';

/// The two questions of a script run (5.0, step 2), each a function whatever starts a run calls
/// (a later step's page, MCP, a workflow, the developer's command): no route of their own.

/// Before a run: what its dry run found ([plan]): the hosts it connects to, what it types and runs
/// (the commands the dangerous command check flags marked), or that it sends nothing. True for
/// Run. Enter does not run it (the Run button is not focused): a script, maybe an AI app's, is
/// run by a click or a deliberate Tab. [closeWhen] closes it with no answer (Cancel). [meantFor]:
/// the hosts and group the script says it is for (a kept script's hint, never a limit).
/// [askedBy]: the AI app that asks to run the script [scriptName] (5.0, step 5), named in the
/// title. (For a workflow's Script step: [showScriptStepPlan].)
Future<bool> showScriptPlan(BuildContext context, ScriptPlan plan,
    {Future<void>? closeWhen, List<String> meantFor = const [], String? askedBy, String scriptName = ''}) async {
  final l10n = AppLocalizations.of(context)!;
  final run = await ZestConfirmDialog.show(
    context,
    tone: plan.anyFlagged ? ZestDialogTone.warning : ZestDialogTone.neutral,
    icon: askedBy != null ? LucideIcons.bot : LucideIcons.fileCode,
    title: askedBy != null ? l10n.mcpScriptPlanTitle(askedBy, scriptName) : l10n.scriptPlanTitle,
    // An AI app's run: what goes back to it is said with the plan (a security review).
    body: [
      !plan.sendsAnything && !plan.asksPerson ? l10n.scriptPlanSendsNothing : l10n.scriptPlanBody,
      if (askedBy != null) l10n.mcpScriptReceives(askedBy),
    ].join('\n\n'),
    warning: plan.anyFlagged ? l10n.scriptPlanFlagged : null,
    detail: plan.sendsAnything ||
            plan.asksPerson ||
            plan.hosts.isNotEmpty ||
            plan.endedEarly != null ||
            meantFor.isNotEmpty
        ? ScriptPlanView(plan, meantFor: meantFor)
        : null,
    confirmLabel: l10n.snippetRunAction,
    cancelLabel: l10n.cancel,
    autofocusConfirm: false,
    closeWhen: closeWhen,
  );
  return run == true;
}

/// A plan said yes to for a workflow's Script step (5.0, steps 4 and 5), which runs it later as
/// shown: Approve, not Run. Where it has steps a run asks about when it reaches them (flagged by
/// the dangerous command check, or text with editing keys: [ScriptPlan.askedWhenReached]), they
/// are listed again with a tick of their own, "Let these run when nobody is there", off at first:
/// with nobody there they are refused unless it is ticked. Under them, off at first, "Its commands
/// change from run to run: let it run when nobody is there" (a security review):
/// without it a run with nobody there sends only the steps shown. Gives the ticks, or null for
/// Cancel.
Future<({bool flaggedAllowed, bool varies})?> showScriptStepPlan(BuildContext context, ScriptPlan plan,
    {Future<void>? closeWhen, List<String> meantFor = const []}) async {
  final l10n = AppLocalizations.of(context)!;
  final asked = plan.askedWhenReached;
  final tick = ValueNotifier(false);
  final varies = ValueNotifier(false);
  try {
    final yes = await ZestConfirmDialog.show(
      context,
      tone: asked.isNotEmpty ? ZestDialogTone.warning : ZestDialogTone.neutral,
      icon: LucideIcons.fileCode,
      title: l10n.scriptPlanTitle,
      body: !plan.sendsAnything ? l10n.scriptPlanSendsNothing : l10n.wfScriptPlanBody,
      warning: asked.isEmpty ? null : l10n.wfScriptPlanFlagged,
      detail: plan.sendsAnything || plan.endedEarly != null || meantFor.isNotEmpty
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                ScriptPlanView(plan, meantFor: meantFor),
                if (asked.isNotEmpty) _AskedWhenReached(asked, tick),
                if (plan.sendsAnything)
                  _Tick(varies, l10n.wfScriptVariesAllow, const ValueKey('script-plan-varies'), top: 8),
              ],
            )
          : null,
      confirmLabel: l10n.wfScriptPlanApprove,
      cancelLabel: l10n.cancel,
      autofocusConfirm: false,
      closeWhen: closeWhen,
    );
    return yes == true ? (flaggedAllowed: asked.isNotEmpty && tick.value, varies: plan.sendsAnything && varies.value) : null;
  } finally {
    tick.dispose();
    varies.dispose();
  }
}

/// A workflow plan's flagged steps, listed again, and the tick that lets them run with nobody there.
class _AskedWhenReached extends StatelessWidget {
  const _AskedWhenReached(this.steps, this.tick);

  final List<ScriptPlanStep> steps;
  final ValueNotifier<bool> tick;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final code = TextStyle(fontFamily: 'JetBrainsMono', fontSize: 12.5, height: 1.45, color: AppColors.warning);
    final host = code.copyWith(color: AppColors.v3TextTertiary);
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(l10n.wfScriptFlaggedListed,
              style: TextStyle(fontFamily: 'GeistSans', fontSize: 12, fontWeight: FontWeight.w600, color: AppColors.v3TextSecondary)),
          const SizedBox(height: 4),
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 120),
            child: SingleChildScrollView(
              key: const ValueKey('script-plan-flagged'),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (final s in steps)
                    Text.rich(TextSpan(children: [
                      if (s.hostShown.isNotEmpty) TextSpan(text: '${s.hostShown}  ', style: host),
                      TextSpan(
                          text: s.secret ? l10n.scriptPlanTypesSecret(commandForQuestion(s.text)) : commandForQuestion(s.text, max: kMaxCommandShown),
                          style: code),
                    ])),
                ],
              ),
            ),
          ),
          _Tick(tick, l10n.wfScriptFlaggedAllow, const ValueKey('script-plan-flagged-allow'), top: 6),
        ],
      ),
    );
  }
}

/// A tick of a workflow Script step's plan, off at first.
class _Tick extends StatelessWidget {
  const _Tick(this.value, this.label, this.tickKey, {this.top = 0});

  final ValueNotifier<bool> value;
  final String label;
  final Key tickKey;
  final double top;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(top: top),
      child: ValueListenableBuilder<bool>(
        valueListenable: value,
        builder: (context, on, _) => MergeSemantics(
          child: InkWell(
            key: tickKey,
            borderRadius: BorderRadius.circular(6),
            onTap: () => value.value = !on,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Row(
                children: [
                  Checkbox(
                    value: on,
                    onChanged: (v) => value.value = v ?? false,
                    visualDensity: VisualDensity.compact,
                    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  const SizedBox(width: 6),
                  Expanded(child: Text(label, style: TextStyle(fontSize: 13, height: 1.4, color: AppColors.v3TextPrimary))),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// During a run: may the script open a session to [question]'s host, or type its text there? The
/// command in MCP's bounded box (McpCommandBox), its control characters written as codes (`\n` for
/// an Enter: visibleCommand) and its length over it when long; above it, why it is asked where
/// that is a warning (not in the plan the person approved, flagged by the dangerous command check,
/// editing keys in it). True for yes; null when the question was taken back (no answer in time,
/// the run stopped or ended, ZestSSH locked) and closed itself.
/// [askedBy]: the AI app whose run asks (a security review), named in the question.
Future<bool?> showScriptCommandQuestion(BuildContext context, ScriptCommandQuestion question, {String? askedBy}) {
  final l10n = AppLocalizations.of(context)!;
  String by(String body) => askedBy == null ? body : '${l10n.mcpScriptQuestionBy(askedBy)} $body';
  final warnings = [
    if (question.notInPlan) l10n.scriptAskNotInPlan,
    if (question.dangers.isNotEmpty) l10n.mcpRunDanger,
    if (question.editingKeys) l10n.scriptAskEditingKeys,
  ];
  if (question.secret) {
    // A password saved in ZestSSH, by its name: the script never sees it (a security review).
    return ZestConfirmDialog.show(
      context,
      tone: warnings.isNotEmpty ? ZestDialogTone.warning : ZestDialogTone.neutral,
      icon: LucideIcons.keyRound,
      title: l10n.scriptAskSecretTitle,
      body: by(l10n.scriptAskSecretBody(question.text, question.hostShown)),
      warning: warnings.isEmpty ? null : warnings.join(' '),
      warningFirst: true,
      // The prompt the session shows, which the password is typed at: what it answers is read
      // before it is typed.
      detail: question.pending.isEmpty
          ? null
          : Column(
              key: const ValueKey('script-ask-secret-prompt'),
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(l10n.scriptAskSecretAt,
                    style: TextStyle(fontFamily: 'GeistSans', fontSize: 12, color: AppColors.v3TextTertiary)),
                const SizedBox(height: 4),
                McpCommandBox(visibleCommand(question.pending)),
              ],
            ),
      confirmLabel: l10n.scriptAskTypeAllow,
      cancelLabel: l10n.mcpDeny,
      autofocusConfirm: false,
      closeWhen: question.answer,
    );
  }
  return ZestConfirmDialog.show(
    context,
    tone: warnings.isNotEmpty ? ZestDialogTone.warning : ZestDialogTone.neutral,
    icon: LucideIcons.fileCode,
    title: question.opens
        ? l10n.scriptAskOpenTitle(question.hostShown)
        : question.runs
            ? l10n.scriptAskRunTitle
            : l10n.scriptAskTypeTitle,
    body: by(question.opens
        ? l10n.scriptAskOpenBody
        : question.onScreen
            ? l10n.scriptAskBodyOnScreen(question.hostShown)
            : l10n.scriptAskBody(question.hostShown)),
    warning: warnings.isEmpty ? null : warnings.join(' '),
    warningFirst: true,
    detail: question.opens
        ? null
        : question.pending.isEmpty
            ? McpCommandBox(visibleCommand(question.text))
            // What the line holds already goes with it at its Enter (a security review).
            : Column(
                key: const ValueKey('script-ask-pending'),
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(l10n.scriptAskAlreadyTyped,
                      style: TextStyle(fontFamily: 'GeistSans', fontSize: 12, color: AppColors.v3TextTertiary)),
                  const SizedBox(height: 4),
                  McpCommandBox(visibleCommand(question.pending)),
                  const SizedBox(height: 8),
                  Text(l10n.scriptAskThenTyped,
                      style: TextStyle(fontFamily: 'GeistSans', fontSize: 12, color: AppColors.v3TextTertiary)),
                  const SizedBox(height: 4),
                  McpCommandBox(visibleCommand(question.text)),
                ],
              ),
    confirmLabel: question.opens
        ? l10n.mcpOpenAllow
        : question.runs
            ? l10n.mcpRunAllow
            : l10n.scriptAskTypeAllow,
    cancelLabel: l10n.mcpDeny,
    autofocusConfirm: false,
    closeWhen: question.answer,
  );
}


/// The most of a dry run's error the plan shows, as the script's words.
const kScriptPlanErrorShown = 200;

/// A step longer than this says its length over it.
const kScriptPlanLongStep = 200;

/// A plan, as [showScriptPlan] shows it.
class ScriptPlanView extends StatefulWidget {
  const ScriptPlanView(this.plan, {super.key, this.meantFor = const []});

  final ScriptPlan plan;

  /// What the script says it is for (its hint).
  final List<String> meantFor;

  @override
  State<ScriptPlanView> createState() => _ScriptPlanViewState();
}

class _ScriptPlanViewState extends State<ScriptPlanView> {
  final _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final plan = widget.plan;
    final label = TextStyle(fontFamily: 'GeistSans', fontSize: 12, fontWeight: FontWeight.w600, color: AppColors.v3TextSecondary);
    final note = TextStyle(fontFamily: 'GeistSans', fontSize: 12.5, height: 1.4, color: AppColors.v3TextSecondary);
    final code = TextStyle(fontFamily: 'JetBrainsMono', fontSize: 12.5, height: 1.45, color: AppColors.v3TextPrimary);
    // The first steps, and every one asked about when reached wherever it comes (ScriptPlan.shown).
    final shown = plan.shown;
    final more = plan.steps.length - shown.length;
    final error = plan.endedEarly;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (error != null) ...[
          Text(l10n.scriptPlanEndedEarlyNote, style: note),
          const SizedBox(height: 4),
          // The script's own words, in a box of their own: not the app's.
          Container(
            key: const ValueKey('script-plan-ended-early'),
            width: double.infinity,
            padding: const EdgeInsets.fromLTRB(10, 6, 10, 6),
            decoration: BoxDecoration(
              color: AppColors.v3Background,
              borderRadius: BorderRadius.circular(6),
              border: Border(left: BorderSide(color: AppColors.v3BorderSubtle, width: 3)),
            ),
            child: Text(commandForQuestion(error, max: kScriptPlanErrorShown), style: code),
          ),
          const SizedBox(height: 10),
        ],
        if (widget.meantFor.isNotEmpty) ...[
          Text(l10n.scriptPlanMeantFor, style: label),
          const SizedBox(height: 4),
          Text(widget.meantFor.join(', '), key: const ValueKey('script-plan-meant-for'), style: code),
          const SizedBox(height: 10),
        ],
        if (plan.hosts.isNotEmpty) ...[
          Text(l10n.scriptPlanHosts, style: label),
          const SizedBox(height: 4),
          // One line for each host, by its id: two of one name are two lines, each with its address.
          Text(plan.hosts.join('\n'), key: const ValueKey('script-plan-hosts'), style: code),
          const SizedBox(height: 10),
        ],
        if (shown.isNotEmpty) ...[
          Text(l10n.scriptPlanTyped, style: label),
          const SizedBox(height: 4),
          Container(
            key: const ValueKey('script-plan-steps'),
            width: double.infinity,
            constraints: const BoxConstraints(maxHeight: 200),
            decoration: BoxDecoration(
              color: AppColors.v3Background,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: AppColors.v3BorderSubtle),
            ),
            child: Scrollbar(
              controller: _scroll,
              thumbVisibility: true,
              child: SingleChildScrollView(
                controller: _scroll,
                padding: const EdgeInsets.fromLTRB(10, 8, 14, 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    for (final (i, step) in shown.indexed) _step(i, step, code),
                    if (more > 0)
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Text(l10n.scriptPlanMoreAsked(more), key: const ValueKey('script-plan-more'), style: note),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ],
        if (plan.asksPerson) ...[
          const SizedBox(height: 10),
          Text(l10n.scriptPlanAsksPerson, key: const ValueKey('script-plan-asks-person'), style: note),
        ],
        if (plan.askEveryCommand) ...[
          const SizedBox(height: 10),
          Text(l10n.scriptPlanAskEvery, key: const ValueKey('script-plan-ask-every'), style: note),
        ],
        if (plan.sendsAnything && !plan.asksPerson) ...[
          const SizedBox(height: 10),
          Text(l10n.scriptPlanUnplanned, key: const ValueKey('script-plan-unplanned'), style: note),
        ],
      ],
    );
  }

  /// One step: where it is typed, and what (each character that would not show as itself written
  /// as its code, an Enter as `\n`).
  Widget _step(int i, ScriptPlanStep step, TextStyle code) {
    final tone = step.flagged ? AppColors.warning : AppColors.v3TextTertiary;
    return Padding(
      key: ValueKey('script-plan-step-$i'),
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 2, right: 6),
            child: Icon(
              step.secret
                  ? LucideIcons.keyRound
                  : step.flagged
                      ? LucideIcons.alertTriangle
                      : (step.runs ? LucideIcons.terminalSquare : LucideIcons.keyboard),
              size: 14,
              color: tone,
            ),
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Whole, as it is held to (a security review: it was cut at 400 characters
                // and approved whole); a long one says its length.
                if (step.text.length > kScriptPlanLongStep)
                  Text(AppLocalizations.of(context)!.mcpRunLength(step.text.length),
                      key: ValueKey('script-plan-step-length-$i'),
                      style: TextStyle(fontFamily: 'GeistSans', fontSize: 11.5, color: AppColors.v3TextTertiary)),
                Text.rich(
                  TextSpan(children: [
                    if (step.hostShown.isNotEmpty)
                      TextSpan(text: '${step.hostShown}  ', style: code.copyWith(color: AppColors.v3TextTertiary)),
                    TextSpan(
                      text: step.secret
                          ? AppLocalizations.of(context)!.scriptPlanTypesSecret(commandForQuestion(step.text))
                          : commandForQuestion(step.text, max: kMaxCommandShown),
                      style: step.flagged ? code.copyWith(color: AppColors.warning, fontWeight: FontWeight.w700) : null,
                    ),
                  ]),
                  style: code,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
