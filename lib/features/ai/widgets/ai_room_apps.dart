import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:zestssh/features/mcp/mcp_service.dart';
import 'package:zestssh/features/mcp/widgets/mcp_settings_parts.dart'
    show McpActivityList, McpAppsList, McpStatusText, mcpActivityProvider;
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/settings_jump_provider.dart';
import 'package:zestssh/theme/app_colors.dart';
import 'package:zestssh/ui/widgets/zest_section_header.dart';
import 'package:zestssh/ui/widgets/zest_switch.dart';

/// The AI room's two tabs (5.2, a computer only: other AI apps reach ZestSSH on a computer).
enum AiRoomTab { chat, apps }

/// The tab the AI room shows; kept while the app runs, so the room opens again where it was.
final aiRoomTabProvider = StateProvider<AiRoomTab>((_) => AiRoomTab.chat);

/// Chat and MCP server, at the top of the room.
class AiRoomTabs extends ConsumerWidget {
  const AiRoomTabs({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final tab = ref.watch(aiRoomTabProvider);
    Widget one(AiRoomTab t, String label) => _Tab(
          key: ValueKey('ai-room-tab-${t.name}'),
          label: label,
          selected: tab == t,
          onTap: () => ref.read(aiRoomTabProvider.notifier).state = t,
        );
    return Container(
      decoration: BoxDecoration(border: Border(bottom: BorderSide(color: AppColors.v3BorderSubtle))),
      padding: const EdgeInsets.symmetric(horizontal: 6),
      child: Row(
        children: [
          one(AiRoomTab.chat, l10n.aiRoomTabChat),
          one(AiRoomTab.apps, l10n.settingsPageMcp),
        ],
      ),
    );
  }
}

class _Tab extends StatelessWidget {
  const _Tab({super.key, required this.label, required this.selected, required this.onTap});

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Semantics(
        button: true,
        selected: selected,
        child: InkWell(
          onTap: onTap,
          child: Container(
            padding: const EdgeInsets.fromLTRB(10, 8, 10, 6),
            decoration: BoxDecoration(
              border: Border(
                bottom: BorderSide(color: selected ? AppColors.brandOrange : Colors.transparent, width: 2),
              ),
            ),
            child: Text(
              label,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                color: selected ? AppColors.v3TextPrimary : AppColors.v3TextSecondary,
              ),
            ),
          ),
        ),
      );
}

/// The MCP server tab: its switch with where it listens (or what turning it on is for), the person's
/// AI apps (hosts, Read only, Remove, Add) and what they did, once they did something; the same parts
/// as Settings > AI > MCP server, which its button opens (the port is there).
class AiRoomApps extends ConsumerWidget {
  const AiRoomApps({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final on = ref.watch(mcpEnabledProvider);
    final off = ref.watch(mcpServerProvider) is McpOff;
    final did = ref.watch(mcpActivityProvider).valueOrNull?.isNotEmpty ?? false;
    return ListView(
      key: const ValueKey('ai-room-apps'),
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 16),
      children: [
        Container(
          padding: const EdgeInsets.fromLTRB(14, 10, 12, 12),
          decoration: BoxDecoration(
            color: AppColors.v3Surface,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: AppColors.v3BorderSubtle),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      l10n.mcpSwitch,
                      style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: AppColors.v3TextPrimary),
                    ),
                  ),
                  const SizedBox(width: 12),
                  ZestSwitch(
                    key: const ValueKey('ai-room-mcp-switch'),
                    value: on,
                    semanticLabel: l10n.mcpSwitch,
                    onChanged: (v) => ref.read(mcpEnabledProvider.notifier).set(v),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              if (off)
                Text(
                  l10n.mcpRoomOffNote,
                  key: const ValueKey('ai-room-mcp-off'),
                  style: TextStyle(fontSize: 12.5, height: 1.45, color: AppColors.v3TextSecondary),
                )
              else
                const McpStatusText(),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.only(top: 16, bottom: 8),
          child: ZestSectionHeader(label: l10n.mcpAppsLabel),
        ),
        const McpAppsList(),
        if (did) ...[
          Padding(
            padding: const EdgeInsets.only(top: 16, bottom: 8),
            child: ZestSectionHeader(label: l10n.mcpActivityLabel),
          ),
          const McpActivityList(),
        ],
        const SizedBox(height: 8),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: TextButton.icon(
            key: const ValueKey('ai-room-apps-settings'),
            onPressed: () => jumpToDesktopSettings(ref, SettingsJumpTarget.aiApps),
            icon: const Icon(LucideIcons.settings, size: 14),
            label: Text(l10n.settingsTitle),
          ),
        ),
      ],
    );
  }
}
