import 'dart:async';
import 'dart:ui' show AppExitResponse;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show AppLifecycleListener;
import 'package:zestssh/database/background_database.dart';
import 'package:zestssh/utils/error_kind.dart';
import 'package:zestssh/utils/logger.dart';

/// The last step of quitting the app on a computer, whichever way it quits:
/// every database is closed, and the isolate each one runs on seen to end,
/// before the window goes or the system is told the app may end.
///
/// The ways a computer's app quits all come through here:
///  - the app's own (Quit in the menu bar, the window's close, the tray's
///    Quit, an update's restart, a change of profile's quit) end with
///    `destroyAppWindow`, which closes the databases first;
///  - the system's (on a Mac: Cmd+Q handled by the system, the Dock's Quit,
///    logging out or shutting down) ask the app first, which answers with
///    [onExitRequested] once the databases are closed;
///  - `zestssh admin` ends its process once they are closed.
///
/// A database still closing when the engine shuts the Dart VM down crashed
/// the app as it quit (background_database.dart says how). The close is
/// waited for at most [closeLimit], so that a quit never waits long; where
/// it does not end in time the app quits all the same, and the database
/// isolate, which no longer closes by itself in a release build, is ended by
/// the VM without touching its connection.
abstract final class AppQuit {
  /// The longest a quit waits for the databases.
  static const closeLimit = Duration(milliseconds: 1500);

  /// What the system's own quit asks first while the main screen is up (it
  /// asks whether to end the open sessions, saves the tabs, ends them):
  /// false keeps the app open. Null where nothing is to be asked.
  static Future<bool> Function()? askToEnd;

  /// What closes the databases: every database on an isolate of its own. A
  /// test gives its own.
  @visibleForTesting
  static Future<bool> Function(Duration limit) closeAllDatabases =
      (limit) => BackgroundDatabases.closeAll(limit: limit);

  static Future<void>? _closing;

  /// Closes every database, within [closeLimit]. Called again while it runs,
  /// or after, it waits for the same close: once closed, the app is quitting.
  static Future<void> closeDatabases() => _closing ??= _close();

  static Future<void> _close() async {
    try {
      final allEnded = await closeAllDatabases(closeLimit);
      if (!allEnded) AppLogger.warning('Quit: a database did not close within ${closeLimit.inMilliseconds} ms');
    } catch (e) {
      AppLogger.warning('Quit: closing the databases failed (${errorKind(e)})');
    }
  }

  /// The system asks whether the app may end (on a Mac, every quit the app
  /// does not start itself, and the app's own after it closed its window):
  /// what [askToEnd] answers, then the databases closed.
  static Future<AppExitResponse> onExitRequested() async {
    final ask = askToEnd;
    if (ask != null && !await ask()) return AppExitResponse.cancel;
    await closeDatabases();
    return AppExitResponse.exit;
  }

  static AppLifecycleListener? _listener;

  /// Answers the system's asks to end the app ([onExitRequested]) from now
  /// on; once, however often it is called. On a Mac only: there the system's
  /// own Quit asks the app first. On Windows and Linux every quit is the
  /// app's own (the window's close is held for the app, window_manager's
  /// preventClose), and a second answer there could close the databases
  /// while the app's own close still asks whether to close.
  static void listen() {
    if (_listener != null || defaultTargetPlatform != TargetPlatform.macOS) return;
    _listener = AppLifecycleListener(onExitRequested: onExitRequested);
  }

  /// For a test: as at the start of a run.
  @visibleForTesting
  static void resetForTesting() {
    _listener?.dispose();
    _listener = null;
    _closing = null;
    askToEnd = null;
    closeAllDatabases = (limit) => BackgroundDatabases.closeAll(limit: limit);
  }
}
