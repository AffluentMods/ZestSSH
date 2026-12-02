// Remote screens (4.0): a phone's soft keyboard. An input method commits text
// and deletions into an editing value, not keys; this client keeps that value
// at two spaces, compares each change with them (what went becomes BackSpace
// keys, what came becomes text) and puts the two spaces back. Visible-password
// input, so keyboards neither compose nor correct nor learn what is typed on a
// remote machine (the spike's, day 4; Gboard checked on the emulator).
//
// On a computer ([hardwareKeyboard]) the same client is held, hidden, while
// the picture has the keyboard: keys go as key events (ScreenKeyboard), and
// a key handled that way never reaches a text input; text that comes only
// through the system's text input (an input method's commit, Windows' text
// suggestions, Unicode another program types) is typed from here.
import 'package:flutter/services.dart';

import 'keysyms.dart';
import 'screen_keyboard.dart';

class ScreenSoftKeyboard with TextInputClient {
  ScreenSoftKeyboard(this.keyboard, {this.hardwareKeyboard = false});

  final ScreenKeyboard keyboard;

  /// A computer's hidden text input beside its keyboard's key events: no
  /// on-screen keyboard, the input method left to compose (plain text input,
  /// not visible-password), Enter left to its key.
  final bool hardwareKeyboard;

  /// RDP: characters on US keys go as their scancodes ([ScreenKeyboard.typeText]).
  bool usScancodes = false;

  TextInputConnection? _connection;

  static const _base = TextEditingValue(text: '  ', selection: TextSelection.collapsed(offset: 2));
  TextEditingValue _value = _base;

  bool get shown => _connection?.attached ?? false;

  /// Shows the keyboard ([appearance]: the app's theme's brightness); on a
  /// computer only holds the input, in the window's view [viewId].
  void show({Brightness appearance = Brightness.dark, int? viewId}) {
    if (!shown) {
      _connection = TextInput.attach(
        this,
        TextInputConfiguration(
          viewId: viewId,
          inputType: hardwareKeyboard ? TextInputType.text : TextInputType.visiblePassword,
          autocorrect: false,
          enableSuggestions: false,
          enableIMEPersonalizedLearning: false,
          enableDeltaModel: false,
          inputAction: hardwareKeyboard ? TextInputAction.none : TextInputAction.newline,
          keyboardAppearance: appearance,
        ),
      );
      _value = _base;
      _connection!.setEditingState(_base);
    }
    if (!hardwareKeyboard) _connection!.show();
  }

  void hide() {
    _connection?.close();
    _connection = null;
  }

  @override
  TextEditingValue? get currentTextEditingValue => _value;

  @override
  AutofillScope? get currentAutofillScope => null;

  @override
  void updateEditingValue(TextEditingValue value) {
    // Compared with the two spaces, not with a value still composing: the
    // composed text is sent once, when it is committed.
    final old = _base.text, now = value.text;
    // Still composing (a keyboard that ignores visible-password): wait for the commit.
    if (value.composing.isValid && !value.composing.isCollapsed) {
      _value = value;
      return;
    }
    var p = 0;
    while (p < old.length && p < now.length && old.codeUnitAt(p) == now.codeUnitAt(p)) {
      p++;
    }
    final deleted = old.length - p;
    final inserted = now.substring(p);
    if (deleted > 0) keyboard.backspace(deleted);
    if (inserted.isNotEmpty) {
      // The on-screen keyboard types a key at a time: with a modifier held
      // on the key bar its character is a shortcut's key. A computer's
      // hidden text input brings text (an input method's commit), not keys.
      keyboard.typeText(inserted, usScancodes: usScancodes, keyByKey: !hardwareKeyboard);
      if (hardwareKeyboard) keyboard.counts?.typedAsText += inserted.runes.length;
    }
    if (now != _base.text || value.selection != _base.selection) {
      _value = _base;
      _connection?.setEditingState(_base);
    } else {
      _value = value;
    }
  }

  @override
  void performAction(TextInputAction action) {
    // On a computer Enter is a key, sent as one.
    if (!hardwareKeyboard) keyboard.tapKey(ScreenKey.enter);
  }

  @override
  void performPrivateCommand(String action, Map<String, dynamic> data) {}

  @override
  void updateFloatingCursor(RawFloatingCursorPoint point) {}

  @override
  void showAutocorrectionPromptRect(int start, int end) {}

  @override
  void connectionClosed() {
    _connection = null;
  }
}
