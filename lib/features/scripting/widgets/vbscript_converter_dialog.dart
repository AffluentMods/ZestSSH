import 'package:flutter/material.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:zestssh/features/scripting/vbscript_converter_service.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/theme/zest_tokens.dart';
import 'package:zestssh/ui/widgets/zest_button.dart';
import 'package:zestssh/ui/widgets/zest_select.dart';

/// Side-by-side deterministic VBScript converter dialog for the Scripts page (6.0 plan items A6 + A8).
class VbScriptConverterDialog extends StatefulWidget {
  const VbScriptConverterDialog({
    super.key,
    required this.converter,
    this.initialSource = '',
    this.onUseConverted,
  });

  final VbScriptConverterService converter;
  final String initialSource;
  final void Function(String convertedCode, VbScriptTarget target)? onUseConverted;

  @override
  State<VbScriptConverterDialog> createState() => _VbScriptConverterDialogState();
}

class _VbScriptConverterDialogState extends State<VbScriptConverterDialog> {
  late final TextEditingController _inputCtrl;
  late final TextEditingController _outputCtrl;
  var _target = VbScriptTarget.javascript;
  var _busy = false;
  VbScriptConversionResult? _result;

  @override
  void initState() {
    super.initState();
    _inputCtrl = TextEditingController(text: widget.initialSource);
    _outputCtrl = TextEditingController();
    if (widget.initialSource.trim().isNotEmpty) {
      _runConvert();
    }
  }

  @override
  void dispose() {
    _inputCtrl.dispose();
    _outputCtrl.dispose();
    super.dispose();
  }

  Future<void> _runConvert() async {
    setState(() => _busy = true);
    final res = await widget.converter.convert(_inputCtrl.text, target: _target);
    if (!mounted) return;
    setState(() {
      _busy = false;
      _result = res;
      _outputCtrl.text = res.ok ? res.code : '';
    });
  }

  @override
  Widget build(BuildContext context) {
    final res = _result;
    final l10n = AppLocalizations.of(context);

    return Material(
      color: ZestTokens.surfaceRaised,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: ZestTokens.border),
      ),
      clipBehavior: Clip.antiAlias,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 920, maxHeight: 680),
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(LucideIcons.arrowLeftRight, color: ZestTokens.brand, size: 20),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  l10n?.vbScriptConverterTitle ?? 'Convert SecureCRT VBScript',
                  style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600, color: ZestTokens.textPrimary),
                ),
              ),
              ZestSelect<VbScriptTarget>(
                width: 170,
                value: _target,
                items: [
                  for (final tgt in VbScriptTarget.values) ZestSelectItem(tgt, tgt.label),
                ],
                onChanged: (v) {
                  setState(() => _target = v);
                  if (_inputCtrl.text.trim().isNotEmpty) _runConvert();
                },
              ),
              const SizedBox(width: 8),
              ZestButton(
                label: _busy
                    ? (l10n?.vbScriptConvertingButton ?? 'Converting...')
                    : (l10n?.vbScriptConvertButton ?? 'Convert'),
                variant: ZestButtonVariant.primary,
                onPressed: _busy ? null : _runConvert,
              ),
            ],
          ),
          const SizedBox(height: 12),
          Expanded(
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _inputCtrl,
                    maxLines: null,
                    expands: true,
                    textAlignVertical: TextAlignVertical.top,
                    style: const TextStyle(fontFamily: 'JetBrainsMono', fontSize: 12.5),
                    decoration: InputDecoration(
                      labelText: l10n?.vbScriptInputLabel ?? 'SecureCRT VBScript (.vbs)',
                      alignLabelWithHint: true,
                      border: const OutlineInputBorder(),
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: TextField(
                    controller: _outputCtrl,
                    readOnly: true,
                    maxLines: null,
                    expands: true,
                    textAlignVertical: TextAlignVertical.top,
                    style: const TextStyle(fontFamily: 'JetBrainsMono', fontSize: 12.5),
                    decoration: InputDecoration(
                      labelText: l10n?.vbScriptOutputLabel(_target.label) ?? 'Converted ${_target.label}',
                      alignLabelWithHint: true,
                      border: const OutlineInputBorder(),
                    ),
                  ),
                ),
              ],
            ),
          ),
          if (res != null && !res.ok) ...[
            const SizedBox(height: 10),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: ZestTokens.statusCritical.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: ZestTokens.statusCritical.withValues(alpha: 0.45)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (final e in res.errors)
                    Text(
                      'Line ${e.line} [${e.code}]: ${e.message} (${e.hint})',
                      style: TextStyle(fontSize: 12.5, color: ZestTokens.textPrimary),
                    ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 12),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              ZestButton(
                label: l10n?.close ?? 'Close',
                variant: ZestButtonVariant.ghost,
                onPressed: () => Navigator.of(context).maybePop(),
              ),
              const SizedBox(width: 10),
              ZestButton(
                label: l10n?.vbScriptUseInEditor ?? 'Use in script editor',
                variant: ZestButtonVariant.primary,
                onPressed: (res != null && res.ok && widget.onUseConverted != null)
                    ? () => widget.onUseConverted!(res.code, _target)
                    : null,
              ),
            ],
          ),
        ],
      ),
        ),
      ),
    );
  }
}
