import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:xterm/xterm.dart';
import 'package:zestssh/features/snippets/save_snippet.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/settings_providers.dart';
import 'package:zestssh/providers/snippet_providers.dart';
import 'package:zestssh/services/clipboard_manager.dart';
import 'package:zestssh/services/dangerous_command_service.dart';
import 'package:zestssh/theme/app_colors.dart';
import 'package:zestssh/ui/screens/snippets/widgets/snippet_edit_dialog.dart';
import 'package:zestssh/ui/widgets/dangerous_command_dialog.dart';
import 'package:zestssh/ui/widgets/paste_question.dart';
import 'package:zestssh/ui/widgets/top_snackbar.dart';

// What a terminal's menu offers beside Copy and Paste, for each terminal with
// such a menu: the phone's (TerminalScreen) and a finger's on the large
// screen (showTerminalTouchMenu). They were the phone's alone (platform
// parity audit, November 2026).

/// The texts copied before, in a sheet: one picked is typed into [terminal]
/// as a paste is (asked first where the shell would run its lines as they
/// arrive, and where it looks dangerous). Said where there are none.
void showClipboardHistory(BuildContext context, WidgetRef ref, Terminal terminal) {
  final entries = ref.read(clipboardManagerProvider);
  if (entries.isEmpty) {
    showTopSnackBar(
      context,
      AppLocalizations.of(context)!.terminalClipboardHistoryEmpty,
    );
    return;
  }

  showModalBottomSheet(
    context: context,
    backgroundColor: AppColors.surface,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
    ),
    builder: (sheetContext) => Column(
      key: const ValueKey('clipboard-history-sheet'),
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          child: Row(
            children: [
              Icon(LucideIcons.clipboardPaste,
                  size: 18, color: AppColors.accentInk),
              const SizedBox(width: 8),
              Text(
                AppLocalizations.of(context)!.terminalClipboardHistory,
                style: const TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const Spacer(),
              TextButton(
                onPressed: () {
                  ref.read(clipboardManagerProvider.notifier).clear();
                  Navigator.pop(sheetContext);
                },
                child: Text(AppLocalizations.of(context)!.terminalClearAll),
              ),
            ],
          ),
        ),
        const Divider(height: 1),
        ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.of(context).size.height * 0.4,
          ),
          child: ListView.separated(
            shrinkWrap: true,
            itemCount: entries.length,
            separatorBuilder: (_, _) =>
                const Divider(height: 1, indent: 16),
            itemBuilder: (_, index) {
              final entry = entries[index];
              final preview = entry.text.length > 100
                  ? '${entry.text.substring(0, 100)}...'
                  : entry.text;
              return ListTile(
                dense: true,
                title: Text(
                  preview,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontFamily: 'JetBrainsMono',
                    fontSize: 12,
                  ),
                ),
                onTap: () async {
                  Navigator.pop(sheetContext);
                  // As a paste may type it, and asked first where the shell
                  // would run its lines as they arrive.
                  final text = Terminal.pasteable(entry.text);
                  if (text.isEmpty || !context.mounted) return;
                  // (The terminal's own context: the sheet's is gone with it.)
                  if (!await askBeforeLinesRun(context, terminal, text) || !context.mounted) return;
                  // Check for dangerous commands
                  if (ref.read(dangerousCommandProtectionProvider)) {
                    final dangers = DangerousCommandService.checkFilled(text);
                    if (dangers.isNotEmpty && context.mounted) {
                      final result = await showDangerousCommandDialog(
                        context,
                        command: text,
                        matches: dangers,
                        isPaste: true,
                      );
                      if (result.dontAskAgain) {
                        await ref
                            .read(settingsUpdaterProvider)
                            .setDangerousCommandProtection(false);
                      }
                      if (!result.proceed) return;
                    }
                  }
                  // Use paste() for bracketed paste mode support
                  terminal.paste(text);
                },
              );
            },
          ),
        ),
      ],
    ),
  );
}

/// [text] (a selection) as a new snippet: the snippet editor with it as the
/// command, where a label, a category and the rest are set before it is
/// saved. True once saved.
Future<bool> saveTextAsSnippet(BuildContext context, WidgetRef ref, String text) async {
  if (text.isEmpty) return false;

  // snippetCategoriesProvider is now a synchronous derived Provider
  // (live off snippetsProvider) - read it directly, no `.future`.
  final categories = ref.read(snippetCategoriesProvider);

  final result = await showSnippetEditDialog(
    context: context,
    existingCategories: categories,
    initialCommand: text.trim(),
  );

  if (result == null || !context.mounted) return false;
  final crud = ref.read(snippetCrudProvider);
  return saveSnippetSaying(
    context,
    name: result.label,
    added: true,
    write: () => crud.create(
      label: result.label,
      command: result.command,
      category: result.category,
      confirmBeforeRun: result.confirmBeforeRun,
      metadata: result.metadata,
    ),
  );
}
