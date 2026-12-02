import 'dart:async';
import 'dart:convert';
import 'dart:io' show Directory, File, Platform;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/features/notifications/notification_center.dart';
import 'package:zestssh/l10n/l10n_global.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/settings_providers.dart';
import 'package:zestssh/providers/terminal_providers.dart' show activeSessionsProvider, openSessionCount;
import 'package:zestssh/services/app_updater.dart';
import 'package:zestssh/services/background_update.dart';
import 'package:zestssh/services/update_check_service.dart';

/// SharedPreferences keys owned by the update-check feature.
const _kEnabledKey = 'update_check_enabled';
const _kDismissedVersionKey = 'update_dismissed_version';
const _kLastCheckMsKey = 'update_last_check_ms';
const _kAutoInstallKey = 'update_auto_install';
const _kHiddenOnKey = 'update_pill_hidden_on';
const _kAutoFailedKey = 'update_auto_failed';
const _kBackgroundKey = 'update_background_download';

/// Don't hit the network more than once every few hours, even across several
/// launches - the manifest changes at most a few times a month. An app left
/// open checks again as often (3.3.1), so a release out after the one it
/// found is heard of.
const _kMinCheckInterval = Duration(hours: 6);

/// The least time before a check that is due, or overdue, while the app runs:
/// a clock set back, or a check's time that could not be kept, never makes
/// the checks a loop.
const _kLeastWait = Duration(minutes: 1);

/// The time the automatic check goes by (a test's own clock in a test).
final updateClockProvider = Provider<DateTime Function()>((ref) => DateTime.now);

final updateCheckServiceProvider = Provider<UpdateCheckService>((ref) {
  final service = UpdateCheckService();
  ref.onDispose(service.dispose);
  return service;
});

/// Whether the automatic update check is enabled (default true). Exposed so
/// a settings toggle can flip it; when off, [updateBannerProvider] never
/// touches the network.
final updateCheckEnabledProvider =
    NotifierProvider<UpdateCheckEnabledNotifier, bool>(
  UpdateCheckEnabledNotifier.new,
);

class UpdateCheckEnabledNotifier extends Notifier<bool> {
  @override
  bool build() =>
      ref.read(sharedPreferencesProvider).getBool(_kEnabledKey) ?? true;

  Future<void> set(bool value) async {
    await ref.read(sharedPreferencesProvider).setBool(_kEnabledKey, value);
    state = value;
    // Turning it off should also clear any banner already on screen AND the
    // persistent status-bar indicator.
    if (!value) {
      ref.read(updateBannerProvider.notifier).clear();
      ref.read(availableUpdateProvider.notifier).set(null);
    }
  }
}

/// Whether an update is installed by itself when the app starts (off by
/// default; Settings and the update's dialog have the switch). On, the title
/// bar's "Update available" and the banner under it are not shown for a
/// release this copy can install; the status bar's version still says that
/// one is out ([updateNoticeHiddenProvider]).
final autoUpdateProvider = NotifierProvider<AutoUpdateNotifier, bool>(AutoUpdateNotifier.new);

class AutoUpdateNotifier extends Notifier<bool> {
  @override
  bool build() => ref.read(sharedPreferencesProvider).getBool(_kAutoInstallKey) ?? false;

  Future<void> set(bool value) async {
    await ref.read(sharedPreferencesProvider).setBool(_kAutoInstallKey, value);
    state = value;
  }
}

/// A release as "version+build" ("4.0.0+300"), or the version alone where its
/// build is not known.
String releaseKey(String version, int? build) => build == null ? version : '$version+$build';

/// The release this copy runs ([releaseKey]), or null while it is read.
final runningReleaseProvider = Provider<String?>((ref) {
  final version = ref.watch(appVersionProvider);
  final build = ref.watch(appBuildNumberProvider);
  if (!version.hasValue || build.isLoading) return null;
  return releaseKey(version.requireValue, build.valueOrNull);
});

/// The release this copy ran when the person chose "Ignore update" in the
/// update's dialog, or null: the title bar's "Update available" and the
/// banner stay hidden until this copy is updated. The status bar's version
/// still offers the update.
final updatePillHiddenOnProvider = NotifierProvider<UpdatePillHiddenOnNotifier, String?>(UpdatePillHiddenOnNotifier.new);

class UpdatePillHiddenOnNotifier extends Notifier<String?> {
  @override
  String? build() => ref.read(sharedPreferencesProvider).getString(_kHiddenOnKey);

  /// Hides the notices until this copy runs another release.
  Future<void> hideUntilUpdated() async {
    final version = await ref.read(appVersionProvider.future);
    final build = await ref.read(appBuildNumberProvider.future);
    final running = releaseKey(version, build);
    await ref.read(sharedPreferencesProvider).setString(_kHiddenOnKey, running);
    state = running;
  }
}

/// Whether [info] is installed by itself at the next start: updates are
/// installed automatically, the check is on, this copy can install it, and
/// an update to it has not failed here before (that one is offered, not
/// tried again at every start).
bool installsItself(Ref ref, UpdateInfo info) {
  if (!ref.read(autoUpdateProvider) || !ref.read(updateCheckEnabledProvider)) return false;
  if (ref.read(sharedPreferencesProvider).getString(_kAutoFailedKey) == releaseKey(info.version, info.build)) return false;
  return ref.read(appUpdaterProvider).check(info) is CanInstall;
}

/// Whether the title bar's "Update available", and the banner under it, stay
/// out of sight for the release known now: it is installed by itself at the
/// next start ([installsItself]), or the person chose "Ignore update" on the
/// release this copy runs (an important release is shown all the same). The
/// status bar's version says a release is out either way.
final updateNoticeHiddenProvider = Provider<bool>((ref) {
  final info = ref.watch(availableUpdateProvider);
  if (info == null) return false;
  ref.watch(autoUpdateProvider);
  ref.watch(updateCheckEnabledProvider);
  if (installsItself(ref, info)) return true;
  // Coming quietly in the background: nothing is said until it is ready
  // (then "Update ready", quietly: UpdateAvailablePill).
  final background = ref.watch(backgroundUpdateProvider);
  if ((background is BackgroundDownloading || background is BackgroundPreparing) && sameRelease(background.info!, info)) {
    return true;
  }
  if (info.critical) return false;
  final hiddenOn = ref.watch(updatePillHiddenOnProvider);
  if (hiddenOn == null) return false;
  final running = ref.watch(runningReleaseProvider);
  return running == null || running == hiddenOn;
});

/// A release to install now, without being asked, as the app starts: set by
/// the first check of a start where [installsItself]. The desktop shell opens
/// the update's dialog with it, already under way, and sets it back to null.
final autoUpdateStartProvider = NotifierProvider<AutoUpdateStartNotifier, UpdateInfo?>(AutoUpdateStartNotifier.new);

class AutoUpdateStartNotifier extends Notifier<UpdateInfo?> {
  @override
  UpdateInfo? build() => null;
  void set(UpdateInfo? info) => state = info;
}

/// The latest known available update, INDEPENDENT of the banner's dismissal.
///
/// The banner ([updateBannerProvider]) hides once the user waves it off, but
/// the status-bar version chip keeps a subtle "update available" indicator
/// from this provider, so the update stays one click away until the user
/// actually upgrades (or turns the check off). Null when up to date or the
/// feature is disabled.
final availableUpdateProvider =
    NotifierProvider<AvailableUpdateNotifier, UpdateInfo?>(
  AvailableUpdateNotifier.new,
);

class AvailableUpdateNotifier extends Notifier<UpdateInfo?> {
  @override
  UpdateInfo? build() => null;
  void set(UpdateInfo? info) => state = info;
}

/// The update banner's state: an [UpdateInfo] when a newer, non-dismissed
/// version is available, else null (no banner).
final updateBannerProvider =
    NotifierProvider<UpdateBannerNotifier, UpdateInfo?>(
  UpdateBannerNotifier.new,
);

class UpdateBannerNotifier extends Notifier<UpdateInfo?> {
  bool _kicked = false;

  /// The next automatic check while the app runs ([_scheduleNext]).
  Timer? _next;

  /// Nothing shows what a check finds any more (the shell has gone: the app
  /// locked, a test's screen taken down): no check is waited for until
  /// something does again.
  bool _paused = false;

  /// This provider was disposed: a check that ends after it changes nothing.
  bool _gone = false;

  @override
  UpdateInfo? build() {
    _gone = false;
    ref.onDispose(() {
      _gone = true;
      _next?.cancel();
    });
    ref.onCancel(() {
      _paused = true;
      _next?.cancel();
    });
    ref.onResume(() {
      _paused = false;
      _scheduleNext();
    });
    // Fire the check once, off the build, the first time anything watches
    // this provider (typically the shell mounting). Deferred so it never
    // blocks first paint. The next ones follow while the app runs.
    if (_kicked) {
      _scheduleNext();
    } else {
      _maybeCheck();
    }
    return null;
  }

  Future<void> _maybeCheck() async {
    if (_kicked) return;
    _kicked = true;
    await _check(atStart: true);
  }

  /// The automatic check, then the next one set for when it is due: an app
  /// left open hears of a release out after the one it found (3.3.1; it
  /// checked once per start before).
  Future<void> _check({bool atStart = false}) async {
    try {
      await _checkOnce(atStart: atStart);
    } finally {
      _scheduleNext();
    }
  }

  Future<void> _checkOnce({bool atStart = false}) async {
    final prefs = ref.read(sharedPreferencesProvider);
    if (!(prefs.getBool(_kEnabledKey) ?? true)) return;

    // Throttle across launches. Where updates are installed by themselves,
    // the first check of a start is made whatever the throttle says: that is
    // when one is installed.
    final now = ref.read(updateClockProvider);
    final lastMs = prefs.getInt(_kLastCheckMsKey) ?? 0;
    final nowMs = now().millisecondsSinceEpoch;
    final installNow = atStart && ref.read(autoUpdateProvider);
    if (!installNow && nowMs - lastMs < _kMinCheckInterval.inMilliseconds) return;

    final info = await ref.read(updateCheckServiceProvider).check();
    if (_gone) return;
    await prefs.setInt(_kLastCheckMsKey, now().millisecondsSinceEpoch);
    if (_gone || info == null) return;

    // The persistent status-bar indicator tracks availability regardless of
    // banner dismissal, so it is set BEFORE the dismissal check below. A
    // newer release takes the place of the one found before.
    ref.read(availableUpdateProvider.notifier).set(info);

    // Installed now, as the app starts; not while an update started before
    // this start waits to be looked at (its result is said first).
    if (installNow && prefs.getString(kUpdatePendingKey) == null && installsItself(ref, info)) {
      ref.read(autoUpdateStartProvider.notifier).set(info);
      return;
    }

    // Downloaded in the background and installed as the app quits, where
    // that is on: nothing more is said for it now ("Update ready", quietly,
    // once it is; the banner stays hidden while it comes).
    final background = ref.read(backgroundUpdateProvider.notifier);
    unawaited(background.found(info));

    // Respect a per-version dismissal: once the user waves off "1.5.42",
    // don't nag again until an even newer version ships.
    if (prefs.getString(_kDismissedVersionKey) == info.version) return;

    // The banner offers this release already (a later check found it
    // again): it is said once.
    final shown = state;
    if (shown != null && shown.version == info.version && shown.build == info.build) return;

    state = info;

    // Surface it in the notification center too (the banner is easy to miss),
    // gated by the user's "Update available" notification toggle; not for
    // one that comes quietly in the background.
    if (ref.read(notifyUpdateAvailableProvider) && !background.takesQuietly(info)) {
      ref.read(notificationCenterProvider.notifier).info(
            gl10n.notifPrefsUpdateAvailable,
            body: gl10n.updateAvailableBody(info.version),
          );
    }
  }

  /// When the next automatic check is due: six hours after the last check
  /// (of this start or an earlier one), at least [_kLeastWait] away. None
  /// while nothing shows what it finds, and none where a check asks nothing
  /// (a store's build). Turned off, the wait is the whole interval, and the
  /// check then sees the switch again.
  void _scheduleNext() {
    _next?.cancel();
    _next = null;
    if (_gone || _paused) return;
    if (!ref.read(updateCheckServiceProvider).checksForUpdates) return;
    final prefs = ref.read(sharedPreferencesProvider);
    var wait = _kMinCheckInterval;
    if (prefs.getBool(_kEnabledKey) ?? true) {
      final lastMs = prefs.getInt(_kLastCheckMsKey) ?? 0;
      final dueMs = lastMs + _kMinCheckInterval.inMilliseconds - ref.read(updateClockProvider)().millisecondsSinceEpoch;
      wait = Duration(milliseconds: dueMs.clamp(_kLeastWait.inMilliseconds, _kMinCheckInterval.inMilliseconds));
    }
    _next = Timer(wait, () {
      _next = null;
      _check();
    });
  }

  /// A check the person asked for (clicking the version, or Update and
  /// restart just before it downloads): runs now, whatever the throttle or
  /// the automatic-check setting says, updates the status bar's indicator,
  /// and returns what it found so the UI can say so. The banner, where it
  /// offers a release, offers the one found now, or none where this copy is
  /// the latest; the caller shows the answer.
  Future<UpdateCheckOutcome> checkNow() async {
    final outcome = await ref.read(updateCheckServiceProvider).checkNow();
    if (_gone) return outcome;
    switch (outcome) {
      case UpdateAvailable(:final info):
        ref.read(availableUpdateProvider.notifier).set(info);
        if (state != null) state = info;
        unawaited(ref.read(backgroundUpdateProvider.notifier).found(info));
      case UpdateCheckUpToDate():
        ref.read(availableUpdateProvider.notifier).set(null);
        state = null;
      case UpdateCheckFailed():
        return outcome;
    }
    await ref
        .read(sharedPreferencesProvider)
        .setInt(_kLastCheckMsKey, ref.read(updateClockProvider)().millisecondsSinceEpoch);
    return outcome;
  }

  /// User dismissed the banner - remember this version so it stays hidden
  /// until something newer is released.
  Future<void> dismiss() async {
    final info = state;
    if (info == null) return;
    await ref
        .read(sharedPreferencesProvider)
        .setString(_kDismissedVersionKey, info.version);
    state = null;
  }

  /// Hide the banner without recording a dismissal (used when the feature
  /// is turned off in settings).
  void clear() => state = null;
}

// ── The in-app updater (lib/services/app_updater.dart) ─────────────────

/// Whether this copy offers "Update and restart" at all: a computer's build
/// from the website (never a store's, never a phone's). A test says its own.
final inAppUpdateSupportedProvider = Provider<bool>((ref) => UpdateCheckService.manualCheckSupported);

/// This copy's build number (279 for 3.0.0+279), or null where it cannot be
/// read: a release of the same version is newer only by a higher build
/// (compareReleases). A test says its own.
final appBuildNumberProvider = FutureProvider<int?>((ref) async {
  try {
    return int.tryParse((await PackageInfo.fromPlatform()).buildNumber.trim());
  } catch (_) {
    return null;
  }
});

/// Downloads, checks and installs an update (a test puts a stand-in).
final appUpdaterProvider = Provider<AppUpdater>((ref) => AppUpdater());

// ── Updates in the background (lib/services/background_update.dart) ────

/// Whether a new version is downloaded in the background and installed when
/// the app quits (on by default; Settings, About). Off, whatever was
/// downloaded is deleted and nothing is installed at quit.
final backgroundDownloadEnabledProvider =
    NotifierProvider<BackgroundDownloadEnabledNotifier, bool>(BackgroundDownloadEnabledNotifier.new);

class BackgroundDownloadEnabledNotifier extends Notifier<bool> {
  @override
  bool build() => ref.read(sharedPreferencesProvider).getBool(_kBackgroundKey) ?? true;

  Future<void> set(bool value) async {
    await ref.read(sharedPreferencesProvider).setBool(_kBackgroundKey, value);
    state = value;
    final background = ref.read(backgroundUpdateProvider.notifier);
    if (value) {
      await background.turnOn();
    } else {
      await background.turnOff();
    }
  }
}

/// This copy's background updater: a computer's build from the website, its
/// files under the app's own folder (`updates`). Null elsewhere (a store's
/// build, a phone) and in a test, which puts its own.
final backgroundUpdaterProvider = Provider<BackgroundUpdater?>((ref) {
  if (!ref.watch(inAppUpdateSupportedProvider) || Platform.environment.containsKey('FLUTTER_TEST')) return null;
  final updater = BackgroundUpdater(
    root: () async => Directory(p.join((await getApplicationSupportDirectory()).path, 'updates')),
    makeUpdater: (root) => AppUpdater(tempRoot: root),
    running: () async =>
        (version: await ref.read(appVersionProvider.future), build: await ref.read(appBuildNumberProvider.future)),
  );
  ref.onDispose(updater.dispose);
  return updater;
});

/// Where the background update is; the title bar and the status bar say
/// "Update ready" from it, and the update's dialog offers Restart to update.
final backgroundUpdateProvider =
    NotifierProvider<BackgroundUpdateNotifier, BackgroundUpdateState>(BackgroundUpdateNotifier.new);

class BackgroundUpdateNotifier extends Notifier<BackgroundUpdateState> {
  BackgroundUpdater? _updater;

  @override
  BackgroundUpdateState build() {
    final updater = _updater = ref.watch(backgroundUpdaterProvider);
    if (updater == null) return const BackgroundIdle();
    void heard() {
      state = updater.state.value;
      // Ready from an earlier run, before any check of this one: the
      // status bar and the title bar say so at once.
      final info = state.info;
      if (state is BackgroundReady && info != null && ref.read(availableUpdateProvider) == null) {
        ref.read(availableUpdateProvider.notifier).set(info);
      }
    }

    updater.state.addListener(heard);
    QuitUpdate.apply = _applyAtQuit;
    final life = _life = Object();
    ref.onDispose(() {
      updater.state.removeListener(heard);
      if (QuitUpdate.apply == _applyAtQuit) QuitUpdate.apply = null;
      if (identical(_life, life)) _life = null;
    });
    if (_on) unawaited(turnOn());
    return updater.state.value;
  }

  bool get _on => ref.read(backgroundDownloadEnabledProvider) && ref.read(updateCheckEnabledProvider);

  /// This build of the notifier, while it lasts: what [turnOn] awaited is not
  /// gone on with once it is disposed or built again.
  Object? _life;

  /// Takes up what an earlier run left, and the release known now.
  Future<void> turnOn() async {
    final updater = _updater;
    final life = _life;
    if (updater == null || !_on) return;
    // The last update's installer log is read first: taking up what the
    // last run left can clear away the folder it is in.
    try {
      await ref.read(lastUpdateProvider.future);
    } catch (_) {
      // (Nothing to say about it; the background goes on.)
    }
    if (!identical(_life, life) || !_on) return;
    await updater.start();
    if (!identical(_life, life)) return;
    final known = ref.read(availableUpdateProvider);
    if (known != null) await updater.found(known);
  }

  Future<void> turnOff() async => _updater?.turnOff();

  /// A check found [info] (the switch on, and this copy able to install it).
  Future<void> found(UpdateInfo info) async {
    final updater = _updater;
    if (updater == null || !_on) return;
    await updater.found(info);
  }

  /// Whether [info] comes in the background, with nothing said until it is
  /// ready: the switch on and this copy able to install it itself.
  bool takesQuietly(UpdateInfo info) {
    if (_updater == null || !_on || info.package == null) return false;
    return ref.read(appUpdaterProvider).check(info) is CanInstall;
  }

  /// What is ready for [info], to start as [then] asks, or null.
  PreparedUpdate? preparedFor(UpdateInfo info, UpdateThen then) => _updater?.preparedFor(info, then);

  Future<void> pause() async => _updater?.pause();
  void resume() => _updater?.resume();
  void handedOver(bool handed) => _updater?.handedOver(handed);

  Future<bool> _applyAtQuit() async {
    final updater = _updater;
    if (updater == null || !_on) return false;
    final prefs = ref.read(sharedPreferencesProvider);
    final from = ref.read(appVersionProvider).valueOrNull ?? '';
    return updater.applyAtQuit(
      note: (prepared) => markUpdatePending(prefs, prepared, from: from, atQuit: true),
      unnote: () => prefs.remove(kUpdatePendingKey),
    );
  }
}

/// The update made ready in the background, installed as the app quits
/// normally: the app's way out calls [run] once its windows and sessions are
/// closed, before the window goes (the shell's Quit and close, the tray's
/// Quit, a close from the lock screen; never a crash or a forced end). It
/// only starts the installer or the helper, which waits for the app to be
/// gone: at most [limit], whatever happens.
abstract final class QuitUpdate {
  static Future<bool> Function()? apply;

  static const Duration limit = Duration(seconds: 8);

  static Future<void> run() async {
    final a = apply;
    if (a == null) return;
    try {
      await a().timeout(limit);
    } catch (_) {
      // (The app quits all the same; the update goes in at a later quit.)
    }
  }
}

/// How many sessions an update's restart would end, counted as quitting
/// counts them ([openSessionCount]). A test says its own.
final updateOpenSessionCountProvider = Provider<int>((ref) => openSessionCount(ref.watch(activeSessionsProvider)));

/// How the app quits for an update: set by the desktop shell while it is up
/// (null otherwise). It is given the installer's start, which it runs first
/// (nothing is ended where that fails), then quits as Quit does, without
/// asking again (the update asked already). False where it did not quit.
abstract final class UpdateRestart {
  static Future<bool> Function(Future<void> Function() launch)? endApp;
}

/// What the app keeps between the update's start and the next start: the
/// version that was being installed and where its installer logged.
const kUpdatePendingKey = 'update_pending_v1';

/// Notes an update as started, just before the app quits for it ([atQuit]:
/// installed as the app quit by itself, from the background).
Future<void> markUpdatePending(SharedPreferences prefs, PreparedUpdate prepared,
        {required String from, bool atQuit = false}) =>
    prefs.setString(
      kUpdatePendingKey,
      jsonEncode({
        'version': prepared.version,
        if (prepared.build != null) 'build': prepared.build,
        'from': from,
        'log': prepared.logPath,
        if (atQuit) 'atQuit': true,
      }),
    );

/// What became of the update started before this start.
sealed class LastUpdate {
  const LastUpdate();
}

/// It went in: this is the new version ([atQuit]: installed as the app
/// quit, from the background).
class LastUpdateInstalled extends LastUpdate {
  const LastUpdateInstalled(this.version, {this.atQuit = false});
  final String version;
  final bool atQuit;
}

/// The app opened again on the old version; [log] is the end of what the
/// installer or the helper wrote, if it wrote anything.
class LastUpdateNotInstalled extends LastUpdate {
  const LastUpdateNotInstalled(this.version, this.log, {this.atQuit = false});
  final String version;
  final String? log;
  final bool atQuit;
}

/// An update meant for the quit was put off, not failed: ZestSSH was open
/// again by then (the setup or the helper left [updateSkippedMarkerFor]).
/// Nothing is said; it goes in at a later quit.
class LastUpdatePutOff extends LastUpdate {
  const LastUpdatePutOff(this.version);
  final String version;
}

/// What became of the update started before this start ([takeLastUpdate]),
/// read once in a run: the desktop shell says it, and the background updater
/// waits for it before it takes up what an earlier run left, because that
/// can clear away the folder holding the installer's log.
final lastUpdateProvider = FutureProvider<LastUpdate?>((ref) async {
  final running = await ref.read(appVersionProvider.future).catchError((_) => '');
  if (running.isEmpty) return null;
  final int? build;
  try {
    build = await ref.read(appBuildNumberProvider.future);
  } catch (_) {
    return null;
  }
  return takeLastUpdate(ref.read(sharedPreferencesProvider), running, runningBuild: build);
});

/// Reads, and forgets, the update started before this start; null where
/// there was none. [running] is this start's version and [runningBuild]
/// its build number, where known: an update to another build of the same
/// version went in only where the build that runs is that one or later.
Future<LastUpdate?> takeLastUpdate(SharedPreferences prefs, String running, {int? runningBuild}) async {
  final raw = prefs.getString(kUpdatePendingKey);
  if (raw == null) return null;
  await prefs.remove(kUpdatePendingKey);
  try {
    final m = jsonDecode(raw) as Map<String, Object?>;
    final version = m['version'] as String;
    final build = m['build'] is int ? m['build'] as int : null;
    final atQuit = m['atQuit'] == true;
    if (compareReleases(running, runningBuild, version, build) >= 0) return LastUpdateInstalled(version, atQuit: atQuit);
    final path = m['log'];
    if (atQuit && path is String && File(updateSkippedMarkerFor(path)).existsSync()) return LastUpdatePutOff(version);
    // Not installed by itself again at every start: it is offered instead.
    await prefs.setString(_kAutoFailedKey, releaseKey(version, build));
    String? log;
    if (path is String) {
      try {
        final lines = await File(path).readAsLines();
        log = lines.skip(lines.length > 60 ? lines.length - 60 : 0).join('\n');
      } catch (_) {
        // (The installer wrote no log: it may not have started.)
      }
    }
    return LastUpdateNotInstalled(version, log, atQuit: atQuit);
  } catch (_) {
    return null;
  }
}
