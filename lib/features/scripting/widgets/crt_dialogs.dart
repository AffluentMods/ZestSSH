import 'dart:async';

import 'package:flutter/material.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:zestssh/features/scripting/crt_script_host.dart';
import 'package:zestssh/features/scripting/script_api.dart' show ScriptCallError;
import 'package:zestssh/features/scripting/script_host.dart' show crtDefaultButton, crtMessageBoxRefused;
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/theme/app_colors.dart';
import 'package:zestssh/ui/widgets/zest_dialog.dart';

/// The buttons of a `crt.Dialog.MessageBox`, by the code each answers.
enum CrtButton {
  ok(1),
  cancel(2),
  abort(3),
  retry(4),
  ignore(5),
  yes(6),
  no(7);

  const CrtButton(this.id);
  final int id;
}

/// The buttons the low digit of a MessageBox's [buttons] asks for, in the order its default button is counted
/// by, or null where it is none of them.
List<CrtButton>? crtButtonsOf(int buttons) => switch (buttons & 0xf) {
      0 => const [CrtButton.ok],
      1 => const [CrtButton.ok, CrtButton.cancel],
      2 => const [CrtButton.abort, CrtButton.retry, CrtButton.ignore],
      3 => const [CrtButton.yes, CrtButton.no, CrtButton.cancel],
      4 => const [CrtButton.yes, CrtButton.no],
      5 => const [CrtButton.retry, CrtButton.cancel],
      _ => null,
    };

/// The dialogs of a script its person started from the app (`crt.Dialog.MessageBox` and `Prompt`), over what
/// is on screen. Each says which script it is from, so that none is taken for one of ZestSSH's own, and can
/// stop the script instead of answering it. The run ending closes it.
class AppCrtDialogs implements CrtDialogHandler {
  AppCrtDialogs(this.navigator, {required this.scriptName});

  final NavigatorState navigator;
  final String scriptName;

  /// Stops the script (set once it runs).
  void Function()? stop;

  final _over = Completer<void>();

  BuildContext _context() {
    if (_over.isCompleted || !navigator.mounted) {
      throw const ScriptCallError('stopped', 'The run has ended.');
    }
    return navigator.context;
  }

  void _stop(BuildContext dialog) {
    Navigator.of(dialog).pop();
    stop?.call();
  }

  String _titled(String title) => title.trim().isEmpty ? scriptName : title;

  @override
  Future<int> messageBox(String message, {required String title, required int buttons}) async {
    final refused = crtMessageBoxRefused(buttons);
    final asked = crtButtonsOf(buttons);
    if (refused != null || asked == null) {
      throw ScriptCallError('not_supported', 'crt.Dialog.MessageBox: ${refused ?? 'there are no such buttons.'}');
    }
    // The default button is the main one, which Enter answers; the others follow in their order.
    final byDefault = asked[crtDefaultButton(buttons)];
    final shown = [byDefault, for (final b in asked) if (b != byDefault) b];
    for (;;) {
      final answer = await ZestDialogShell.showQuestion<CrtButton>(
        _context(),
        _MessageBox(
          title: _titled(title),
          scriptName: scriptName,
          message: message,
          buttons: shown,
          icon: buttons & 0xf0,
          onStop: _stop,
        ),
        closeWhen: _over.future,
      );
      if (answer != null) return answer.id;
      _context();
      // Closed without a button: what Cancel answers, where there is one, and OK where there is nothing
      // else; where it must be answered (Yes or No) it is asked again.
      if (shown.contains(CrtButton.cancel)) return CrtButton.cancel.id;
      if (shown.length == 1) return shown.single.id;
      if (_stopped) throw const ScriptCallError('stopped', 'The run has ended.');
    }
  }

  bool get _stopped => _over.isCompleted;

  @override
  Future<String> prompt(
    String message, {
    required String title,
    required String defaultValue,
    required bool isPassword,
  }) async {
    final answer = await ZestDialogShell.showQuestion<String>(
      _context(),
      _Prompt(
        title: _titled(title),
        scriptName: scriptName,
        message: message,
        defaultValue: defaultValue,
        isPassword: isPassword,
        onStop: _stop,
      ),
      closeWhen: _over.future,
    );
    // Cancel answers nothing at all, as there.
    return answer ?? '';
  }

  @override
  Future<String> fileOpenDialog({
    required String title,
    required String buttonLabel,
    required String defaultFilename,
    required String filter,
  }) =>
      throw const ScriptCallError('not_supported', 'crt.Dialog.FileOpenDialog: scripts are given no files yet.');

  @override
  void cancelPending() {
    if (!_over.isCompleted) _over.complete();
  }
}

Widget _from(BuildContext context, String scriptName) => Text(
      AppLocalizations.of(context)!.scriptDialogFrom(scriptName),
      key: const ValueKey('crt-dialog-from'),
      style: TextStyle(fontFamily: 'GeistSans', fontSize: 12.5, height: 1.4, color: AppColors.v3TextTertiary),
    );

TextStyle _words() =>
    TextStyle(fontFamily: 'GeistSans', fontSize: 13.5, height: 1.5, color: AppColors.v3TextPrimary);

class _MessageBox extends StatelessWidget {
  const _MessageBox({
    required this.title,
    required this.scriptName,
    required this.message,
    required this.buttons,
    required this.icon,
    required this.onStop,
  });

  final String title;
  final String scriptName;
  final String message;

  /// The one Enter answers first.
  final List<CrtButton> buttons;
  final int icon;
  final void Function(BuildContext dialog) onStop;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    String label(CrtButton b) => switch (b) {
          CrtButton.ok => l10n.monitorTableOk,
          CrtButton.cancel => l10n.cancel,
          CrtButton.abort => l10n.wfEditSegAbort,
          CrtButton.retry => l10n.retry,
          CrtButton.ignore => l10n.scriptDialogIgnore,
          CrtButton.yes => l10n.snippetPageYes,
          CrtButton.no => l10n.snippetPageNo,
        };
    void answer(CrtButton b) => Navigator.of(context).pop(b);
    return ZestDialogShell(
      tone: ZestDialogTone.neutral,
      icon: switch (icon) {
        16 => LucideIcons.xCircle,
        32 => LucideIcons.helpCircle,
        48 => LucideIcons.alertTriangle,
        64 => LucideIcons.info,
        _ => LucideIcons.fileCode,
      },
      title: title,
      titleNote: _from(context, scriptName),
      maxWidth: 480,
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          SelectableText(message, key: const ValueKey('crt-dialog-message'), style: _words()),
          // A third button: under the words, as the footer holds two beside Stop.
          if (buttons.length > 2)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: TextButton(
                key: ValueKey('crt-button-${buttons[2].name}'),
                onPressed: () => answer(buttons[2]),
                child: Text(label(buttons[2])),
              ),
            ),
        ],
      ),
      autofocusPrimary: true,
      primaryKey: ValueKey('crt-button-${buttons.first.name}'),
      primaryAction: (label: label(buttons.first), icon: null, onPressed: () => answer(buttons.first)),
      secondaryKey: buttons.length > 1 ? ValueKey('crt-button-${buttons[1].name}') : null,
      secondaryAction: buttons.length > 1 ? (label: label(buttons[1]), onPressed: () => answer(buttons[1])) : null,
      tertiaryKey: const ValueKey('crt-dialog-stop'),
      tertiaryAction: (label: l10n.scriptDialogStop, onPressed: () => onStop(context)),
    );
  }
}

class _Prompt extends StatefulWidget {
  const _Prompt({
    required this.title,
    required this.scriptName,
    required this.message,
    required this.defaultValue,
    required this.isPassword,
    required this.onStop,
  });

  final String title;
  final String scriptName;
  final String message;
  final String defaultValue;
  final bool isPassword;
  final void Function(BuildContext dialog) onStop;

  @override
  State<_Prompt> createState() => _PromptState();
}

class _PromptState extends State<_Prompt> {
  late final _text = TextEditingController(text: widget.defaultValue);

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  void _answer() => Navigator.of(context).pop(_text.text);

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return ZestDialogShell(
      tone: ZestDialogTone.neutral,
      icon: widget.isPassword ? LucideIcons.keyRound : LucideIcons.fileCode,
      title: widget.title,
      titleNote: _from(context, widget.scriptName),
      maxWidth: 480,
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (widget.message.isNotEmpty) ...[
            SelectableText(widget.message, key: const ValueKey('crt-dialog-message'), style: _words()),
            const SizedBox(height: 12),
          ],
          ZestTextField(
            key: const ValueKey('crt-dialog-field'),
            controller: _text,
            obscureText: widget.isPassword,
            literal: true,
            helperText: widget.isPassword ? l10n.scriptDialogPasswordNote : null,
            onSubmit: _answer,
          ),
        ],
      ),
      primaryKey: const ValueKey('crt-button-ok'),
      primaryAction: (label: l10n.monitorTableOk, icon: null, onPressed: _answer),
      secondaryKey: const ValueKey('crt-button-cancel'),
      secondaryAction: (label: l10n.cancel, onPressed: () => Navigator.of(context).pop()),
      tertiaryKey: const ValueKey('crt-dialog-stop'),
      tertiaryAction: (label: l10n.scriptDialogStop, onPressed: () => widget.onStop(context)),
    );
  }
}
