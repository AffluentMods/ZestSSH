import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/services/foreground_service.dart';
import 'package:zestssh/services/notification_service.dart';
import 'package:zestssh/utils/logger.dart';

/// The notification permission, asked for as the first session connects
/// (5.5). Android 13 and later show none of an app's notifications until its
/// person allows them, the "active SSH session" one of the service that keeps
/// sessions running in the background among them: it ran, and nothing was in
/// the notification bar. Only the Notifications screen asked.
///
/// The system's own question, once: as the first session connects on Android
/// 13 or later, where notifications are not allowed yet. That it was asked is
/// kept on this device, so a no is not asked about again at the next connect;
/// the Notifications screen stays the place to turn them on later. Nothing is
/// asked on Android 12 and earlier (which has no such question), on iOS, on a
/// computer, or where notifications are allowed already.
///
/// The session never waits for it: it is connected by the time this is asked.
class SessionNotificationAsk {
  SessionNotificationAsk(this._prefs);

  final SharedPreferences _prefs;

  /// Kept once the system's question was asked on this device.
  static const askedKey = 'session_notification_asked';

  /// The first Android that asks its person before an app posts notifications (13).
  static const firstAndroidThatAsks = 33;

  /// Nothing more to find out while the app runs: asked, allowed already, or
  /// a system that is never asked.
  bool _settled = false;
  bool _asking = false;

  /// A session connected. True where the question was asked now and its
  /// person allowed notifications: the service's notification can show.
  Future<bool> sessionConnected() async {
    if (_settled || _asking || !NotificationService.onAndroid) return false;
    if (_prefs.getBool(askedKey) ?? false) {
      _settled = true;
      return false;
    }
    _asking = true;
    try {
      final sdk = await ForegroundService.androidSdk();
      // Not known: the next session to connect finds out.
      if (sdk == null) return false;
      _settled = true;
      if (sdk < firstAndroidThatAsks) return false;
      if (await NotificationService.areEnabled()) return false;
      await _prefs.setBool(askedKey, true);
      return await NotificationService.requestPermission();
    } catch (e) {
      AppLogger.info('The notification permission was not asked for as a session connected: $e');
      return false;
    } finally {
      _asking = false;
    }
  }
}

final sessionNotificationAskProvider =
    Provider<SessionNotificationAsk>((ref) => SessionNotificationAsk(ref.read(sharedPreferencesProvider)));
