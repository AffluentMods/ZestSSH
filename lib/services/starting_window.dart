import 'dart:async';
import 'dart:io';
import 'dart:ui' show PlatformDispatcher;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show Locale;
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/locale_providers.dart' show resolveAppLocale;

/// The small window in the middle of the screen while ZestSSH starts
/// (Windows: windows/runner/starting_window.h). The runner opens it before the
/// engine loads, where the start takes more than a moment; this tells it each
/// real step of the start, in the person's language, and the runner closes it
/// as the app's window shows.
///
/// Nothing here waits or fails: a step is sent and the start goes on, and on
/// a system without the window (or in a test) it does nothing.
class StartingWindow {
  StartingWindow._();

  static const MethodChannel _channel = MethodChannel('zestssh/starting');

  /// Where the runner has the window.
  static bool get _here => Platform.isWindows;

  /// A new step under way: the one before it is done.
  static void step(String text) {
    if (!_here) return;
    unawaited(_channel.invokeMethod<void>('step', text).catchError((Object _) {}));
  }

  /// The start is over without the app's window (it closes on its own when the
  /// window shows).
  static void done() {
    if (!_here) return;
    unawaited(_channel.invokeMethod<void>('done').catchError((Object _) {}));
  }

  /// The words for the steps, before the app has its own: the language the
  /// person chose ([language], a language code), else the system's.
  static AppLocalizations words(String? language) {
    try {
      final preferred = language == null || language.isEmpty
          ? PlatformDispatcher.instance.locales
          : [Locale(language)];
      return lookupAppLocalizations(resolveAppLocale(preferred, AppLocalizations.supportedLocales));
    } catch (_) {
      // (A stored choice this version does not know: the start never stops for its words.)
      return lookupAppLocalizations(const Locale('en'));
    }
  }
}
