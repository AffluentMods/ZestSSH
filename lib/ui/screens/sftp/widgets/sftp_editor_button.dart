import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/theme/app_colors.dart';
import 'package:zestssh/ui/screens/editor/editor_workspace.dart' show editorWorkspaceProvider;
import 'package:zestssh/ui/screens/editor/text_editor_screen.dart' show showEditorTabs;

/// The way back to the editor from the file screen: "Editor (N)", N the files open in
/// the editor on every host (the count the top bar's editor tab shows), while there are any; pressed,
/// the editor shows again with the tab that was in front last, the way the editor's tab and the status
/// bar's chip show it ([showEditorTabs]). Nothing while no file is open. [compact]: its icon alone,
/// the words its tooltip (the file screen's folded rail).
class SftpEditorButton extends ConsumerWidget {
  const SftpEditorButton({super.key, this.compact = false});

  final bool compact;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final files = ref.watch(editorWorkspaceProvider.select((w) => w.length));
    if (files == 0) return const SizedBox.shrink();
    final l10n = AppLocalizations.of(context)!;
    final label = l10n.sftpEditorButton(files);
    void show() => showEditorTabs(context);
    if (compact) {
      return IconButton(
        key: const ValueKey('sftp-editor-button'),
        tooltip: '$label\n${l10n.editorShowEditor}',
        icon: const Icon(LucideIcons.fileCode, size: 15),
        color: AppColors.textSecondary,
        visualDensity: VisualDensity.compact,
        onPressed: show,
      );
    }
    return Tooltip(
      message: l10n.editorShowEditor,
      child: TextButton.icon(
        key: const ValueKey('sftp-editor-button'),
        onPressed: show,
        icon: const Icon(LucideIcons.fileCode, size: 15),
        label: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
        style: TextButton.styleFrom(
          foregroundColor: AppColors.textSecondary,
          visualDensity: VisualDensity.compact,
          textStyle: const TextStyle(fontFamily: 'GeistSans', fontSize: 12.5, fontWeight: FontWeight.w500),
        ),
      ),
    );
  }
}
