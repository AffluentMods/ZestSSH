import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:zestssh/features/ai/ai_provider.dart';
import 'package:zestssh/features/ai/ai_settings.dart';
import 'package:zestssh/features/mcp/mcp_protocol.dart' show kInAppAiName;
import 'package:zestssh/features/mcp/mcp_scopes.dart';
import 'package:zestssh/features/mcp/widgets/mcp_settings_parts.dart' show mcpScopeWords, showMcpScopeDialog;
import 'package:zestssh/features/scripting/host_scope.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/theme/app_colors.dart';
import 'package:zestssh/theme/desktop_dimensions.dart';
import 'package:zestssh/ui/widgets/copy_details_button.dart';
import 'package:zestssh/ui/widgets/locked_feature_view.dart';
import 'package:zestssh/ui/widgets/responsive_scaffold.dart';
import 'package:zestssh/ui/widgets/zest_button.dart';
import 'package:zestssh/ui/widgets/zest_select.dart';
import 'package:zestssh/utils/platform_utils.dart';
import 'package:zestssh/providers/purchase_providers.dart' show isProProvider;

// The parts of Settings > AI (5.0): the provider, a compatible service's address, the key (pasted into
// the keychain, shown afterwards only by its last four characters), the model from the provider's own
// list, a Test, and the hosts the AI may use (the "ZestSSH AI" scope). Free users see the page with
// made-up examples and the upgrade ([AiLockedView]).

/// The provider.
class AiProviderChooser extends ConsumerWidget {
  const AiProviderChooser({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final kind = ref.watch(aiSettingsProvider).kind;
    return ZestSelect<AiProviderKind>(
      key: const ValueKey('ai-provider'),
      value: kind,
      items: [
        for (final k in AiProviderKind.values)
          ZestSelectItem(
            k,
            switch (k) {
              AiProviderKind.anthropic => l10n.aiProviderAnthropic,
              AiProviderKind.openai => l10n.aiProviderOpenAi,
              AiProviderKind.compatible => l10n.aiProviderCompatible,
            },
          ),
      ],
      onChanged: (k) => unawaited(ref.read(aiSettingsProvider.notifier).setKind(k)),
    );
  }
}

/// A compatible service's address.
class AiAddressField extends ConsumerStatefulWidget {
  const AiAddressField({super.key});

  @override
  ConsumerState<AiAddressField> createState() => _AiAddressFieldState();
}

class _AiAddressFieldState extends ConsumerState<AiAddressField> {
  late final _controller = TextEditingController(text: ref.read(aiSettingsProvider).baseUrl);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final text = _controller.text.trim();
    final bad = text.isNotEmpty && aiAddressProblem(text) != null;
    return SizedBox(
      width: 320,
      child: TextField(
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
      ),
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
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final kind = ref.watch(aiSettingsProvider).kind;
    final hint = (ref.watch(aiKeyHintsProvider).valueOrNull ?? const {})[kind];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(hint == null ? LucideIcons.keyRound : LucideIcons.check,
              size: 14, color: hint == null ? AppColors.v3TextTertiary : AppColors.v3Success),
          const SizedBox(width: 6),
          Text(hint == null ? l10n.aiKeyNone : l10n.aiKeyKept(hint),
              key: const ValueKey('ai-key-hint'), style: TextStyle(fontSize: 13, color: AppColors.v3TextPrimary)),
          if (hint != null) ...[
            const SizedBox(width: 8),
            TextButton(
              key: const ValueKey('ai-key-remove'),
              onPressed: () => ref.read(aiKeyHintsProvider.notifier).forget(kind),
              child: Text(l10n.aiKeyRemove),
            ),
          ],
        ]),
        const SizedBox(height: 6),
        Row(mainAxisSize: MainAxisSize.min, children: [
          SizedBox(
            width: 260,
            child: TextField(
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

/// The model, from the provider's own list (loaded on request: it needs the key).
class AiModelChooser extends ConsumerStatefulWidget {
  const AiModelChooser({super.key});

  @override
  ConsumerState<AiModelChooser> createState() => _AiModelChooserState();
}

class _AiModelChooserState extends ConsumerState<AiModelChooser> {
  List<AiModelInfo>? _models;
  AiFailure? _failure;
  bool _loading = false;
  AiProviderKind? _loadedFor;

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _failure = null;
    });
    final settings = ref.read(aiSettingsProvider);
    try {
      final client = await aiClientFor(settings, ref.read(aiKeyStoreProvider), ref.read(aiClientFactoryProvider));
      final models = await client.models();
      if (!mounted) return;
      setState(() {
        _models = models;
        _loadedFor = settings.kind;
      });
    } on AiFailure catch (f) {
      if (mounted) setState(() => _failure = f);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final settings = ref.watch(aiSettingsProvider);
    final models = _loadedFor == settings.kind ? _models : null;
    final current = settings.model;
    return Wrap(
      spacing: 8,
      runSpacing: 6,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        if (models != null && models.isNotEmpty)
          ZestSelect<String>(
            key: const ValueKey('ai-model'),
            value: models.any((m) => m.id == current) ? current : null,
            hint: current.isEmpty ? l10n.aiModelPick : current,
            width: 260,
            searchHint: l10n.aiModelPick,
            items: [for (final m in models) ZestSelectItem(m.id, m.shownName, searchable: true)],
            onChanged: (id) => unawaited(ref.read(aiSettingsProvider.notifier).setModel(id)),
          )
        else if (settings.kind.typedAddress)
          // A compatible service may list no models: its model's name is typed.
          SizedBox(
            width: 220,
            child: TextFormField(
              key: ValueKey('ai-model-typed-${settings.kind.key}'),
              initialValue: current,
              autocorrect: false,
              style: const TextStyle(fontSize: 13),
              decoration: InputDecoration(isDense: true, hintText: l10n.aiModelPick, border: const OutlineInputBorder()),
              onChanged: (v) => unawaited(ref.read(aiSettingsProvider.notifier).setModel(v.trim())),
            ),
          )
        else
          Text(current.isEmpty ? l10n.aiModelPick : current,
              key: const ValueKey('ai-model-current'), style: TextStyle(fontSize: 13, color: AppColors.v3TextPrimary)),
        ZestButton(
          key: const ValueKey('ai-model-load'),
          label: l10n.aiModelLoad,
          icon: LucideIcons.refreshCw,
          variant: ZestButtonVariant.ghost,
          isLoading: _loading,
          onPressed: _loading ? null : _load,
        ),
        if (_failure != null) AiFailureLine(_failure!),
      ],
    );
  }
}

/// Test: the provider's model list with the key, which sends nothing of the person's.
class AiTestButton extends ConsumerStatefulWidget {
  const AiTestButton({super.key});

  @override
  ConsumerState<AiTestButton> createState() => _AiTestButtonState();
}

class _AiTestButtonState extends ConsumerState<AiTestButton> {
  bool _running = false;
  int? _ok;
  AiFailure? _failure;

  Future<void> _test() async {
    setState(() {
      _running = true;
      _ok = null;
      _failure = null;
    });
    try {
      final client = await aiClientFor(
          ref.read(aiSettingsProvider), ref.read(aiKeyStoreProvider), ref.read(aiClientFactoryProvider));
      final models = await client.models();
      if (mounted) setState(() => _ok = models.length);
    } on AiFailure catch (f) {
      if (mounted) setState(() => _failure = f);
    } finally {
      if (mounted) setState(() => _running = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return Wrap(
      spacing: 8,
      runSpacing: 6,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        ZestButton(
          key: const ValueKey('ai-test'),
          label: l10n.aiTestButton,
          icon: LucideIcons.plug,
          isLoading: _running,
          onPressed: _running ? null : _test,
        ),
        if (_ok != null)
          Text(l10n.aiTestOk(_ok!), key: const ValueKey('ai-test-ok'), style: TextStyle(fontSize: 13, color: AppColors.v3Success)),
        if (_failure != null) AiFailureLine(_failure!),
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

/// The AI's page for the free plan: the panel with a made-up conversation, faded, behind the upgrade.
class AiLockedView extends StatelessWidget {
  const AiLockedView({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return LockedFeatureView(
      key: const ValueKey('ai-locked'),
      icon: LucideIcons.sparkles,
      title: l10n.aiLockedTitle,
      benefits: [
        LockedFeatureBenefit(LucideIcons.messageSquare, l10n.aiLockedBenefit1),
        LockedFeatureBenefit(LucideIcons.shieldCheck, l10n.aiLockedBenefit2),
        LockedFeatureBenefit(LucideIcons.keyRound, l10n.aiLockedBenefit3),
      ],
      preview: const _DemoConversation(),
    );
  }
}

/// A made-up conversation: a question, a command card waiting for an answer, and an answer. Nothing in
/// it is anyone's: web-01 and its numbers are invented.
class _DemoConversation extends StatelessWidget {
  const _DemoConversation();

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final text = TextStyle(fontSize: 13, height: 1.45, color: AppColors.v3TextPrimary);
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Align(
            alignment: Alignment.centerRight,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(color: AppColors.v3Elevated, borderRadius: BorderRadius.circular(10)),
              child: Text(l10n.aiDemoQuestion, style: text),
            ),
          ),
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: AppColors.v3Background,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: AppColors.v3AccentPrimary.withValues(alpha: 0.6)),
            ),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Icon(LucideIcons.helpCircle, size: 14, color: AppColors.v3Warning),
                const SizedBox(width: 8),
                Expanded(child: Text(l10n.aiToolRunCommand, style: text.copyWith(fontWeight: FontWeight.w600))),
                Text(l10n.aiToolAsking, style: TextStyle(fontSize: 11, color: AppColors.v3Warning)),
              ]),
              const SizedBox(height: 6),
              Text('uptime && ps -eo pcpu,comm --sort=-pcpu | head -5',
                  style: TextStyle(fontFamily: 'JetBrainsMono', fontSize: 12, color: AppColors.v3TextSecondary)),
              const SizedBox(height: 8),
              Row(children: [
                ZestButton(label: l10n.mcpRunAllow, icon: LucideIcons.check, variant: ZestButtonVariant.primary, onPressed: () {}),
                const SizedBox(width: 8),
                ZestButton(label: l10n.mcpDeny, icon: LucideIcons.x, onPressed: () {}),
              ]),
            ]),
          ),
          const SizedBox(height: 12),
          Text(l10n.aiDemoAnswer, style: text),
        ],
      ),
    );
  }
}

/// Settings > AI on a phone (its own page; a computer's Settings has the same rows in its window).
class AiSettingsScreen extends ConsumerWidget {
  const AiSettingsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final squeezed = ref.watch(isProProvider);
    final kind = ref.watch(aiSettingsProvider).kind;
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
      body: !squeezed
          ? const AiLockedView()
          : ListView(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              children: [
                Text(l10n.settingsPageAiDesc, style: TextStyle(fontSize: 13, height: 1.4, color: AppColors.v3TextSecondary)),
                row(l10n.aiProviderLabel, l10n.aiProviderDesc, const AiProviderChooser()),
                if (kind.typedAddress) row(l10n.aiAddressLabel, l10n.aiAddressDesc, const AiAddressField()),
                row(l10n.aiKeyLabel, l10n.aiKeyDesc, const AiKeyField()),
                row(l10n.aiModelLabel, l10n.aiModelDesc, const AiModelChooser()),
                row(l10n.aiTestLabel, l10n.aiTestDesc, const AiTestButton()),
                row(l10n.aiHostsLabel, l10n.aiHostsDesc, const AiHostsRow()),
              ],
            ),
    );
  }
}
