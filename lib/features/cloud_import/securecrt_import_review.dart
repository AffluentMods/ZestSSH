import 'package:flutter/material.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:zestssh/features/cloud_import/securecrt_import.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/theme/zest_tokens.dart';
import 'package:zestssh/ui/widgets/zest_button.dart';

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

/// Review screen for a parsed [SecureCrtImportPlan], surfacing plain-FTP opt-in, local serial
/// selection, consent-only key references, masked logon-action password notes, and `.vbs` refs.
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
    final l10n = AppLocalizations.of(context);

    return Material(
      color: ZestTokens.surfaceRaised,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: ZestTokens.border),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 640),
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(LucideIcons.fileInput, color: ZestTokens.brand, size: 20),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        l10n?.secureCrtReviewTitle ?? 'Review SecureCRT import',
                        style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600, color: ZestTokens.textPrimary),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    _statChip(l10n?.secureCrtSessionsCount(p.sessions.length) ?? '${p.sessions.length}'),
                    if (p.serialCount > 0)
                      _statChip(l10n?.secureCrtSerialCount(p.serialCount) ?? '${p.serialCount}'),
                  ],
                ),
                if (p.warnings.isNotEmpty) ...[
                  const SizedBox(height: 14),
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: ZestTokens.statusWarning.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: ZestTokens.statusWarning.withValues(alpha: 0.4)),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        for (final w in p.warnings)
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 2),
                            child: Text(w, style: TextStyle(fontSize: 13, color: ZestTokens.textPrimary)),
                          ),
                      ],
                    ),
                  ),
                ],
                if (p.maskedLogonActionCount > 0) ...[
                  const SizedBox(height: 10),
                  Text(
                    l10n?.secureCrtMaskPasswordsNote ??
                        'Plaintext secrets from logon actions are masked and never imported into scripts or host notes.',
                    style: TextStyle(color: ZestTokens.textSecondary, fontSize: 12.5),
                  ),
                ],
                if (p.sessions.any((s) => s.identityKeyReference != null))
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    value: _keepIdentityKeyReferences,
                    onChanged: (v) => setState(() => _keepIdentityKeyReferences = v ?? false),
                    title: Text(
                      l10n?.secureCrtStoreKeyRefs(p.sessions.where((s) => s.identityKeyReference != null).length) ??
                          'Store key file path references (${p.sessions.where((s) => s.identityKeyReference != null).length} session(s))',
                      style: TextStyle(color: ZestTokens.textPrimary, fontSize: 13.5),
                    ),
                    subtitle: Text(
                      l10n?.secureCrtIdentityPathsConsent ??
                          'Off by default. ZestSSH never reads or copies private key files automatically during import.',
                      style: TextStyle(color: ZestTokens.textSecondary, fontSize: 12),
                    ),
                  ),
                if (p.sessions.any((s) => s.unmappedFields.isNotEmpty)) ...[
                  const SizedBox(height: 8),
                  Builder(
                    builder: (_) {
                      final unmapped = p.sessions.expand((s) => s.unmappedFields).toSet().take(8).join(', ');
                      return Text(
                        l10n?.secureCrtUnmappedFields(unmapped) ??
                            'Unmapped SecureCRT fields (left untouched): $unmapped',
                        style: TextStyle(fontSize: 12.5, color: ZestTokens.textSecondary),
                      );
                    },
                  ),
                ],
                if (p.vbScriptButtonCount > 0) ...[
                  const SizedBox(height: 8),
                  Text(
                    l10n?.secureCrtVbScriptButtonsNote(p.vbScriptButtonCount) ??
                        '${p.vbScriptButtonCount} button(s) reference a .vbs script (stored as reference only; open the VBScript Converter in Scripts to convert).',
                    style: TextStyle(fontSize: 13, color: ZestTokens.textSecondary),
                  ),
                ],
                const SizedBox(height: 14),
                if (p.plainFtpCount > 0)
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    value: _importPlainFtpAsFtps,
                    onChanged: (v) => setState(() => _importPlainFtpAsFtps = v ?? false),
                    title: Text(
                      l10n?.secureCrtImportPlainFtp(p.plainFtpCount) ??
                          'Import ${p.plainFtpCount} plain FTP session(s) as FTPS',
                      style: TextStyle(color: ZestTokens.textPrimary, fontSize: 13.5),
                    ),
                    subtitle: Text(
                      l10n?.secureCrtImportPlainFtpNote ?? 'Off by default so plain FTP is never silently upgraded.',
                      style: TextStyle(color: ZestTokens.textSecondary, fontSize: 12),
                    ),
                  ),
                if (p.serialCount > 0)
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    value: _importSerialSessions,
                    onChanged: (v) => setState(() => _importSerialSessions = v ?? true),
                    title: Text(
                      l10n?.secureCrtImportSerial(p.serialCount) ?? 'Import ${p.serialCount} local serial session(s)',
                      style: TextStyle(color: ZestTokens.textPrimary, fontSize: 13.5),
                    ),
                  ),
                const SizedBox(height: 16),
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    ZestButton(
                      label: l10n?.cancel ?? 'Cancel',
                      variant: ZestButtonVariant.ghost,
                      onPressed: () => Navigator.of(context).maybePop(),
                    ),
                    const SizedBox(width: 10),
                    ZestButton(
                      label: l10n?.secureCrtImportSessions ?? 'Import selected',
                      variant: ZestButtonVariant.primary,
                      onPressed: () => widget.onConfirm(
                        SecureCrtImportSelection(
                          importPlainFtpAsFtps: _importPlainFtpAsFtps,
                          importSerialSessions: _importSerialSessions,
                          keepIdentityKeyReferences: _keepIdentityKeyReferences,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _statChip(String label) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          color: ZestTokens.surfaceChip,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: ZestTokens.border),
        ),
        child: Text(label, style: TextStyle(fontSize: 12.5, color: ZestTokens.textPrimary)),
      );
}
