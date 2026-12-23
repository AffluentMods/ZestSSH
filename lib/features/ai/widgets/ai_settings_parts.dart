import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:zestssh/features/mcp/widgets/mcp_app_mark.dart';
import 'package:zestssh/features/ai/ai_conversation.dart' show aiConversationProvider;
import 'package:zestssh/features/ai/ai_profiles.dart';
import 'package:zestssh/features/ai/ai_provider.dart';
import 'package:zestssh/features/ai/ai_settings.dart';
import 'package:zestssh/features/mcp/mcp_protocol.dart' show kInAppAiName;
import 'package:zestssh/features/mcp/mcp_scopes.dart';
import 'package:zestssh/features/mcp/widgets/mcp_settings_parts.dart' show mcpScopeWords, showMcpScopeDialog;
import 'package:zestssh/features/scripting/host_scope.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/models/redactable.dart';
import 'package:zestssh/theme/app_colors.dart';
import 'package:zestssh/theme/desktop_dimensions.dart';
import 'package:zestssh/ui/widgets/copy_details_button.dart';
import 'package:zestssh/ui/widgets/redacted_text.dart' show RedactableDisplay;
import 'package:zestssh/ui/widgets/responsive_scaffold.dart';
import 'package:zestssh/ui/widgets/zest_button.dart';
import 'package:zestssh/ui/widgets/zest_dialog.dart';
import 'package:zestssh/ui/widgets/zest_select.dart';
import 'package:zestssh/utils/platform_utils.dart';
import 'package:zestssh/providers/purchase_providers.dart' show isProProvider;
import 'package:zestssh/ui/screens/purchase/pricing_modal.dart' show PricingModal;

// The parts of Settings > AI (5.0): the provider, a compatible service's address, the key (pasted into
// the keychain, shown afterwards only by its last four characters), the model from the provider's own
// list, a Test, and the hosts the AI may use (the "ZestSSH AI" scope). Free users see the page with
// are free on every plan from 5.2; saved AI profiles (more than one) are Squeezed's.

/// How [profile] is shown (5.2): the name the person gave it, else its provider's (a compatible
/// service's address, its host); masked in recording mode as free text or a host.
String aiProfileShown(WidgetRef ref, AiProfile profile) {
  if (profile.name.isNotEmpty) return Redactable.freeText(profile.name).displayIn(ref);
  final settings = AiSettings.of(profile);
  return profile.kind.typedAddress ? Redactable.host(settings.providerName).displayIn(ref) : settings.providerName;
}

/// Whether [settings] can be asked at all: its provider's key is kept ([hints]), or a compatible
/// service has an address ZestSSH sends to.
bool aiHasAccess(AiSettings settings, Map<AiProviderKind, String> hints) =>
    settings.kind.typedAddress ? aiAddressProblem(settings.baseUrl) == null : hints.containsKey(settings.kind);

/// Puts the profile [id] in use (5.2). Not while an answer is being written. A conversation is one
/// provider's: where one is open and [id] is another provider's, the person is asked first, and it
/// starts a new one.
Future<void> aiUseProfile(BuildContext context, WidgetRef ref, String id) async {
  final settings = ref.read(aiSettingsProvider);
  if (id == settings.profileId || ref.read(aiConversationProvider).running || !ref.read(isProProvider)) return;
  final to = ref.read(aiProfilesProvider).where((p) => p.id == id).firstOrNull;
  if (to == null) return;
  if (to.kind != settings.kind && ref.read(aiConversationProvider).items.isNotEmpty) {
    final l10n = AppLocalizations.of(context)!;
    final ok = await ZestConfirmDialog.show(
      context,
      tone: ZestDialogTone.neutral,
      icon: LucideIcons.messageSquarePlus,
      title: l10n.aiProfileSwitchTitle,
      body: l10n.aiProfileSwitchBody(aiProfileShown(ref, to)),
      confirmLabel: l10n.aiProfileSwitch,
    );
    if (ok != true || ref.read(aiConversationProvider).running) return;
    ref.read(aiConversationProvider.notifier).clear();
  }
  await ref.read(aiSettingsProvider.notifier).use(id);
}

/// The profile (5.2): which one is in use, and New, Rename and Remove. At most [kAiMaxProfiles]; the
/// last one is not removed; none is switched to while an answer is being written. Saved AI profiles
/// are Squeezed's: on the free plan New profile opens the plans, and the profile in use stays (one
/// kept from a paid plan before can still be renamed or removed).
class AiProfileBar extends ConsumerWidget {
  const AiProfileBar({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final settings = ref.watch(aiSettingsProvider);
    final profiles = ref.watch(aiProfilesProvider);
    final running = ref.watch(aiConversationProvider.select((c) => c.running));
    final squeezed = ref.watch(isProProvider);
    final full = profiles.length >= kAiMaxProfiles;
    final current = profiles.where((p) => p.id == settings.profileId).firstOrNull ?? profiles.first;
    Widget tip(String? message, Widget child) => message == null ? child : Tooltip(message: message, child: child);
    // One AI set up and never named: there is nothing to choose, rename or remove yet.
    final some = profiles.length > 1 || current.name.isNotEmpty;
    return Wrap(
      spacing: 8,
      runSpacing: 6,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        if (some) tip(
          running ? l10n.aiProfileWhileRunning : (squeezed ? null : l10n.aiProfilesSqueezed),
          ZestSelect<String>(
            key: const ValueKey('ai-profile'),
            value: current.id,
            width: 240,
            semanticLabel: l10n.aiProfileLabel,
            items: [for (final p in profiles) ZestSelectItem(p.id, aiProfileShown(ref, p))],
            onChanged: running || !squeezed ? null : (id) => unawaited(aiUseProfile(context, ref, id)),
          ),
        ),
        tip(
          !squeezed ? l10n.aiProfilesSqueezed : (full ? l10n.aiProfileLimit(kAiMaxProfiles) : null),
          ZestButton(
            key: const ValueKey('ai-profile-new'),
            label: l10n.aiProfileNew,
            icon: squeezed ? LucideIcons.plus : LucideIcons.lock,
            variant: ZestButtonVariant.ghost,
            onPressed: running
                ? null
                : !squeezed
                    ? () => PricingModal.show(context)
                    : full
                        ? null
                        : () => unawaited(_create(context, ref)),
          ),
        ),
        if (some) ZestButton(
          key: const ValueKey('ai-profile-rename'),
          label: l10n.aiProfileRename,
          icon: LucideIcons.pencil,
          variant: ZestButtonVariant.ghost,
          onPressed: () => unawaited(_rename(context, ref, current)),
        ),
        if (profiles.length > 1) ZestButton(
          key: const ValueKey('ai-profile-remove'),
          label: l10n.aiProfileRemove,
          icon: LucideIcons.trash2,
          variant: ZestButtonVariant.ghost,
          onPressed: running ? null : () => unawaited(_remove(context, ref, current)),
        ),
      ],
    );
  }

  Future<void> _create(BuildContext context, WidgetRef ref) async {
    final l10n = AppLocalizations.of(context)!;
    final name = await showZestInputDialog(
      context: context,
      title: l10n.aiProfileNewTitle,
      subtitle: l10n.aiProfileNewDesc,
      icon: LucideIcons.sparkles,
      fieldLabel: l10n.aiProfileNameLabel,
      maxLength: kAiProfileNameMax,
      confirmLabel: l10n.create,
      validator: (v) => aiProfileName(v).isEmpty ? l10n.aiProfileNameEmpty : null,
    );
    if (name == null) return;
    await ref.read(aiSettingsProvider.notifier).create(name, ref.read(aiSettingsProvider).kind);
  }

  Future<void> _rename(BuildContext context, WidgetRef ref, AiProfile profile) async {
    final l10n = AppLocalizations.of(context)!;
    final name = await showZestInputDialog(
      context: context,
      title: l10n.aiProfileRenameTitle,
      icon: LucideIcons.pencil,
      fieldLabel: l10n.aiProfileNameLabel,
      initialValue: profile.name,
      maxLength: kAiProfileNameMax,
      confirmLabel: l10n.aiProfileRename,
      validator: (v) => aiProfileName(v).isEmpty ? l10n.aiProfileNameEmpty : null,
    );
    if (name == null) return;
    await ref.read(aiSettingsProvider.notifier).rename(profile.id, name);
  }

  Future<void> _remove(BuildContext context, WidgetRef ref, AiProfile profile) async {
    final l10n = AppLocalizations.of(context)!;
    final ok = await ZestConfirmDialog.show(
      context,
      tone: ZestDialogTone.destructive,
      title: l10n.aiProfileRemoveTitle(aiProfileShown(ref, profile)),
      body: l10n.aiProfileRemoveBody,
      confirmLabel: l10n.aiProfileRemove,
    );
    if (ok != true || ref.read(aiConversationProvider).running) return;
    final kind = ref.read(aiSettingsProvider).kind;
    if (!await ref.read(aiSettingsProvider.notifier).remove(profile.id)) return;
    // The conversation's provider went with it: what is open cannot go on with another.
    if (ref.read(aiSettingsProvider).kind != kind) ref.read(aiConversationProvider.notifier).clear();
  }
}

/// The narrowest a provider card is when the four share one row.
const double kAiProviderCardMin = 230;

/// The provider (5.2): four cards, all four in a row where each gets [kAiProviderCardMin] (a wide
/// settings window), else two to a row, else one (a narrow phone); never three and one alone.
class AiProviderChooser extends ConsumerWidget {
  const AiProviderChooser({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final chosen = aiProviderCardOf(ref.watch(aiSettingsProvider));
    return LayoutBuilder(builder: (context, box) {
      final room = box.maxWidth.isFinite ? box.maxWidth : 360.0;
      final across = room >= 4 * kAiProviderCardMin + 3 * 8
          ? 4
          : room >= 2 * 150 + 8
              ? 2
              : 1;
      // (Floored, so rounding never pushes the last card of a row onto the next.)
      final width = ((room - 8 * (across - 1)) / across).floorToDouble();
      final cards = [
        for (final card in AiProviderCard.values)
          SizedBox(
            width: width,
            child: _ProviderCard(
              key: ValueKey('ai-provider-card-${card.name}'),
              // The provider's mark where the set has it (OpenAI's is not in it: initials).
              mark: switch (card) {
                AiProviderCard.anthropic => const McpAppMark(markId: 'anthropic', size: 28),
                AiProviderCard.openai => const McpAppMark(initials: 'Op', size: 28),
                AiProviderCard.local => const McpAppMark(icon: LucideIcons.cpu, size: 28),
                AiProviderCard.custom => const McpAppMark(icon: LucideIcons.globe, size: 28),
              },
              title: switch (card) {
                AiProviderCard.anthropic => l10n.aiProviderAnthropic,
                AiProviderCard.openai => l10n.aiProviderOpenAi,
                AiProviderCard.local => l10n.aiProviderLocal,
                AiProviderCard.custom => l10n.aiProviderCompatible,
              },
              note: switch (card) {
                AiProviderCard.anthropic => l10n.aiProviderAnthropicNote,
                AiProviderCard.openai => l10n.aiProviderOpenAiNote,
                AiProviderCard.local => l10n.aiProviderLocalNote,
                AiProviderCard.custom => l10n.aiProviderCustomNote,
              },
              selected: card == chosen,
              onTap: () => unawaited(() async {
                await ref.read(aiSettingsProvider.notifier).chooseCard(card);
                final kind = ref.read(aiSettingsProvider).kind;
                final keyKept = (ref.read(aiKeyHintsProvider).valueOrNull ?? const {}).containsKey(kind);
                if (card == AiProviderCard.local || (card != chosen && keyKept)) {
                  await ref.read(aiConnectionsProvider.notifier).connect();
                }
              }()),
            ),
          ),
      ];
      // Each row as tall as its tallest card (5.5.4): a Wrap gave the four cards four heights and a
      // jagged bottom edge.
      return Column(
        key: const ValueKey('ai-provider'),
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (var i = 0; i < cards.length; i += across) ...[
            if (i > 0) const SizedBox(height: 8),
            IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (var j = i; j < i + across && j < cards.length; j++) ...[
                    if (j > i) const SizedBox(width: 8),
                    cards[j],
                  ],
                ],
              ),
            ),
          ],
        ],
      );
    });
  }
}

class _ProviderCard extends StatelessWidget {
  const _ProviderCard({
    super.key,
    required this.mark,
    required this.title,
    required this.note,
    required this.selected,
    required this.onTap,
  });

  final Widget mark;
  final String title;
  final String note;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Semantics(
        button: true,
        selected: selected,
        child: Material(
          color: selected ? AppColors.brandOrange.withValues(alpha: 0.08) : AppColors.v3Surface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
            side: BorderSide(
              color: selected ? AppColors.brandOrange : AppColors.v3BorderSubtle,
              width: selected ? 1.5 : 1,
            ),
          ),
          child: InkWell(
            borderRadius: BorderRadius.circular(10),
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 10, 10),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  mark,
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(title,
                            style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: AppColors.v3TextPrimary)),
                        const SizedBox(height: 2),
                        Text(note, style: TextStyle(fontSize: 11.5, height: 1.35, color: AppColors.v3TextSecondary)),
                      ],
                    ),
                  ),
                  if (selected) Icon(LucideIcons.checkCircle2, size: 15, color: AppColors.accentInk),
                ],
              ),
            ),
          ),
        ),
      );
}

/// A compatible service's address.
class AiAddressField extends ConsumerStatefulWidget {
  const AiAddressField({super.key});

  @override
  ConsumerState<AiAddressField> createState() => _AiAddressFieldState();
}

class _AiAddressFieldState extends ConsumerState<AiAddressField> {
  late final _controller = TextEditingController(text: ref.read(aiSettingsProvider).baseUrl);

  /// The addresses offered under the field: a local server's two, or OpenRouter's.
  static const _localPresets = [('Ollama', kAiOllamaBase), ('LM Studio', kAiLmStudioBase)];
  static const _customPresets = [('OpenRouter', kAiOpenRouterBase)];

  /// A preset chosen: its address, and the server there reached at once.
  void _use(String url) {
    _controller.text = url;
    setState(() {});
    unawaited(() async {
      await ref.read(aiSettingsProvider.notifier).setBaseUrl(url);
      await ref.read(aiConnectionsProvider.notifier).connect();
    }());
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    // A card or a preset changed the address: the field shows it.
    ref.listen(aiSettingsProvider.select((s) => s.baseUrl), (_, url) {
      if (url != _controller.text.trim() && aiAddressProblem(_controller.text) == null) {
        _controller.text = url;
        setState(() {});
      }
    });
    final text = _controller.text.trim();
    final bad = text.isNotEmpty && aiAddressProblem(text) != null;
    final presets =
        aiProviderCardOf(ref.watch(aiSettingsProvider)) == AiProviderCard.local ? _localPresets : _customPresets;
    // (At most 320 wide, and no wider than the page: a narrow phone has less.)
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 320),
          // Said by its name, in a node of its own: a phone's row folded its
          // title and help into the field, and the name was said twice.
          child: Semantics(label: l10n.aiAddressLabel, container: true, child: TextField(
            key: const ValueKey('ai-address'),
            controller: _controller,
            keyboardType: TextInputType.url,
            autocorrect: false,
            style: const TextStyle(fontSize: 13),
            decoration: InputDecoration(
              isDense: true,
              hintText: 'https://openrouter.ai/api',
              errorText: bad ? l10n.aiAddressBad : null,
              errorMaxLines: 3,
              border: const OutlineInputBorder(),
            ),
            onChanged: (v) {
              setState(() {});
              if (aiAddressProblem(v) == null) unawaited(ref.read(aiSettingsProvider.notifier).setBaseUrl(v));
            },
          )),
        ),
        const SizedBox(height: 6),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            for (final (name, url) in presets)
              ActionChip(
                key: ValueKey('ai-address-preset-$name'),
                visualDensity: VisualDensity.compact,
                label: Text(name, style: const TextStyle(fontSize: 12)),
                tooltip: url,
                onPressed: () => _use(url),
              ),
          ],
        ),
      ],
    );
  }
}

/// The key: pasted, kept in the keychain, and shown afterwards only by its last four characters.
class AiKeyField extends ConsumerStatefulWidget {
  const AiKeyField({super.key});

  @override
  ConsumerState<AiKeyField> createState() => _AiKeyFieldState();
}

class _AiKeyFieldState extends ConsumerState<AiKeyField> {
  final _controller = TextEditingController();
  bool _bad = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _save(AiProviderKind kind) async {
    final key = _controller.text;
    if (aiKeyProblem(key) != null) {
      setState(() => _bad = true);
      return;
    }
    await ref.read(aiKeyHintsProvider.notifier).save(kind, key);
    _controller.clear();
    if (mounted) setState(() => _bad = false);
    // One flow (5.2): the key is checked and the models listed with it, as Save is pressed.
    await ref.read(aiConnectionsProvider.notifier).connect();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final settings = ref.watch(aiSettingsProvider);
    final kind = settings.kind;
    final hint = (ref.watch(aiKeyHintsProvider).valueOrNull ?? const {})[kind];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        // A server on this computer or the person's network seldom asks for a key (5.2).
        if (aiProviderCardOf(settings) == AiProviderCard.local)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Text(l10n.aiKeyOptionalLocal,
                key: const ValueKey('ai-key-optional'),
                style: TextStyle(fontSize: 12.5, color: AppColors.v3TextSecondary)),
          ),
        // (Remove goes under the words where the two do not fit beside each other: a narrow phone.)
        Wrap(spacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
          Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(hint == null ? LucideIcons.keyRound : LucideIcons.check,
                size: 14, color: hint == null ? AppColors.v3TextTertiary : AppColors.v3Success),
            const SizedBox(width: 6),
            Flexible(
              child: Text(hint == null ? l10n.aiKeyNone : l10n.aiKeyKept(hint),
                  key: const ValueKey('ai-key-hint'), style: TextStyle(fontSize: 13, color: AppColors.v3TextPrimary)),
            ),
          ]),
          if (hint != null)
            TextButton(
              key: const ValueKey('ai-key-remove'),
              onPressed: () => ref.read(aiKeyHintsProvider.notifier).forget(kind),
              child: Text(l10n.aiKeyRemove),
            ),
        ]),
        const SizedBox(height: 6),
        Row(mainAxisSize: MainAxisSize.min, children: [
          // (At most 260 wide; on a narrow phone it gives way so the button beside it fits.)
          Flexible(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 260),
              child: Semantics(label: l10n.aiKeyLabel, child: TextField(
              key: const ValueKey('ai-key-input'),
              controller: _controller,
              obscureText: true,
              autocorrect: false,
              enableSuggestions: false,
              style: const TextStyle(fontSize: 13),
              decoration: InputDecoration(
                isDense: true,
                hintText: l10n.aiKeyFieldHint,
                errorText: _bad ? l10n.aiKeyNotAKey : null,
                errorMaxLines: 3,
                border: const OutlineInputBorder(),
              ),
              onSubmitted: (_) => _save(kind),
              )),
            ),
          ),
          const SizedBox(width: 8),
          ZestButton(
            key: const ValueKey('ai-key-save'),
            label: l10n.aiKeySave,
            icon: LucideIcons.lock,
            onPressed: () => _save(kind),
          ),
        ]),
      ],
    );
  }
}

/// The model, from the provider's own list: the one the last connection to this provider and address
/// gave (5.2: Save key, a local server chosen, or the Connection row's Check again).
class AiModelChooser extends ConsumerWidget {
  const AiModelChooser({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final settings = ref.watch(aiSettingsProvider);
    final key = aiConnectionKeyOf(settings);
    final models = ref.watch(aiConnectionsProvider)[key]?.models;
    final current = settings.model;
    if (models != null && models.isNotEmpty) {
      return ZestSelect<String>(
        key: const ValueKey('ai-model'),
        value: models.any((m) => m.id == current) ? current : null,
        hint: current.isEmpty ? l10n.aiModelPick : current,
        width: 260,
        searchHint: l10n.aiModelPick,
        items: [for (final m in models) ZestSelectItem(m.id, m.shownName, searchable: true)],
        onChanged: (id) => unawaited(ref.read(aiSettingsProvider.notifier).setModel(id)),
      );
    }
    if (settings.kind.typedAddress) {
      // A compatible service may list no models: its model's name is typed.
      return SizedBox(
        width: 260,
        child: Semantics(label: l10n.aiModelLabel, child: TextFormField(
          key: ValueKey('ai-model-typed-${settings.profileId}-${settings.kind.key}'),
          initialValue: current,
          autocorrect: false,
          style: const TextStyle(fontSize: 13),
          decoration: InputDecoration(isDense: true, hintText: l10n.aiModelPick, border: const OutlineInputBorder()),
          onChanged: (v) => unawaited(ref.read(aiSettingsProvider.notifier).setModel(v.trim())),
        )),
      );
    }
    return Text(current.isEmpty ? l10n.aiModelPick : current,
        key: const ValueKey('ai-model-current'), style: TextStyle(fontSize: 13, color: AppColors.v3TextPrimary));
  }
}

/// The connection (5.2, it was Test): whether the provider set up now was reached and how many models
/// it offers, or what went wrong with its code and Copy details; and Check again. Saving a key or
/// choosing a local server reaches it by itself.
class AiConnectionRow extends ConsumerWidget {
  const AiConnectionRow({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final key = aiConnectionKeyOf(ref.watch(aiSettingsProvider));
    final last = ref.watch(aiConnectionsProvider)[key];
    final running = ref.watch(aiConnectingProvider).contains(key);
    return Wrap(
      spacing: 8,
      runSpacing: 6,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        if (last?.models case final models?)
          Text(l10n.aiTestOk(models.length),
              key: const ValueKey('ai-test-ok'), style: TextStyle(fontSize: 13, color: AppColors.v3Success))
        else if (last?.failure case final failure?)
          AiFailureLine(failure)
        else if (!running)
          Text(l10n.aiConnectionNone,
              key: const ValueKey('ai-connection-none'), style: TextStyle(fontSize: 13, color: AppColors.v3TextSecondary)),
        ZestButton(
          key: const ValueKey('ai-test'),
          label: l10n.aiConnectionCheck,
          icon: LucideIcons.plug,
          variant: ZestButtonVariant.ghost,
          isLoading: running,
          onPressed: running ? null : () => unawaited(ref.read(aiConnectionsProvider.notifier).connect()),
        ),
      ],
    );
  }
}

/// A failure of the provider: what it means, its code, and Copy details (never the key).
class AiFailureLine extends StatelessWidget {
  const AiFailureLine(this.failure, {super.key});

  final AiFailure failure;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return Wrap(
      key: const ValueKey('ai-failure'),
      spacing: 6,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Text(aiFailureWords(l10n, failure), style: TextStyle(fontSize: 12.5, color: AppColors.v3Error)),
        CopyDetailsButton(detail: aiFailureDetails(failure, where: 'Settings > AI')),
      ],
    );
  }
}

/// What a failure says, with its code at the end.
String aiFailureWords(AppLocalizations l10n, AiFailure f) {
  final text = switch (f.kind) {
    AiFailureKind.keyRefused => l10n.aiFailKeyRefused,
    AiFailureKind.notFound => l10n.aiFailNotFound,
    AiFailureKind.badRequest => l10n.aiFailBadRequest,
    AiFailureKind.busy => l10n.aiFailBusy,
    AiFailureKind.serviceDown => l10n.aiFailServiceDown,
    AiFailureKind.unreachable => l10n.aiFailUnreachable,
    AiFailureKind.badAnswer => l10n.aiFailBadAnswer,
    AiFailureKind.addressRefused => l10n.aiFailAddress,
  };
  return '$text (${f.code.code})';
}

/// The hosts the AI may use (the "ZestSSH AI" scope, none at first) and Choose hosts.
class AiHostsRow extends ConsumerWidget {
  const AiHostsRow({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final scopes = ref.watch(mcpScopesProvider);
    final scope = scopes[kInAppAiName] ?? const HostScope.none();
    return Wrap(
      spacing: 8,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Text(mcpScopeWords(l10n, scope),
            key: const ValueKey('ai-hosts-words'), style: TextStyle(fontSize: 13, color: AppColors.v3TextPrimary)),
        TextButton(
          key: const ValueKey('ai-hosts-choose'),
          onPressed: () => showMcpScopeDialog(context, ref, kInAppAiName, name: kInAppAiName),
          child: Text(l10n.mcpScopeChoose),
        ),
      ],
    );
  }
}

/// Settings > AI on a phone (its own page; a computer's Settings has the same rows in its window).
class AiSettingsScreen extends ConsumerWidget {
  const AiSettingsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final settings = ref.watch(aiSettingsProvider);
    final access = aiHasAccess(settings, ref.watch(aiKeyHintsProvider).valueOrNull ?? const {});
    final several = ref.watch(aiProfilesProvider).length > 1;
    final profile = (l10n.aiProfileLabel, l10n.aiProfileDesc, const AiProfileBar());
    Widget row(String label, String? help, Widget child) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 10),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(label, style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: AppColors.v3TextPrimary)),
            if (help != null) ...[
              const SizedBox(height: 2),
              Text(help, style: TextStyle(fontSize: 12.5, height: 1.4, color: AppColors.v3TextSecondary)),
            ],
            const SizedBox(height: 8),
            child,
          ]),
        );
    return ResponsiveScaffold(
      title: l10n.settingsPageAi,
      maxWidth: isDesktopPlatform ? DesktopDimensions.settingsMaxWidth : 680,
      body: ListView(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        children: [
          Text(l10n.settingsPageAiDesc, style: TextStyle(fontSize: 13, height: 1.4, color: AppColors.v3TextSecondary)),
          // Which one is in use goes first once there are several; the way to a second one goes last.
          if (several) row(profile.$1, profile.$2, profile.$3),
          row(l10n.aiProviderLabel, null, const AiProviderChooser()),
          if (settings.kind.typedAddress) row(l10n.aiAddressLabel, l10n.aiAddressDesc, const AiAddressField()),
          row(l10n.aiKeyLabel, l10n.aiKeyDesc, const AiKeyField()),
          // (Nothing to check or choose from before there is a key or an address.)
          if (access) ...[
            row(l10n.aiConnectionLabel, l10n.aiConnectionDesc, const AiConnectionRow()),
            row(l10n.aiModelLabel, l10n.aiModelDesc, const AiModelChooser()),
          ],
          row(l10n.aiHostsLabel, l10n.aiHostsDesc, const AiHostsRow()),
          if (!several) row(profile.$1, profile.$2, profile.$3),
        ],
      ),
    );
  }
}
