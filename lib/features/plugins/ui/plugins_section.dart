import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:zestssh/features/orchards/rules/reveal_gate.dart';
import 'package:zestssh/features/plugins/plugin_providers.dart';
import 'package:zestssh/features/plugins/ui/plugins_page.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/purchase_providers.dart';
import 'package:zestssh/router/routes.dart';

/// The Plugins page with the app's own plugins, Marketplace and plan: a page
/// of the computer's shell ([titled]), or what is under the bar of a phone's.
///
/// The shell holds all of its pages at once, so nothing of this one is made,
/// and nothing asked of the Marketplace, before it is first [active].
class PluginsSection extends ConsumerStatefulWidget {
  const PluginsSection({super.key, this.titled = false, this.active = true});

  final bool titled;
  final bool active;

  @override
  ConsumerState<PluginsSection> createState() => _PluginsSectionState();
}

class _PluginsSectionState extends ConsumerState<PluginsSection> {
  var _opened = false;

  @override
  Widget build(BuildContext context) {
    _opened = _opened || widget.active;
    if (!_opened) return const SizedBox.shrink();
    // Where plugins are kept is known, then the page. Its key is the
    // runtime's: another account's plugins are another page.
    if (!ref.watch(pluginStorageReadyProvider).hasValue) {
      return const Center(child: CircularProgressIndicator(strokeWidth: 2));
    }
    final runtime = ref.watch(pluginRuntimeProvider);
    return PluginsPage(
      key: ObjectKey(runtime),
      runtime: runtime,
      marketplace: ref.watch(pluginMarketplaceProvider),
      approvalBridge: ref.watch(pluginUiApprovalBridgeProvider),
      blocklistSync: ref.watch(pluginBlocklistSyncProvider),
      loadPersonalHostCatalog: ref.watch(pluginPersonalHostCatalogLoaderProvider),
      onStartConsentOver: ref.watch(pluginConsentKeyResetProvider),
      verifyPerson: (context, plugin) {
        final l10n = AppLocalizations.of(context)!;
        return confirmItIsYou(context, ref,
            words: (
              reason: l10n.pluginsVerifyReason(plugin),
              pinBody: l10n.pluginsVerifyPin(plugin),
              confirm: l10n.pluginsGrantPermissionButton,
              refused: l10n.pluginsNotConfirmed,
            ),
            // A device with no lock of its own and an app without a PIN have nothing to check
            // with: the question just answered stands.
            noWay: true);
      },
      entitled: ref.watch(isProProvider),
      onUpgrade: () => context.push(Routes.upgrade),
      titled: widget.titled,
      active: widget.active,
    );
  }
}
