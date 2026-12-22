import 'package:flutter/material.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:zestssh/features/scripting/vbscript_converter_service.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/theme/zest_tokens.dart';
import 'package:zestssh/ui/widgets/zest_button.dart';
import 'package:zestssh/ui/widgets/zest_dialog.dart';
import 'package:zestssh/ui/widgets/zest_select.dart';

/// Opens the converter with [source] in it. [onUse] is given what it converted, once the person takes it, with
/// the converter closed.
Future<void> showVbScriptConverter(
  BuildContext context, {
  String source = '',
  required void Function(String code, VbScriptTarget target) onUse,
}) =>
    showZestModal<void>(
      context: context,
      size: ZestModalSize.large,
      child: Builder(
        builder: (dialogCtx) => VbScriptConverterDialog(
          converter: VbScriptConverterService(),
          initialSource: source,
          onUseConverted: (code, target) {
            Navigator.of(dialogCtx).pop();
            onUse(code, target);
          },
        ),
      ),
    );

/// Under this width the converter's input stands over its output.
const _kNarrowUnder = 640.0;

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
    _converting = _inputCtrl.text;
    _inputCtrl.addListener(_inputChanged);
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

  /// The input the output shown (or on its way) is of.
  var _converting = '';

  /// What was converted is no longer what stands there: its output, and its errors' lines, go.
  void _inputChanged() {
    if (_inputCtrl.text == _converting) return;
    _converting = _inputCtrl.text;
    if (_result == null && _outputCtrl.text.isEmpty) return;
    setState(() {
      _result = null;
      _outputCtrl.clear();
    });
  }

  Future<void> _runConvert() async {
    final source = _inputCtrl.text;
    final target = _target;
    _converting = source;
    setState(() => _busy = true);
    final res = await widget.converter.convert(source, target: target);
    // (Changed meanwhile: the result is of another text or language.)
    if (!mounted) return;
    if (_target != target) return;
    if (_inputCtrl.text != source) {
      setState(() => _busy = false);
      return;
    }
    setState(() {
      _busy = false;
      _result = res;
      _outputCtrl.text = res.ok ? res.code : '';
    });
  }

  @override
  Widget build(BuildContext context) {
    final res = _result;
    final l10n = AppLocalizations.of(context)!;
    final target = ZestSelect<VbScriptTarget>(
      width: 170,
      value: _target,
      items: [
        for (final tgt in VbScriptTarget.values) ZestSelectItem(tgt, tgt.label),
      ],
      onChanged: (v) {
        setState(() {
          _target = v;
          _result = null;
          _outputCtrl.clear();
        });
        if (_inputCtrl.text.trim().isNotEmpty) _runConvert();
      },
    );
    final convert = ZestButton(
      key: const ValueKey('vbs-convert'),
      label: _busy ? l10n.vbScriptConvertingButton : l10n.vbScriptConvertButton,
      variant: ZestButtonVariant.secondary,
      onPressed: _busy ? null : _runConvert,
    );
    Widget pane(Key key, TextEditingController text, String label, {bool readOnly = false}) => Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(label, style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w500, color: ZestTokens.textSecondary)),
              const SizedBox(height: 6),
              Expanded(
                child: Semantics(
                  label: label,
                  child: TextField(
                    key: key,
                    controller: text,
                    readOnly: readOnly,
                    maxLines: null,
                    expands: true,
                    textAlignVertical: TextAlignVertical.top,
                    // Code, kept as typed.
                    autocorrect: false,
                    enableSuggestions: false,
                    smartQuotesType: SmartQuotesType.disabled,
                    smartDashesType: SmartDashesType.disabled,
                    textCapitalization: TextCapitalization.none,
                    style: const TextStyle(fontFamily: 'JetBrainsMono', fontSize: 12.5, height: 1.5),
                    decoration: const InputDecoration(
                      contentPadding: EdgeInsets.all(12),
                      border: OutlineInputBorder(),
                    ),
                  ),
                ),
              ),
            ],
          ),
        );
    final input = pane(const ValueKey('vbs-input'), _inputCtrl, l10n.vbScriptInputLabel);
    final output = pane(const ValueKey('vbs-output'), _outputCtrl, l10n.vbScriptOutputLabel(_target.label), readOnly: true);

    return ZestDialogShell(
      size: ZestModalSize.large,
      tone: ZestDialogTone.neutral,
      icon: LucideIcons.arrowLeftRight,
      title: l10n.vbScriptConverterTitle,
      // Its two panes fill it, and scroll each on its own.
      bodyScrolls: false,
      secondaryAction: (label: l10n.close, onPressed: () => Navigator.of(context).maybePop()),
      primaryKey: const ValueKey('vbs-use'),
      primaryAction: (
        label: l10n.vbScriptUseInEditor,
        icon: null,
        onPressed: (res != null && res.ok && widget.onUseConverted != null)
            ? () => widget.onUseConverted!(res.code, _target)
            : null,
      ),
      body: SizedBox(
        height: 620,
        child: LayoutBuilder(builder: (context, box) {
          final narrow = box.maxWidth < _kNarrowUnder;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [target, convert]),
              const SizedBox(height: 14),
              Expanded(
                child: Flex(
                  direction: narrow ? Axis.vertical : Axis.horizontal,
                  children: [input, const SizedBox(width: 14, height: 14), output],
                ),
              ),
              if (res != null && !res.ok) ...[
                const SizedBox(height: 10),
                Container(
                  key: const ValueKey('vbs-errors'),
                  constraints: const BoxConstraints(maxHeight: 130),
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: ZestTokens.statusCritical.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: ZestTokens.statusCritical.withValues(alpha: 0.45)),
                  ),
                  child: SingleChildScrollView(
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
                ),
              ],
            ],
          );
        }),
      ),
    );
  }
}
