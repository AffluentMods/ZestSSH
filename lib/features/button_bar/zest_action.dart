import 'package:flutter/foundation.dart';
import 'package:zestssh/features/shortcuts/shortcut_action.dart';

// One action, as a button of a button bar and a key that sends (5.0) both
// hold it: run a snippet, run a saved script or a workflow, type a text, or
// call one of the app's own actions. What runs it goes the way each already
// runs elsewhere (run_zest_action.dart): a snippet as the palette runs one, a
// script and a workflow through their own questions, a text typed as a paste
// of a snippet is, after the same risky command check.

/// What an action does.
enum ZestActionKind {
  /// Runs a saved snippet, by its id.
  snippet,

  /// Runs a saved script (5.0), by its id.
  script,

  /// Runs a saved workflow, by its id.
  workflow,

  /// Types a text into the session, with Enter after it or not.
  text,

  /// Calls one of the app's own actions ([ShortcutAction]).
  app,
}

/// The longest text an action types: a snippet's command's limit.
const int kZestActionTextMax = 4096;

/// The longest id an action names.
const int kZestActionIdMax = 128;

/// The app's actions a button or a key may call: the ones about the app and
/// its terminals. Not a remote screen's displays, which are a screen's keys.
const List<ShortcutAction> kZestAppActions = [
  ShortcutAction.commandPalette,
  ShortcutAction.quickConnect,
  ShortcutAction.newConnection,
  ShortcutAction.settings,
  ShortcutAction.toggleFullscreen,
  ShortcutAction.supportHub,
  ShortcutAction.lockApp,
  ShortcutAction.closeTab,
  ShortcutAction.reopenLastTab,
  ShortcutAction.nextTab,
  ShortcutAction.previousTab,
  ShortcutAction.toggleSidebar,
  ShortcutAction.toggleHostPanel,
  ShortcutAction.splitRight,
  ShortcutAction.splitDown,
  ShortcutAction.closeSplit,
  ShortcutAction.maximizePane,
  ShortcutAction.findInTerminal,
  ShortcutAction.copySelection,
  ShortcutAction.paste,
  ShortcutAction.zoomIn,
  ShortcutAction.zoomOut,
  ShortcutAction.resetZoom,
  ShortcutAction.openTmux,
  ShortcutAction.commandWindow,
  ShortcutAction.toggleSftpPanel,
  ShortcutAction.toggleAiPanel,
  ShortcutAction.toggleSessionInfo,
  ShortcutAction.toggleBroadcast,
  ShortcutAction.toggleRecordingMode,
];

/// One action of a button or a key.
@immutable
class ZestAction {
  const ZestAction._(this.kind, {this.id = '', this.text = '', this.enter = false, this.appAction});

  /// Runs the snippet [id].
  const ZestAction.snippet(String id) : this._(ZestActionKind.snippet, id: id);

  /// Runs the saved script [id].
  const ZestAction.script(String id) : this._(ZestActionKind.script, id: id);

  /// Runs the workflow [id].
  const ZestAction.workflow(String id) : this._(ZestActionKind.workflow, id: id);

  /// Types [text], and presses Enter after it where [enter].
  const ZestAction.text(String text, {bool enter = false}) : this._(ZestActionKind.text, text: text, enter: enter);

  /// Calls the app's action [action].
  const ZestAction.app(ShortcutAction action) : this._(ZestActionKind.app, appAction: action);

  final ZestActionKind kind;

  /// The snippet's, the script's or the workflow's id.
  final String id;

  /// What a text action types.
  final String text;

  /// Whether a text action presses Enter after its text.
  final bool enter;

  /// What an app action calls.
  final ShortcutAction? appAction;

  /// Whether it can be run: what it names is named, and a text is not empty.
  bool get usable => switch (kind) {
        ZestActionKind.text => text.isNotEmpty,
        ZestActionKind.app => appAction != null,
        _ => id.isNotEmpty,
      };

  Map<String, Object> toJson() => switch (kind) {
        ZestActionKind.text => {'kind': 'text', 'text': text, if (enter) 'enter': true},
        ZestActionKind.app => {'kind': 'app', 'action': appAction!.name},
        _ => {'kind': kind.name, 'id': id},
      };

  /// [raw] read as an action, held to what the app writes: an unknown kind,
  /// an app action not offered ([kZestAppActions]), an id or a text too long
  /// or empty is no action (null). What came from another device or a file
  /// is read this way, never trusted as it is.
  static ZestAction? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final kind = raw['kind'];
    switch (kind) {
      case 'text':
        final text = raw['text'];
        if (text is! String || text.isEmpty || text.length > kZestActionTextMax) return null;
        return ZestAction.text(text, enter: raw['enter'] == true);
      case 'app':
        final name = raw['action'];
        for (final a in kZestAppActions) {
          if (a.name == name) return ZestAction.app(a);
        }
        return null;
      case 'snippet' || 'script' || 'workflow':
        final id = raw['id'];
        if (id is! String || id.isEmpty || id.length > kZestActionIdMax) return null;
        return switch (kind) {
          'snippet' => ZestAction.snippet(id),
          'script' => ZestAction.script(id),
          _ => ZestAction.workflow(id),
        };
    }
    return null;
  }

  @override
  bool operator ==(Object other) =>
      other is ZestAction &&
      other.kind == kind &&
      other.id == id &&
      other.text == text &&
      other.enter == enter &&
      other.appAction == appAction;

  @override
  int get hashCode => Object.hash(kind, id, text, enter, appAction);
}
