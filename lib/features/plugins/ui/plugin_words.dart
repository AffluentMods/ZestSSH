import 'package:zestssh/features/plugins/plugin_manifest.dart';
import 'package:zestssh/features/plugins/plugin_schema.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';

/// What the person reads of a permission, in the app's language. The words in
/// [PluginPermission] itself are the ones of the documents for authors.
extension PluginPermissionWords on PluginPermission {
  String titleIn(AppLocalizations l10n) => switch (this) {
        PluginPermission.hostsRead => l10n.pluginsPermHostsRead,
        PluginPermission.commandsRun => l10n.pluginsPermCommandsRun,
        PluginPermission.terminalRead => l10n.pluginsPermTerminalRead,
        PluginPermission.sftpWrite => l10n.pluginsPermSftpWrite,
        PluginPermission.portsManage => l10n.pluginsPermPortsManage,
        PluginPermission.network => l10n.pluginsPermNetwork,
        PluginPermission.hostsWrite => l10n.pluginsPermHostsWrite,
        PluginPermission.keysManage => l10n.pluginsPermKeysManage,
      };

  /// What it lets a plugin do, said before it is given. The three this version
  /// does not carry out cannot be given: their own words are never asked.
  String warningIn(AppLocalizations l10n) => switch (this) {
        PluginPermission.hostsRead => l10n.pluginsWarnHostsRead,
        PluginPermission.commandsRun => l10n.pluginsWarnCommandsRun,
        PluginPermission.terminalRead => l10n.pluginsWarnTerminalRead,
        PluginPermission.network => l10n.pluginsWarnNetwork,
        PluginPermission.hostsWrite => l10n.pluginsWarnHostsWrite,
        PluginPermission.sftpWrite || PluginPermission.portsManage || PluginPermission.keysManage => warning,
      };
}

extension PluginTrustTierWords on PluginTrustTier {
  String labelIn(AppLocalizations l10n) => switch (this) {
        PluginTrustTier.official => l10n.pluginsTierOfficial,
        PluginTrustTier.verified => l10n.pluginsTierVerified,
        PluginTrustTier.unverified => l10n.pluginsTierUnverified,
        PluginTrustTier.sideload => l10n.pluginsTierLocalFile,
      };
}
