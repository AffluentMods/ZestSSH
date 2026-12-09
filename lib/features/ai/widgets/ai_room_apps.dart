import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:zestssh/features/mcp/widgets/mcp_settings_parts.dart' show McpActivityList, McpAppsList, McpStatusText;
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/settings_jump_provider.dart';
import 'package:zestssh/theme/app_colors.dart';
import 'package:zestssh/ui/widgets/zest_section_header.dart';

/// The AI room's two tabs (5.2, a computer only: other AI apps reach ZestSSH on a computer).
enum AiRoomTab { chat, apps }

/// The tab the AI room shows; kept while the app runs, so the room opens again where it was.
final aiRoomTabProvider = StateProvider<AiRoomTab>((_) => AiRoomTab.chat);

/// Chat and AI apps, under the room's header.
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

/// The AI apps tab: whether the server listens, the person's AI apps (hosts, Read only, Remove, Add)
/// and what they did, the same parts as Settings > AI apps, which its button opens (the port and the
/// switch are there).
class AiRoomApps extends ConsumerWidget {
  const AiRoomApps({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    return ListView(
      key: const ValueKey('ai-room-apps'),
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 16),
      children: [
        Row(
          children: [
            const Expanded(child: McpStatusText()),
            TextButton(
              key: const ValueKey('ai-room-apps-settings'),
              onPressed: () => jumpToDesktopSettings(ref, SettingsJumpTarget.aiApps),
              child: Text(l10n.settingsTitle),
            ),
          ],
        ),
        const SizedBox(height: 8),
        const McpAppsList(),
        Padding(
          padding: const EdgeInsets.only(top: 8, bottom: 8),
          child: ZestSectionHeader(label: l10n.mcpActivityLabel),
        ),
        const McpActivityList(),
      ],
    );
  }
}
