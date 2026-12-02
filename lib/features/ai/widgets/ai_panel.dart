import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:zestssh/features/ai/ai_conversation.dart';
import 'package:zestssh/features/ai/ai_provider.dart';
import 'package:zestssh/features/ai/ai_settings.dart';
import 'package:zestssh/features/mcp/mcp_protocol.dart' show kInAppAiName;
import 'package:zestssh/features/mcp/mcp_requests.dart';
import 'package:zestssh/features/mcp/widgets/mcp_dialogs.dart' show McpCommandBox;
import 'package:zestssh/features/ai/widgets/ai_settings_parts.dart' show AiLockedView, aiFailureWords;
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/models/redactable.dart';
import 'package:zestssh/providers/purchase_providers.dart' show isProProvider;
import 'package:zestssh/providers/settings_jump_provider.dart';
import 'package:zestssh/providers/settings_providers.dart' show recordingModeProvider;
import 'package:zestssh/router/routes.dart';
import 'package:zestssh/utils/platform_utils.dart' show desktopShellInUse;
import 'package:zestssh/providers/terminal_providers.dart' show activeSessionsProvider;
import 'package:zestssh/theme/app_colors.dart';
import 'package:zestssh/ui/screens/help/support_setup_collect.dart' show sessionIdInFront;
import 'package:zestssh/ui/widgets/copy_details_button.dart';
import 'package:zestssh/ui/widgets/dock_panel.dart';
import 'package:zestssh/ui/widgets/recording_masked_controller.dart';
import 'package:zestssh/ui/widgets/redacted_text.dart';
import 'package:zestssh/ui/widgets/zest_button.dart';
import 'package:zestssh/ui/widgets/zest_sheet.dart';

// The in-app AI's panel (5.0): beside the terminal on a computer (a dock, as the Help panel), a sheet
// on a phone. A conversation with what the person attached; each tool call a card that answers the
// same question the MCP queue asks (Allow or Deny), then shows its result; the limits under it.
// Hosts, commands and what the AI read follow recording mode, as the rest of the app, but for a
// question that is open: what the person is asked to allow is shown as it is (the command, the host,
// the script's name), as the dialog for other AI apps shows it. A stand-in beside Allow would have
// them allow what they never saw.

/// Whether the AI dock is open beside the terminal (a computer).
final aiPanelOpenProvider = StateProvider<bool>((ref) => false);

/// Text the person had selected in the terminal in front when they opened the panel, offered as an
/// attachment: its chip is off until they choose it for a message, with what would go shown beside
/// it. It is dropped when the panel closes and by New conversation, so text selected earlier never
/// waits for a later message.
final aiPendingSelectionProvider = StateProvider<String?>((ref) => null);

/// The width of the AI dock.
const kAiDockWidth = 420.0;

/// The panel as a dock beside the terminal (a computer).
class AiDock extends ConsumerWidget {
  const AiDock({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return DockPanel(
      width: kAiDockWidth,
      title: kInAppAiName,
      onClose: () => ref.read(aiPanelOpenProvider.notifier).state = false,
      headerAction: const _NewConversationButton(),
      child: const AiPanel(),
    );
  }
}

/// Opens the panel as a sheet (a phone), with [selection] offered as an attachment.
Future<void> showAiSheet(BuildContext context, WidgetRef ref, {String? selection}) {
  if (selection != null && selection.trim().isNotEmpty) ref.read(aiPendingSelectionProvider.notifier).state = selection;
  return showZestSheet<void>(
    context: context,
    useRootNavigator: true,
    child: FractionallySizedBox(
      heightFactor: 0.9,
      child: Material(
        color: AppColors.v3Surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(16)),
        clipBehavior: Clip.antiAlias,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 8, 4),
              child: Row(
                children: [
                  Icon(LucideIcons.sparkles, size: 16, color: AppColors.accentInk),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(kInAppAiName,
                        style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: AppColors.v3TextPrimary)),
                  ),
                  const _NewConversationButton(),
                  IconButton(
                    icon: Icon(LucideIcons.x, size: 18, color: AppColors.v3TextSecondary),
                    onPressed: () => Navigator.of(context, rootNavigator: true).maybePop(),
                    tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
                  ),
                ],
              ),
            ),
            const Expanded(child: AiPanel()),
          ],
        ),
      ),
    ),
  );
}

class _NewConversationButton extends ConsumerWidget {
  const _NewConversationButton();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final empty = ref.watch(aiConversationProvider.select((c) => c.items.isEmpty));
    return IconButton(
      key: const ValueKey('ai-new'),
      tooltip: l10n.aiPanelNew,
      icon: Icon(LucideIcons.messageSquarePlus, size: 16, color: AppColors.v3TextSecondary),
      onPressed: empty || !ref.watch(isProProvider)
          ? null
          : () {
              ref.read(aiPendingSelectionProvider.notifier).state = null;
              ref.read(aiConversationProvider.notifier).clear();
            },
    );
  }
}

/// The conversation and its box. Squeezed only: the free plan sees made-up examples and the upgrade.
class AiPanel extends ConsumerStatefulWidget {
  const AiPanel({super.key});

  @override
  ConsumerState<AiPanel> createState() => _AiPanelState();
}

class _AiPanelState extends ConsumerState<AiPanel> {
  final _input = RecordingMaskedController();
  final _scroll = ScrollController();
  final _focus = FocusNode();
  late final StateController<int> _shown;
  late final StateController<String?> _pendingSelection;
  bool _attachSession = false;

  /// Whether the selection offered goes with the next message: only once the person chose it.
  bool _attachSelection = false;

  @override
  void initState() {
    super.initState();
    // While a panel is on screen, its questions are answered on its cards.
    _shown = ref.read(inAppQuestionsShownProvider.notifier);
    _pendingSelection = ref.read(aiPendingSelectionProvider.notifier);
    WidgetsBinding.instance.addPostFrameCallback((_) => _shown.state++);
  }

  @override
  void dispose() {
    final shown = _shown;
    final pending = _pendingSelection;
    Future.microtask(() {
      try {
        shown.state--;
        // The panel closed: a selection that was offered and not sent is not kept for later.
        pending.state = null;
      } catch (_) {}
    });
    _input.dispose();
    _scroll.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _toEnd() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) _scroll.jumpTo(_scroll.position.maxScrollExtent);
    });
  }

  ({String id, String label, Redactable host})? _front() {
    final id = sessionIdInFront(ref);
    if (id == null) return null;
    final s = ref.read(activeSessionsProvider)[id];
    if (s == null || s.connectionId == null) return null;
    return (id: id, label: s.connectionLabel, host: Redactable.host(s.connectionLabel));
  }

  Future<void> _send() async {
    final chat = ref.read(aiConversationProvider.notifier);
    final attached = <AiAttachment>[];
    final front = _front();
    if (_attachSession && front != null) {
      attached.add(AiSessionAttachment(sessionId: front.id, hostName: front.label));
    }
    final selection = ref.read(aiPendingSelectionProvider);
    if (_attachSelection && selection != null && selection.trim().isNotEmpty) {
      attached.add(AiSelectionAttachment(selection));
    }
    final text = _input.text;
    if (text.trim().isEmpty && attached.isEmpty) return;
    _input.clear();
    setState(() {
      _attachSession = false;
      _attachSelection = false;
    });
    if (attached.any((a) => a is AiSelectionAttachment)) ref.read(aiPendingSelectionProvider.notifier).state = null;
    _toEnd();
    await chat.send(text, attached: attached);
    _toEnd();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    ref.maskWhileRecording([_input]);
    if (!ref.watch(isProProvider)) return const AiLockedView();
    final settings = ref.watch(aiSettingsProvider);
    final hints = ref.watch(aiKeyHintsProvider).valueOrNull ?? const {};
    final setUp = settings.model.isNotEmpty &&
        (settings.kind.typedAddress ? aiAddressProblem(settings.baseUrl) == null : hints.containsKey(settings.kind));
    final chat = ref.watch(aiConversationProvider);
    ref.listen(aiConversationProvider.select((c) => c.revision), (_, _) => _toEnd());
    final front = _front();
    final selection = ref.watch(aiPendingSelectionProvider);
    // Other text is offered (or none any more): what was chosen was chosen for the text before.
    ref.listen(aiPendingSelectionProvider, (_, _) {
      if (_attachSelection) setState(() => _attachSelection = false);
    });

    return Column(
      children: [
        Expanded(
          child: chat.items.isEmpty
              ? _Empty(setUp: setUp)
              : ListView.builder(
                  key: const ValueKey('ai-conversation'),
                  controller: _scroll,
                  padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
                  itemCount: chat.items.length + (chat.running ? 1 : 0),
                  itemBuilder: (context, i) {
                    if (i == chat.items.length) return const _Working();
                    return Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: _item(context, l10n, chat, chat.items[i]),
                    );
                  },
                ),
        ),
        Container(
          decoration: BoxDecoration(border: Border(top: BorderSide(color: AppColors.v3BorderSubtle))),
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (front != null || (selection != null && selection.trim().isNotEmpty))
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    if (front != null)
                      FilterChip(
                        key: const ValueKey('ai-attach-session'),
                        visualDensity: VisualDensity.compact,
                        avatar: Icon(LucideIcons.terminalSquare, size: 14, color: AppColors.v3TextSecondary),
                        label: Text(l10n.aiPanelAttachSession(front.host.displayIn(ref)), style: const TextStyle(fontSize: 12)),
                        selected: _attachSession,
                        onSelected: (v) => setState(() => _attachSession = v),
                      ),
                    if (selection != null && selection.trim().isNotEmpty)
                      FilterChip(
                        key: const ValueKey('ai-attach-selection'),
                        visualDensity: VisualDensity.compact,
                        avatar: Icon(LucideIcons.textSelect, size: 14, color: AppColors.v3TextSecondary),
                        label: Text(l10n.aiPanelAttachSelection, style: const TextStyle(fontSize: 12)),
                        selected: _attachSelection,
                        onSelected: (v) => setState(() => _attachSelection = v),
                      ),
                  ],
                ),
              if (selection != null && selection.trim().isNotEmpty) ...[
                const SizedBox(height: 6),
                _SelectionPreview(selection),
              ],
              const SizedBox(height: 6),
              Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Expanded(
                    child: CallbackShortcuts(
                      bindings: {
                        const SingleActivator(LogicalKeyboardKey.enter): () {
                          if (!chat.running && setUp) unawaited(_send());
                        },
                      },
                      child: TextField(
                        key: const ValueKey('ai-input'),
                        controller: _input,
                        focusNode: _focus,
                        enabled: setUp && !chat.tokenCapReached,
                        minLines: 1,
                        maxLines: 6,
                        keyboardType: TextInputType.multiline,
                        style: TextStyle(fontSize: 13, color: AppColors.v3TextPrimary),
                        decoration: InputDecoration(
                          isDense: true,
                          hintText: l10n.aiPanelInputHint,
                          border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  chat.running
                      ? ZestButton(
                          key: const ValueKey('ai-stop'),
                          label: l10n.aiPanelStop,
                          icon: LucideIcons.square,
                          variant: ZestButtonVariant.secondary,
                          onPressed: () => ref.read(aiConversationProvider.notifier).stop(),
                        )
                      : ZestButton(
                          key: const ValueKey('ai-send'),
                          label: l10n.aiPanelSend,
                          icon: LucideIcons.send,
                          variant: ZestButtonVariant.primary,
                          onPressed: setUp && !chat.tokenCapReached ? _send : null,
                        ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                l10n.aiPanelUsage(
                  chat.toolCallsThisTurn,
                  kAiMaxToolCallsPerTurn,
                  _count(context, chat.usage.total),
                  _count(context, kAiMaxTokensPerConversation),
                ),
                key: const ValueKey('ai-usage'),
                style: TextStyle(fontSize: 11, color: AppColors.v3TextTertiary),
              ),
            ],
          ),
        ),
      ],
    );
  }

  static String _count(BuildContext context, int n) {
    final s = n.toString();
    final out = StringBuffer();
    for (var i = 0; i < s.length; i++) {
      if (i > 0 && (s.length - i) % 3 == 0) out.write(',');
      out.write(s[i]);
    }
    return out.toString();
  }

  Widget _item(BuildContext context, AppLocalizations l10n, AiChat chat, AiItem item) => switch (item) {
        AiUserItem() => _UserBubble(item),
        AiAnswerItem() => _Answer(item),
        AiToolItem(:final card) => AiToolCardView(card: card, key: ValueKey('ai-card-${card.id}')),
        AiNoticeItem() => _Notice(item, canRetry: chat.canRetry && identical(item, chat.items.last)),
      };
}

/// What attaching the selection would send: its start, as it is, and its length (of what is sent: a
/// selection longer than [AiSelectionAttachment.max] is cut there). Shown before the person chooses
/// its chip, so that they choose knowing what goes to the provider.
class _SelectionPreview extends ConsumerWidget {
  const _SelectionPreview(this.selection);

  final String selection;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    // In recording mode only the length is shown: a selection can hold what no masking of names and
    // addresses catches (a token, a password a host printed), and the screen is being recorded.
    final recording = ref.watch(recordingModeProvider);
    final sent =
        selection.length > AiSelectionAttachment.max ? selection.substring(0, AiSelectionAttachment.max) : selection;
    final start = sent.trimLeft();
    return Container(
      key: const ValueKey('ai-selection-preview'),
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(8, 6, 8, 6),
      decoration: BoxDecoration(
        color: AppColors.v3Background,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: AppColors.v3BorderSubtle),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(l10n.mcpRunLength(sent.length), style: TextStyle(fontSize: 11, color: AppColors.v3TextTertiary)),
          const SizedBox(height: 2),
          if (!recording)
            Text(
              start.length > 400 ? start.substring(0, 400) : start,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontFamily: 'JetBrainsMono', fontSize: 11.5, height: 1.35, color: AppColors.v3TextSecondary),
            ),
        ],
      ),
    );
  }
}

class _Empty extends ConsumerWidget {
  const _Empty({required this.setUp});

  final bool setUp;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(LucideIcons.sparkles, size: 28, color: AppColors.accentInk),
            const SizedBox(height: 12),
            Text(
              setUp ? l10n.aiPanelEmpty : l10n.aiPanelSetUp,
              key: ValueKey(setUp ? 'ai-empty' : 'ai-set-up'),
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 13, height: 1.45, color: AppColors.v3TextSecondary),
            ),
            if (!setUp) ...[
              const SizedBox(height: 12),
              ZestButton(
                key: const ValueKey('ai-open-settings'),
                label: l10n.aiPanelOpenSettings,
                icon: LucideIcons.settings,
                onPressed: () => ref.read(aiSettingsOpenerProvider)(context),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Opens Settings > AI: a computer's Settings window on its AI page, or a phone's page (the sheet
/// closed first).
final aiSettingsOpenerProvider = Provider<void Function(BuildContext context)>((ref) => (context) {
      if (desktopShellInUse) {
        ref.read(settingsJumpProvider.notifier).state = SettingsJumpTarget.ai;
        ref.read(settingsPopupOpenProvider.notifier).state = true;
        return;
      }
      final router = GoRouter.of(context);
      unawaited(Navigator.of(context, rootNavigator: true).maybePop());
      unawaited(router.push(Routes.aiSettings));
    });

class _Working extends StatelessWidget {
  const _Working();

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(children: [
          SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2, color: AppColors.v3AccentPrimary)),
        ]),
      );
}

class _UserBubble extends StatelessWidget {
  const _UserBubble(this.item);

  final AiUserItem item;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return Align(
      alignment: Alignment.centerRight,
      child: Container(
        constraints: const BoxConstraints(maxWidth: 340),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(color: AppColors.v3Elevated, borderRadius: BorderRadius.circular(10)),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (item.text.isNotEmpty)
              RedactedText(Redactable.freeText(item.text), style: TextStyle(fontSize: 13, color: AppColors.v3TextPrimary)),
            for (final a in item.attached)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  Icon(LucideIcons.paperclip, size: 12, color: AppColors.v3TextTertiary),
                  const SizedBox(width: 4),
                  Flexible(
                    child: switch (a) {
                      AiSessionAttachment(:final hostName) => RedactedText(Redactable.host(hostName),
                          style: TextStyle(fontSize: 11, color: AppColors.v3TextTertiary), maxLines: 1, overflow: TextOverflow.ellipsis),
                      AiSelectionAttachment() =>
                        Text(l10n.aiPanelAttachSelection, style: TextStyle(fontSize: 11, color: AppColors.v3TextTertiary)),
                    },
                  ),
                ]),
              ),
          ],
        ),
      ),
    );
  }
}

class _Answer extends StatelessWidget {
  const _Answer(this.item);

  final AiAnswerItem item;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final text = item.text.toString();
    final thinking = item.thinking.toString();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (thinking.isNotEmpty && text.isEmpty)
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Icon(LucideIcons.brain, size: 13, color: AppColors.v3TextTertiary),
            const SizedBox(width: 6),
            Expanded(
              child: RedactedText(
                Redactable.freeText('${l10n.aiPanelThinking}: ${thinking.length > 240 ? '...${thinking.substring(thinking.length - 240)}' : thinking}'),
                style: TextStyle(fontSize: 12, fontStyle: FontStyle.italic, color: AppColors.v3TextTertiary),
              ),
            ),
          ]),
        if (text.isNotEmpty)
          SelectionArea(
            child: RedactedText(Redactable.freeText(text), style: TextStyle(fontSize: 13, height: 1.45, color: AppColors.v3TextPrimary)),
          ),
      ],
    );
  }
}

/// The title of a tool card: what the AI wants to do.
String aiToolTitle(AppLocalizations l10n, String name) => switch (name) {
      'list_hosts' => l10n.aiToolListHosts,
      'list_sessions' => l10n.aiToolListSessions,
      'open_session' => l10n.aiToolOpenSession,
      'read_output' => l10n.aiToolReadOutput,
      'run_command' => l10n.aiToolRunCommand,
      'list_scripts' => l10n.aiToolListScripts,
      'run_script' => l10n.aiToolRunScript,
      'read_script' => l10n.aiToolReadScript,
      'propose_script' => l10n.aiToolProposeScript,
      _ => name,
    };

/// One tool call: what it wants, its question (the MCP question, answered here), then its result.
class AiToolCardView extends ConsumerStatefulWidget {
  const AiToolCardView({super.key, required this.card});

  final AiToolCard card;

  @override
  ConsumerState<AiToolCardView> createState() => _AiToolCardViewState();
}

class _AiToolCardViewState extends ConsumerState<AiToolCardView> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    ref.watch(aiConversationProvider.select((c) => c.revision));
    final card = widget.card;
    final question = card.question;
    final asking = card.state == AiToolCardState.asking && question != null && question.isOpen && inlineQuestion(question);
    final inDialog = question != null && question.isOpen && !inlineQuestion(question);
    final (icon, color, status) = switch (card.state) {
      AiToolCardState.asking => (LucideIcons.helpCircle, AppColors.v3Warning, l10n.aiToolAsking),
      AiToolCardState.running => (LucideIcons.loader, AppColors.v3TextTertiary, l10n.aiToolRunning),
      AiToolCardState.done => (LucideIcons.check, AppColors.v3Success, ''),
      AiToolCardState.failed => (LucideIcons.x, AppColors.v3Error, ''),
      AiToolCardState.denied => (LucideIcons.ban, AppColors.v3TextTertiary, l10n.aiToolDenied),
      AiToolCardState.notRun => (LucideIcons.minusCircle, AppColors.v3TextTertiary, l10n.aiToolNotRun),
    };
    // While its question is open, the card shows what is asked about as it is, never masked: the
    // command of the question itself (what would be typed), the host and the script by their names.
    final open = question != null && question.isOpen;
    final command = open && question is McpRunRequest ? question.command : card.input?['command'];
    final result = card.result;
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      decoration: BoxDecoration(
        color: AppColors.v3Background,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: asking ? AppColors.v3AccentPrimary.withValues(alpha: 0.6) : AppColors.v3BorderSubtle),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            Icon(icon, size: 14, color: color),
            const SizedBox(width: 8),
            Expanded(
              child: Text(aiToolTitle(l10n, card.name),
                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: AppColors.v3TextPrimary)),
            ),
            if (status.isNotEmpty) Text(status, style: TextStyle(fontSize: 11, color: color)),
          ]),
          if (question != null && question.hostName.isNotEmpty) ...[
            const SizedBox(height: 4),
            open
                ? Text(question.hostName, style: TextStyle(fontSize: 12, color: AppColors.v3TextSecondary))
                : RedactedText(Redactable.host(question.hostName),
                    style: TextStyle(fontSize: 12, color: AppColors.v3TextSecondary)),
          ],
          if (open && question is McpReadScriptRequest) ...[
            const SizedBox(height: 4),
            Text(question.scriptName,
                key: ValueKey('ai-script-${card.id}'),
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: AppColors.v3TextPrimary)),
          ],
          if (command is String) ...[
            const SizedBox(height: 6),
            open ? McpCommandBox(command) : _MaskedCommand(command),
          ],
          if (asking) ...[
            const SizedBox(height: 8),
            _questionBody(l10n, question),
            const SizedBox(height: 8),
            Wrap(spacing: 8, runSpacing: 8, children: [
              ZestButton(
                key: ValueKey('ai-allow-${card.id}'),
                label: _allowLabel(l10n, question),
                icon: LucideIcons.check,
                variant: ZestButtonVariant.primary,
                onPressed: () => question.reply(true),
              ),
              ZestButton(
                key: ValueKey('ai-deny-${card.id}'),
                label: l10n.mcpDeny,
                icon: LucideIcons.x,
                variant: ZestButtonVariant.secondary,
                onPressed: () => question.reply(false),
              ),
            ]),
          ],
          if (inDialog) ...[
            const SizedBox(height: 6),
            Text(l10n.aiToolInDialog, style: TextStyle(fontSize: 12, color: AppColors.v3Warning)),
          ],
          if (result != null && !asking) ...[
            const SizedBox(height: 6),
            if (_open)
              Container(
                width: double.infinity,
                constraints: const BoxConstraints(maxHeight: 220),
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(color: AppColors.v3Surface, borderRadius: BorderRadius.circular(6)),
                child: SingleChildScrollView(
                  child: RedactedText(Redactable.freeText(result),
                      style: TextStyle(fontFamily: 'JetBrainsMono', fontSize: 11.5, height: 1.4, color: AppColors.v3TextSecondary)),
                ),
              )
            else
              InkWell(
                key: ValueKey('ai-result-${card.id}'),
                onTap: () => setState(() => _open = true),
                child: Text(l10n.aiToolShowResult, style: TextStyle(fontSize: 12, color: AppColors.accentInk)),
              ),
          ],
        ],
      ),
    );
  }

  /// The question's words, as the MCP dialog says them, the host by its name (never masked: it is
  /// what is being allowed).
  Widget _questionBody(AppLocalizations l10n, McpRequest question) {
    final style = TextStyle(fontSize: 12, height: 1.4, color: AppColors.v3TextSecondary);
    final host = question.hostName;
    final text = switch (question) {
      McpOpenRequest() => l10n.mcpOpenBody,
      McpReadRequest() => l10n.mcpReadBody(host),
      McpRunRequest() => l10n.mcpRunBody(host),
      McpReadScriptRequest() => l10n.mcpReadScriptWhole(kInAppAiName),
      _ => '',
    };
    final dangers = question is McpRunRequest && question.dangers.isNotEmpty;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      if (dangers)
        Padding(
          padding: const EdgeInsets.only(bottom: 4),
          child: Text(l10n.mcpRunDanger, style: style.copyWith(color: AppColors.v3Warning, fontWeight: FontWeight.w600)),
        ),
      Text(text, style: style),
    ]);
  }

  static String _allowLabel(AppLocalizations l10n, McpRequest q) => switch (q) {
        McpOpenRequest() => l10n.mcpOpenAllow,
        McpRunRequest() => l10n.mcpRunAllow,
        _ => l10n.mcpReadAllow,
      };
}

/// A command of a call that is not asking (it waits its turn, ran or was denied), drawn as the MCP
/// dialog draws one ([McpCommandBox]); masked as a command while recording. Never beside Allow: an
/// open question shows its command as it is.
class _MaskedCommand extends ConsumerWidget {
  const _MaskedCommand(this.command);

  final String command;

  @override
  Widget build(BuildContext context, WidgetRef ref) => McpCommandBox(Redactable.command(command).displayIn(ref));
}

class _Notice extends ConsumerWidget {
  const _Notice(this.item, {required this.canRetry});

  final AiNoticeItem item;
  final bool canRetry;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final failure = item.failure;
    final refusal = item.refusal;
    final provider = item.provider ?? ref.read(aiSettingsProvider).providerName;
    final (icon, color, text) = switch (item.kind) {
      AiNoticeKind.readGoesTo => (LucideIcons.info, AppColors.v3Info, l10n.aiPanelReadNotice(provider)),
      AiNoticeKind.refusal => (LucideIcons.shieldAlert, AppColors.v3Warning, l10n.aiPanelRefusal(provider)),
      AiNoticeKind.maxTokens => (LucideIcons.scissors, AppColors.v3Warning, l10n.aiPanelMaxTokens),
      AiNoticeKind.toolCap => (LucideIcons.gauge, AppColors.v3Warning, l10n.aiPanelToolCap(kAiMaxToolCallsPerTurn)),
      AiNoticeKind.tokenCap => (LucideIcons.gauge, AppColors.v3Warning, l10n.aiPanelTokenCap),
      AiNoticeKind.stopped => (LucideIcons.square, AppColors.v3TextTertiary, l10n.aiPanelStopped),
      AiNoticeKind.locked => (LucideIcons.lock, AppColors.v3TextTertiary, l10n.aiPanelLocked),
      AiNoticeKind.failed =>
        (LucideIcons.alertTriangle, AppColors.v3Error, failure == null ? l10n.aiFailBadAnswer : aiFailureWords(l10n, failure)),
    };
    final why = refusal?.explanation ?? refusal?.category;
    return Container(
      key: ValueKey('ai-notice-${item.kind.name}'),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: color.withValues(alpha: 0.35)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Icon(icon, size: 14, color: color),
            const SizedBox(width: 8),
            Expanded(child: Text(text, style: TextStyle(fontSize: 12.5, height: 1.4, color: AppColors.v3TextPrimary))),
          ]),
          if (why != null && why.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(left: 22, top: 4),
              child: Text(l10n.aiPanelRefusalWhy(why), style: TextStyle(fontSize: 12, color: AppColors.v3TextSecondary)),
            ),
          if (failure != null || canRetry)
            Padding(
              padding: const EdgeInsets.only(left: 14, top: 4),
              child: Wrap(spacing: 8, children: [
                if (failure != null) CopyDetailsButton(detail: aiFailureDetails(failure, where: 'ZestSSH AI panel')),
                if (canRetry)
                  TextButton(
                    key: const ValueKey('ai-retry'),
                    onPressed: () => ref.read(aiConversationProvider.notifier).retry(),
                    child: Text(l10n.aiPanelRetry),
                  ),
              ]),
            ),
        ],
      ),
    );
  }
}
