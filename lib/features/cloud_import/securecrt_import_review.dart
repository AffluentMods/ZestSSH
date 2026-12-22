import 'package:flutter/material.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:zestssh/features/cloud_import/securecrt_import.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/theme/zest_tokens.dart';
import 'package:zestssh/ui/widgets/zest_dialog.dart';

/// User choices confirmed on the SecureCRT import review screen (6.0 plan item A1).
/// Every option here is applied directly to the imported hosts list.
class SecureCrtImportSelection {
  const SecureCrtImportSelection({
    required this.importPlainFtpAsFtps,
    required this.importSerialSessions,
    this.keepIdentityKeyReferences = false,
  });

  final bool importPlainFtpAsFtps;
  final bool importSerialSessions;

  /// Explicit consent required before storing Identity Filename path references in host notes (off by default).
  final bool keepIdentityKeyReferences;
}

/// The review of a SecureCRT export before its hosts are listed: what is taken only when chosen
/// (plain FTP as FTPS, where key files are), and what does not come over.
class SecureCrtImportReviewSheet extends StatefulWidget {
  const SecureCrtImportReviewSheet({
    super.key,
    required this.plan,
    required this.onConfirm,
    this.initialSelection,
  });

  final SecureCrtImportPlan plan;
  final ValueChanged<SecureCrtImportSelection> onConfirm;
  final SecureCrtImportSelection? initialSelection;

  @override
  State<SecureCrtImportReviewSheet> createState() => _SecureCrtImportReviewSheetState();
}

class _SecureCrtImportReviewSheetState extends State<SecureCrtImportReviewSheet> {
  // Plain FTP is NEVER silently upgraded to FTPS; user must explicitly opt in.
  late bool _importPlainFtpAsFtps;
  late bool _importSerialSessions;
  late bool _keepIdentityKeyReferences;

  @override
  void initState() {
    super.initState();
    final init = widget.initialSelection;
    _importPlainFtpAsFtps = init?.importPlainFtpAsFtps ?? false;
    _importSerialSessions = init?.importSerialSessions ?? true;
    _keepIdentityKeyReferences = init?.keepIdentityKeyReferences ?? false;
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.plan;
    final l10n = AppLocalizations.of(context)!;
    final withKeyFile = p.sessions.where((s) => s.identityKeyReference != null).length;
    final unmapped = p.sessions.expand((s) => s.unmappedFields).toSet().take(8).join(', ');
    final notes = [
      if (p.skippedEncryptedPasswords > 0) l10n.secureCrtNotePasswords(p.skippedEncryptedPasswords),
      if (p.maskedLogonActionCount > 0) l10n.secureCrtMaskPasswordsNote,
      if (p.vbScriptButtonCount > 0) l10n.secureCrtVbScriptButtonsNote(p.vbScriptButtonCount),
      if (p.skippedDeepFolders > 0) l10n.secureCrtNoteDeepFolders(kSecureCrtMaxDepth),
      if (p.hadEntities) l10n.secureCrtNoteEntities,
      if (unmapped.isNotEmpty) l10n.secureCrtUnmappedFields(unmapped),
    ];

    return ZestDialogShell(
      tone: ZestDialogTone.neutral,
      icon: LucideIcons.fileInput,
      title: l10n.secureCrtReviewTitle,
      subtitle: [
        l10n.secureCrtSessionsCount(p.sessions.length),
        if (p.serialCount > 0) l10n.secureCrtSerialCount(p.serialCount),
      ].join(', '),
      secondaryAction: (label: l10n.cancel, onPressed: () => zestDialogPop(context)),
      primaryAction: (
        label: l10n.secureCrtUseChoices,
        icon: null,
        onPressed: () => widget.onConfirm(
          SecureCrtImportSelection(
            importPlainFtpAsFtps: _importPlainFtpAsFtps,
            importSerialSessions: _importSerialSessions,
            keepIdentityKeyReferences: _keepIdentityKeyReferences,
          ),
        ),
      ),
      body: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (p.serialCount > 0)
            _choice(
              title: l10n.secureCrtImportSerial(p.serialCount),
              value: _importSerialSessions,
              onChanged: (v) => _importSerialSessions = v,
            ),
          if (p.plainFtpCount > 0)
            _choice(
              title: l10n.secureCrtImportPlainFtp(p.plainFtpCount),
              note: l10n.secureCrtImportPlainFtpNote,
              value: _importPlainFtpAsFtps,
              onChanged: (v) => _importPlainFtpAsFtps = v,
            ),
          if (withKeyFile > 0)
            _choice(
              title: l10n.secureCrtStoreKeyRefs(withKeyFile),
              note: l10n.secureCrtIdentityPathsConsent,
              value: _keepIdentityKeyReferences,
              onChanged: (v) => _keepIdentityKeyReferences = v,
            ),
          for (final note in notes)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Text(note, style: TextStyle(fontSize: 13, height: 1.45, color: ZestTokens.textSecondary)),
            ),
        ],
      ),
    );
  }

  Widget _choice({
    required String title,
    required bool value,
    required ValueChanged<bool> onChanged,
    String? note,
  }) =>
      CheckboxListTile(
        contentPadding: EdgeInsets.zero,
        controlAffinity: ListTileControlAffinity.leading,
        value: value,
        onChanged: (v) => setState(() => onChanged(v ?? false)),
        title: Text(title, style: TextStyle(color: ZestTokens.textPrimary, fontSize: 14)),
        subtitle: note == null
            ? null
            : Text(note, style: TextStyle(color: ZestTokens.textSecondary, fontSize: 12.5, height: 1.4)),
      );
}
