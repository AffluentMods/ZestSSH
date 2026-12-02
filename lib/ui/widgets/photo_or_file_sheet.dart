import 'dart:math' as math;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/theme/zest_tokens.dart';
import 'package:zestssh/ui/widgets/zest_sheet.dart';

/// A photo or a file: the sheet a phone or a tablet shows before its picker,
/// whose files alone show no Photos on an iPhone or iPad. [title] says what
/// the pick is for (the terminal's Send to the server, SFTP's upload);
/// [explain], where given, says more under it. Null where it is put away.
Future<FileType?> askPhotoOrFile(BuildContext context, {required String title, String? explain}) {
  final l10n = AppLocalizations.of(context)!;
  return showZestSheet<FileType>(
    context: context,
    child: ZestSheetFrame(
      child: Column(
        key: const ValueKey('send-file-sheet'),
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 4),
            child: Text(title,
                style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600, color: ZestTokens.textPrimary)),
          ),
          if (explain != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: Text(explain,
                  style: TextStyle(fontSize: 13, height: 1.4, color: ZestTokens.textSecondary)),
            ),
          for (final (type, icon, label) in [
            (FileType.image, LucideIcons.image, l10n.sendFileChoosePhoto),
            (FileType.any, LucideIcons.file, l10n.sendFileChooseFile),
          ])
            Builder(
              builder: (context) => ListTile(
                key: ValueKey('send-file-${type.name}'),
                minTileHeight: 52,
                leading: Icon(icon, color: ZestTokens.textSecondary),
                title: Text(label, style: TextStyle(color: ZestTokens.textPrimary)),
                onTap: () => Navigator.pop(context, type),
              ),
            ),
          SizedBox(height: math.max(8, MediaQuery.paddingOf(context).bottom)),
        ],
      ),
    ),
  );
}
