import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:desktop_multi_window/desktop_multi_window.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show MethodCall;
import 'package:zestssh/features/screens/window/view_windows.dart';
import 'package:zestssh/app.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/orchards/setup/setup_command_host.dart';
import 'package:zestssh/features/orchards/spaces.dart';
import 'package:zestssh/ui/windows/secondary_window_app.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/idle_lock_providers.dart';
import 'package:zestssh/providers/security_providers.dart';
import 'package:zestssh/services/store_handover_start.dart';
import 'package:zestssh/services/deep_link_service.dart';
import 'package:zestssh/services/demo_seed.dart';
import 'package:zestssh/services/identity_secret_store.dart';
import 'package:zestssh/features/screens/window/screen_window_app.dart';
import 'package:zestssh/features/screens/window/screen_window_protocol.dart';
import 'package:zestssh/features/screens/window/screen_windows.dart';
import 'package:zestssh/features/terminal_windows/terminal_window_app.dart';
import 'package:zestssh/features/terminal_windows/terminal_window_protocol.dart';
import 'package:zestssh/features/terminal_windows/terminal_windows.dart';
import 'package:zestssh/features/terminal_windows/terminal_windows_app_host.dart';
import 'package:zestssh/features/tickets/pointer_seen.dart';
import 'package:zestssh/services/multi_window_service.dart';
import 'package:zestssh/services/notification_service.dart';
import 'package:zestssh/services/pinned_http_client.dart';
import 'package:zestssh/services/prometheus_secure_settings.dart';
import 'package:zestssh/services/purchase_service.dart';
import 'package:zestssh/services/settings_service.dart';
import 'package:zestssh/services/vault_slot_service.dart';
import 'package:zestssh/services/shortcut_service.dart';
import 'package:zestssh/services/tray_service.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:zestssh/services/window_service.dart';
import 'package:zestssh/ui/screens/editor/text_editor_screen.dart';
import 'package:zestssh/ui/screens/editor/editor_drafts.dart' show editorDraftStoreProvider;
import 'package:zestssh/ui/screens/editor/editor_windows.dart';
import 'package:zestssh/ui/windows/editor_window.dart';
import 'package:zestssh/router/router.dart' show routerProvider;
import 'package:zestssh/theme/terminal_themes.dart';
import 'package:zestssh/ui/screens/error/database_error_screen.dart';
import 'package:zestssh/ui/screens/error/migration_error_screen.dart';
import 'package:zestssh/services/starting_window.dart';
import 'package:zestssh/ui/screens/error/startup_error_screen.dart';
import 'package:zestssh/ui/widgets/broken_widget_notice.dart';
import 'package:zestssh/services/migration_backup_service.dart';
import 'package:zestssh/utils/error_report.dart';
import 'package:zestssh/utils/leftover_copies.dart';
import 'package:zestssh/utils/error_kind.dart';
import 'package:zestssh/utils/logger.dart';
import 'package:zestssh/utils/platform_utils.dart';
import 'package:zestssh/utils/redactor.dart';
import 'package:zestssh/services/profiles/keychain.dart';
import 'package:zestssh/services/profiles/mac_keychain.dart' show KeychainAccessDenied;
import 'package:zestssh/services/profiles/profile_boot.dart';
import 'package:zestssh/services/profiles/profile_manager.dart';
import 'package:zestssh/services/profiles/profile_move.dart' show ProfileMoveFailed;
import 'package:zestssh/services/profiles/profile_preferences.dart';
import 'package:zestssh/services/platform_licences.dart';
import 'package:zestssh/ui/screens/error/mac_keychain_update_screen.dart';
import 'package:zestssh/ui/screens/error/moving_data_screen.dart';
import 'package:zestssh/services/app_instance_lock.dart';
import 'package:zestssh/services/crash_reports/crash_reports_start.dart';
import 'package:zestssh/services/windows_graphics.dart';
import 'package:zestssh/services/crash_reports/dart_crash_capture.dart';

/// Global [ProviderContainer] shared between the main window and all
/// secondary (detached terminal) windows. Because `desktop_multi_window`
/// runs secondary windows in the same process and Dart isolate, they
/// share memory. This lets detached terminals access the same Riverpod
/// state (active sessions, settings, etc.) as the main window.
ProviderContainer? _sharedContainer;

/// Deep link passed via command-line args (e.g. Windows URL protocol), as it
/// came.
String? _launchDeepLink;

/// What followed "admin" on the command line (3.0: the setup file
/// from a terminal), kept until the app is up and runs it.
List<String>? _adminArgs;

void main(List<String> args) {
  // ── Secondary window entry point ──────────────────────────────
  // desktop_multi_window passes args as: ["multi_window", windowId, jsonPayload]
  if (args.isNotEmpty && isDesktopPlatform) {
    if (args.firstOrNull == 'multi_window' && args.length >= 3) {
      final windowId = int.tryParse(args[1]);
      if (windowId != null) {
        _runSecondaryWindow(windowId, args.sublist(1));
        return;
      }
    }
    // Also handle legacy format where args[0] is the window ID directly
    final windowId = int.tryParse(args.firstOrNull ?? '');
    if (windowId != null) {
      _runSecondaryWindow(windowId, args);
      return;
    }

    // The setup file from a terminal (3.0), as in
    // `zestssh admin plan FILE`.
    if (kOrchardsEnabled && args.first == 'admin') {
      unawaited(_runAdminCommandLine(args.sublist(1)));
      return;
    }

    // A link the app was started with (Windows and Linux hand it over on
    // the command line): zestssh://, or ssh:// (5.0, a host to type into
    // Quick connect). Kept as it came, and read as strictly as any link
    // once handed over (DeepLinkService.injectLinkText).
    for (final arg in args) {
      if (DeepLinkService.isLinkArgument(arg)) {
        _launchDeepLink = arg;
        break;
      }
    }
  }

  // ── Primary (main) window entry point ─────────────────────────
  _runMainWindow();
}

/// The app started with a command for the setup file. What was typed is
/// read first: when it is no command, how it is used is said and the
/// program ends before any window opens. A command starts the app as ever
/// (a locked app asks to be unlocked, a signed-out one to sign in), runs
/// once it is up, and ends the program with its code.
Future<void> _runAdminCommandLine(List<String> args) async {
  await startAdminCommandLine(args);
  _adminArgs = args;
  _runMainWindow();
}

/// Run the main ZestSSH application window.
void _runMainWindow() {
  runZonedGuarded(() async {
    WidgetsFlutterBinding.ensureInitialized();

    // Before anything touches the keychain.
    installKeychainStore();

    // The licences of this platform's native libraries, for the licences
    // page (read only when the page asks).
    registerPlatformLicences();

    // Which kinds of pointer this run is handed, for support's Setup details:
    // in memory, never a position (PointerSeen).
    PointerSeen.instance.install();

    AppLogger.init();
    AppLogger.info('ZestSSH starting');
    // Local crash reports (docs/crash-reports.md): a Rust panic, and the app's
    // own errors that nothing caught, are written on this device from now on,
    // and never sent. Errors are logged and shown as before.
    await startCrashReports();
    await startWindowsGraphics();
    PlatformDispatcher.instance.onError = (error, stack) {
      DartCrashCapture.uncaught(error, stack);
      // (Not handled here: the engine goes on as it did without this.)
      return false;
    };
    // A computer's ZestSSH holds a lock for as long as it runs; a command
    // (zestssh admin) that finds it held says to close ZestSSH first and
    // ends. The app itself starts either way (found in a code audit).
    if (Platform.isWindows || Platform.isMacOS || Platform.isLinux) {
      final held = await AppInstanceLock.take();
      if (!held && _adminArgs != null) {
        await endAdminBesideOpenApp();
        return;
      }
    }
    // Which app this is and which folders it writes to, for the details an
    // error can be copied with (nothing is read that is not on this device).
    unawaited(ErrorReport.prime());
    // What the app left in the temporary folder where it was ended in the
    // middle of something: a Mosh or Eternal Terminal session's key, copies
    // of files on a host, in the clear.
    unawaited(clearLeftoverCopies());

    FlutterError.onError = (details) {
      final msg = details.exceptionAsString();
      AppLogger.error('Flutter error: $msg', details.exception, details.stack);
      DartCrashCapture.flutterError(details, ignored: msg.contains('_dependents.isEmpty'));

      // Suppress the _dependents.isEmpty assertion - it's a benign
      // race during widget disposal and doesn't affect app behaviour.
      if (msg.contains('_dependents.isEmpty')) {
        AppLogger.warning('Suppressed _dependents.isEmpty assertion');
        return;
      }
    };

    // Show user-friendly error screen instead of red error in release, with
    // the details to copy (it said "Something went wrong" and no more).
    ErrorWidget.builder = (FlutterErrorDetails details) {
      if (kReleaseMode) return BrokenWidgetNotice(details);
      // In debug, suppress _dependents assertion red screens too -
      // show a grey placeholder instead of the alarming red error.
      final msg = details.exceptionAsString();
      if (msg.contains('_dependents.isEmpty')) {
        return const SizedBox.shrink();
      }
      return ErrorWidget(details.exception);
    };

    // ── A Mac after an update (3.3.2) ─────────────────────────────
    // Before anything reads the keychain (Firebase's own sign-in included): macOS
    // will ask for the login password for each saved key, as the Mac app is signed
    // ad-hoc and each build is a new app to it. Said once for each build, with
    // Continue; never for a command from a terminal, which has nobody to press it.
    if (Platform.isMacOS && _adminArgs == null) {
      try {
        await sayKeychainAsksAfterUpdate(
          prefs: await systemPreferences(),
          build: (await PackageInfo.fromPlatform()).buildNumber,
          names: () => keychainNamesIn(deviceKeychain),
          // Not _show: a failure that follows still has its own screen to say it.
          show: runApp,
        );
      } catch (e) {
        AppLogger.warning('The notice of the keychain after an update was not shown (${errorKind(e)})');
      }
    }

    // Initialise Firebase
    try {
      await Firebase.initializeApp();
    } catch (e) {
      AppLogger.warning('Firebase init failed (non-fatal): $e');
    }

    // ── One ZestSSH per Windows PC, the Store's preferred (see
    // lib/services/store_handover.dart). Before any data opens, anything is drawn, or the preferences
    // are first read (a hand-over taken in brings its own): the website copy hands its data to
    // a Store copy at least as new, and ends; the Store copy takes over one at most as new, or ends.
    // Never a debug run, and never a build that is not the release (storeHandoverAtStart): a
    // contributor's `flutter run` must not copy an installed ZestSSH's data or end into the Store's copy.
    if (Platform.isWindows && !kDebugMode && await storeHandoverAtStart(rawPrefs: systemPreferences, command: _adminArgs != null)) {
      exit(0);
    }

    final SharedPreferences rawPrefs = await systemPreferences();

    // The starting window's steps (Windows: lib/services/starting_window.dart),
    // in the language the person chose.
    final startingWords = StartingWindow.words(rawPrefs.getString('app_locale'));
    StartingWindow.step(startingWords.startingReadingSettings);

    // ── Profiles (computers; to-do 60) ──────────────────────────
    // A person's data is in a profile, and a person's settings in its database.
    // Before anything opens: a move to profiles goes as far as it can without
    // the database, and which profile opens is settled. Everything below reads
    // settings through the helper, so a phone, which has none, reads as ever.
    final boot = await bootProfiles(
      rawPrefs: rawPrefs,
      // On the screen before it begins: it can take a while, before any window
      // there would be, and a person who ends it has it to do again. Not _show: a
      // failure still has this screen to take the place of (StartupWindow.failed).
      sayMoving: () async {
        unawaited(WindowService.ensureVisibleForStartupError());
        runApp(MovingDataApp(language: rawPrefs.getString('app_locale')));
        await WidgetsBinding.instance.endOfFrame.timeout(const Duration(seconds: 2), onTimeout: () {});
      },
    );
    final SharedPreferences prefs = boot.prefs;
    final profileStart = boot.start;
    if (profileStart == null) await TerminalThemes.loadCustomThemes(prefs);
    await PinnedHttpClient.init();

    // Recording mode must be masking from the very first frame (it persists
    // across restarts, spec 7c) and its stand-ins are keyed to this install:
    // seed the Redactor before anything builds, rather than when the first
    // widget happens to read the provider.
    final bootSettings = SettingsService(prefs);
    Redactor.instance
      ..salt = bootSettings.recordingMaskSalt
      ..level = bootSettings.recordingRedactLevel == 'strict'
          ? RedactLevel.strict
          : RedactLevel.layout
      ..enabled = bootSettings.recordingModeEnabled;

    StartingWindow.step(startingWords.startingOpeningData);

    // ── Pre-migration backup ────────────────────────────────────
    // A copy before opening the database where opening it will upgrade it (it
    // last opened at another schema version, or at one not known), in case the
    // migration fails. It was made at every start, a whole copy each time (3.3).
    String? migrationBackupPath;
    try {
      migrationBackupPath = await MigrationBackupService.backupBeforeUpgrade(
        schemaVersion: AppDatabase.currentSchemaVersion,
      );
      if (migrationBackupPath != null) AppLogger.info('Pre-migration backup ready: $migrationBackupPath');
    } catch (e) {
      AppLogger.warning('Pre-migration backup failed (non-fatal): $e');
    }

    // ── Open database ───────────────────────────────────────────
    // Encrypting lock ON (1.8 vault): the SQLCipher DB key is wrapped behind
    // the PIN / master password, so DO NOT open the database here. It opens
    // only after the unlock screen unwraps the vault (see security_providers /
    // security_lock_screen); the DB session starts null and the router shows
    // the lock screen. Lock OFF opens now, with the existing migration/error
    // recovery, exactly as before.
    // Decide lock-ON vs lock-OFF from the ACTUAL secure-storage vault state,
    // NOT the cached prefs flag: a mistimed process kill during enable/disable
    // can leave the flag disagreeing with storage, and trusting the flag then
    // either funnels an interrupted-enable user into the data-wiping reset
    // screen or strands an interrupted-disable user at an unlockable screen.
    // reconcileBootLockState() derives the truth and self-heals partial state.
    final encryptingLockOn = profileStart?.lockOn ?? await VaultSlotService.reconcileBootLockState();
    if ((prefs.getBool('encrypting_lock_enabled') ?? false) != encryptingLockOn) {
      // Keep the in-session flag (read by the lock lifecycle + settings UI)
      // consistent with the reconciled truth.
      await prefs.setBool('encrypting_lock_enabled', encryptingLockOn);
    }
    AppDatabase? db;
    if (!encryptingLockOn) {
    try {
      if (profileStart != null) {
        // The account's or the guest's: an unfinished move finishes as it opens.
        db = await ProfileManager.instance!.openCurrent();
        await TerminalThemes.loadCustomThemes(prefs);
      } else {
        db = await AppDatabase.open();
      }
      AppLogger.info(
        kDebugMode
            ? 'Database opened (unencrypted debug mode)'
            : 'Database opened (SQLCipher encrypted)',
      );
      // (Old migration backups are cut where every database opens:
      // MigrationBackupService.noteOpened, from AppDatabase's beforeOpen.)
    } on MigrationIntegrityException catch (e, stack) {
      // ── Migration integrity failure ─────────────────────────
      // The migration ran but left the database in a bad state.
      // Attempt to restore from the pre-migration backup.
      AppLogger.error('Migration integrity check failed', e, stack);

      var backupRestored = false;
      if (migrationBackupPath != null) {
        try {
          await MigrationBackupService.restoreFromBackup(migrationBackupPath);
          backupRestored = true;
          AppLogger.info('Database restored from pre-migration backup');
        } catch (restoreError) {
          AppLogger.error(
            'Failed to restore from backup',
            restoreError,
          );
        }
      }

      String? dbPath;
      try {
        dbPath = await AppDatabase.databasePath;
      } catch (_) {}

      // What stands behind it, as a report a person may paste anywhere: the
      // database's path names the account's folder, and is scrubbed.
      final report = await databaseFailureReport(
        migration: true,
        error: e,
        stack: stack,
        databasePath: dbPath,
        backupRestored: backupRestored,
      );

      // Started for a command (3.0): the terminal is told and the
      // program ends. The app says why on its own screen when it is opened.
      if (_adminArgs != null) await endAdminWithoutData();

      _show(MigrationErrorApp(
        report: report,
        backupRestored: backupRestored,
        backupPath: migrationBackupPath,
        onContinue: _startupWindow.retry,
        onSetAside: backupRestored || failureMayPass(e) ? null : _setAsideAndStart(),
      ));
      return;
    } on ProfileMoveFailed catch (e, stack) {
      // ── A move that could not go on ─────────────────────────
      // Nothing is lost: the next start goes on from where it stopped. The
      // originals are all still there.
      AppLogger.error('The move to profiles stopped', e, stack);
      if (_adminArgs != null) await endAdminWithoutData();
      _show(await startupErrorAppFor(e, stack,
          onRetry: _startupWindow.retry, onSetAside: await startWayOut(e, retry: _startupWindow.retry)));
      return;
    } catch (e, stack) {
      // ── General database failure ────────────────────────────
      AppLogger.error('Database open failed', e, stack);

      // If this looks like a migration failure (not an encryption/IO
      // error), try restoring from the pre-migration backup.
      // Never data from a newer ZestSSH, nor a failure of the moment (a
      // file another process holds): no copy is put back over those (found in
      // a code audit).
      final isMigrationRelated = !dataStaysAsItIs(e) &&
          (e.toString().contains('migration') ||
              e.toString().contains('table') ||
              e.toString().contains('column') ||
              e.toString().contains('SQL'));

      var backupRestored = false;
      if (isMigrationRelated && migrationBackupPath != null) {
        try {
          await MigrationBackupService.restoreFromBackup(migrationBackupPath);
          backupRestored = true;
          AppLogger.info(
            'Database restored from pre-migration backup after general error',
          );
        } catch (restoreError) {
          AppLogger.error(
            'Failed to restore from backup',
            restoreError,
          );
        }
      }

      String? dbPath;
      try {
        dbPath = await AppDatabase.databasePath;
        final dbFile = File(dbPath);
        final exists = await dbFile.exists();
        final sizeKb = exists ? (await dbFile.length()) ~/ 1024 : 0;
        AppLogger.error(
          'DB diagnostics: path=$dbPath, exists=$exists, size=${sizeKb}KB',
        );
      } catch (_) {}

      // What stands behind it, as a report a person may paste anywhere: the
      // database's path names the account's folder, and is scrubbed.
      final report = await databaseFailureReport(
        migration: isMigrationRelated,
        error: e,
        stack: stack,
        databasePath: dbPath,
        backupRestored: backupRestored,
      );

      // Started for a command (3.0): the terminal is told and the
      // program ends. The app says why on its own screen when it is opened.
      if (_adminArgs != null) await endAdminWithoutData();

      if (isMigrationRelated) {
        _show(MigrationErrorApp(
          report: report,
          backupRestored: backupRestored,
          backupPath: migrationBackupPath,
          onContinue: _startupWindow.retry,
          onSetAside: backupRestored || dataStaysAsItIs(e) ? null : _setAsideAndStart(),
        ));
      } else {
        final moving = await ProfileManager.instance?.moveUnderWay() ?? false;
        // macOS did not let ZestSSH read the database's key (3.3.2): the data is
        // only waiting for a yes, and is never offered for deletion.
        final keychainDenied = e is KeychainAccessDenied;
        _show(DatabaseErrorApp(
          report: report,
          databasePath: dbPath,
          onRetry: _startupWindow.retry,
          keychainDenied: keychainDenied,
          newerData: e is DatabaseNewerThanApp,
          // (A failure is said on the screen: it did nothing anyone could see.)
          // Only on a phone, and only where nothing says the data is just waiting
          // (resetOffered): it sets the files aside, the key kept. A computer has Set
          // aside below, which Put it back undoes.
          onReset: resetOffered(e, moving: moving, computer: ProfileManager.instance != null)
              ? () async {
                  await AppDatabase.setAsideAndRecreate();
                  _startupWindow.retry();
                }
              : null,
          // A profile that cannot open never stops the others.
          onOpenOther: ProfileManager.instance?.canOpenAnother ?? false
              ? () => unawaited(ProfileManager.instance!.openGuestNextStart().then((_) => _startupWindow.retry()))
              : null,
          // The way out when a move's database does not open, and for any other, where
          // Try again will not help: nothing is deleted.
          onSetAside: dataStaysAsItIs(e) ? null : _setAsideAndStart(),
        ));
      }
      return;
    }
    }

    // ── Demo data for marketing footage (debug builds only) ───────
    // With --dart-define=ZEST_DEMO_SEED=true a debug build fills an empty
    // install with the made-up world of the screenshot tests
    // (lib/services/demo_seed.dart). kDemoSeed is a constant false in release
    // and profile builds, which leave all of this out.
    if (kDemoSeed && db != null) {
      try {
        final seeded = await seedDemoIfAsked(
            db: db, prefs: prefs, secrets: IdentitySecretStore.forDatabase(db, appKeychain));
        AppLogger.info(seeded == null
            ? 'Demo seed: the database holds data or was seeded before, left as it is'
            : 'Demo seed: ${seeded.hosts} hosts, ${seeded.keys} keys, ${seeded.snippets} snippets');
      } catch (e, stack) {
        AppLogger.error('Demo seed failed', e, stack);
      }
    }

    // A tablet's choice for its large screen (4.1.1), before the first screen asks.
    largeScreenLayout = LargeScreenLayout.of(prefs.getString(kLargeScreenLayoutKey));

    // Initialise desktop services (window manager + system tray)
    if (isDesktopPlatform) {
      await WindowService.init(prefs);
      await TrayService.init();
      // The app's window is up: the starting window's work is done. The runner closes it as that
      // window shows as well; this is the app saying so too, for a start where that word did not reach it.
      StartingWindow.done();
    }

    // Initialise RevenueCat for in-app purchases (mobile only)
    if (isMobilePlatform) {
      await PurchaseService.init();
    }

    // Initialise deep links on all platforms, mobile-only services after
    await DeepLinkService.init();
    // Inject command-line deep link (e.g. Windows URL protocol cold start)
    if (_launchDeepLink != null) {
      DeepLinkService.injectLinkText(_launchDeepLink!);
      _launchDeepLink = null;
    }
    if (isMobilePlatform) {
      await NotificationService.init();
      ShortcutService.initialize();
    }

    // Create the shared ProviderContainer used by all windows
    _sharedContainer = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
      ],
    );
    // Lock OFF: adopt the database opened above. Lock ON: leave the session
    // null so the router shows the unlock screen and the DB opens only after
    // the vault is unwrapped.
    if (db != null) {
      _sharedContainer!.read(databaseSessionProvider.notifier).seed(db);
    }

    // ── One-time security migration ──────────────────────────────
    // Move legacy Prometheus credentials from SharedPreferences (plaintext)
    // to FlutterSecureStorage (encrypted). Runs once; subsequent calls
    // are no-ops because the SharedPreferences keys will already be gone.
    await _migrateLegacyPrometheusCredentials(prefs);

    // Set up method handler on the main window to receive calls from
    // secondary (detached) windows (e.g. reattach, window close events).
    if (isDesktopPlatform) {
      // What a window of the app's own asks the main window: from a window of
      // the plugin's (its own engine) over the channel, and from a window this
      // engine draws as a view (view_windows.dart) straight here.
      Future<Object?> onWindowCall(MethodCall call, int fromWindowId) async {
        switch (call.method) {
          // ── The app lock in pop-out windows (3.0) ──
          case 'appLockState':
            return _sharedContainer!.read(isAppLockedProvider) ? '1' : '0';

          case 'activity':
            // Someone is working in a pop-out window: not idle (not while locked: its cover takes the input).
            if (!_sharedContainer!.read(isAppLockedProvider)) _sharedContainer!.read(idleClockProvider).touch();
            EditorWindows.instance.touched(fromWindowId);
            return '';

          case 'editorNanoKeys':
            // A person's setting, kept by the main window for a window of its
            // own (which has no way to the profile's database).
            await prefs.setBool('editor_nano_keys', call.arguments == '1');
            return '';

          case 'editorMinimap':
            await prefs.setBool('editor_minimap', call.arguments == '1');
            return '';

          case 'editorWrap':
            await prefs.setBool('editor_word_wrap', call.arguments == '1');
            return '';

          // ── The editor's windows of their own: their saves, reads,
          // drafts and moves go through here, where the connections are
          // (lib/ui/screens/editor/editor_windows.dart).
          // A screen in a window of its own asking to be brought back to
          // its tab (lib/features/screens/window/screen_windows.dart).
          case final String method when method.startsWith('screenWindow'):
            return await ScreenWindows.instance.handle(method, call.arguments, fromWindowId) ?? '';

          // A terminal window: what its person types, its tabs going back
          // or elsewhere, hosts opened in it
          // (lib/features/terminal_windows/terminal_windows.dart).
          case final String method when method.startsWith(kTermWindowPrefix):
            return await TerminalWindows.instance.handle(method, call.arguments, fromWindowId) ?? '';

          case final String method when method.startsWith('editor'):
            return await EditorWindows.instance.handle(method, call.arguments, fromWindowId) ?? '';

          default:
            // Nothing else is a window's to ask. (The windows that bridged a
            // session's output and typed into a session by its id, the old
            // tear-off, are gone: a terminal window speaks only for the
            // sessions it shows, lib/features/terminal_windows.)
            AppLogger.warning('A window asked for something unknown (window $fromWindowId)');
        }
        return '';
      }

      DesktopMultiWindow.setMethodHandler(onWindowCall);
      ViewWindows.instance.mainCall =
          (method, arguments, from) => onWindowCall(MethodCall(method, arguments), from);

      // A tab moved into the main window's editor joins its tabs; the windows of their own keep their
      // drafts in this profile's databases, and wait for the unlock while the app is locked.
      EditorWindows.instance
        ..locked = (() => _sharedContainer!.read(isAppLockedProvider))
        ..takeIntoMain = (doc) async {
          // Below the app's navigator, where its questions and notices show.
          final navigator = _sharedContainer!.read(routerProvider).routerDelegate.navigatorKey.currentState;
          final context = navigator?.overlay?.context ?? navigator?.context;
          if (context == null || !context.mounted) return false;
          return takeIntoEditor(context, doc);
        }
        ..drafts = () {
          // This profile's: a window opened in another one is answered
          // nothing (EditorWindows._answerDraft), and every window closes at
          // a change of profile (ProfileController._stopWhatRuns).
          try {
            return _sharedContainer!.read(editorDraftStoreProvider);
          } catch (_) {
            return null; // No database open (the app is locked).
          }
        };

      // Recording mode reaches the editor's windows of their own as it
      // changes, and they mask as this window does (security review 3.4.1, L3).
      // The terminal windows' tabs name their hosts as recording mode shows
      // them here.
      Redactor.instance.onChanged = () {
        unawaited(EditorWindows.instance.broadcastRecording());
        TerminalWindows.instance.refresh();
      };

      // The terminal windows show sessions of this window's
      // (lib/features/terminal_windows).
      TerminalWindows.instance.host = TerminalWindowsAppHost(_sharedContainer!);

      // Pop-out windows cover themselves while the app is locked (3.0): each
      // hears every change. And the tray's menu names no host meanwhile.
      _sharedContainer!.listen<bool>(
        isAppLockedProvider, (_, locked) {
          unawaited(MultiWindowService.instance.broadcastAppLock(locked));
          ViewWindows.instance.locked.value = locked;
          TerminalWindows.instance.refresh();
          TrayService.instance?.setLocked(locked);
        },
      );
      // (The listener hears changes only: an app that starts locked says so too.)
      TrayService.instance?.setLocked(_sharedContainer!.read(isAppLockedProvider));

      // On Windows a remote screen's window of its own is a view of this
      // engine (view_windows.dart): no second engine to race this one in the
      // graphics driver.
      if (ViewWindows.supported) {
        final container = _sharedContainer!;
        ViewWindows.instance
          ..locked.value = container.read(isAppLockedProvider)
          ..onActivity = () { if (!container.read(isAppLockedProvider)) container.read(idleClockProvider).touch(); };
        final views = ViewWindowsBackend();
        ScreenWindows.instance.backend = views;
        EditorWindows.instance.backend = views;
        TerminalWindows.instance
          ..backend = views
          ..frameOf = ViewWindows.instance.frame;
      }
    }

    _show(
      UncontrolledProviderScope(
        container: _sharedContainer!,
        // The windows this engine draws as views of its own, beside the app.
        child: const ViewWindowsHost(child: ZestSSHApp()),
      ),
    );

    // Started with a command for the setup file (3.0): it runs
    // once the app is unlocked and signed in, and ends the program.
    final admin = _adminArgs;
    if (admin != null) {
      _adminArgs = null;
      unawaited(runAdminFromCommandLine(_sharedContainer!, admin));
    }
  }, (error, stack) {
    AppLogger.error('Unhandled error', error, stack);
    DartCrashCapture.uncaught(error, stack);
    // Before a window was shown, nothing would ever say it: the window stayed
    // blank, or the starting screen stayed for good. The app failed before its
    // window could open (its settings, its keychain, the window itself): says
    // so, with the details to copy and Try again.
    unawaited(_startupWindow.failed(error, stack));
  });
}

/// Whether the app has shown a window of its own, and what says a failure until
/// then.
final StartupWindow _startupWindow = StartupWindow(
  show: runApp,
  start: () => main([]),
  wayOut: (error) => startWayOut(error, retry: () => _startupWindow.retry()),
  // Started for a command: the terminal is told and the program ends.
  // If startup failed before WindowService.init showed the hidden desktop
  // window (e.g. macOS hiddenWindowAtLaunch), reveal it so the error screen is visible.
  beforeSaying: () async {
    await WindowService.ensureVisibleForStartupError();
    if (_adminArgs != null) await endAdminWithoutData();
  },
);

/// Shows [app] as the app's window.
void _show(Widget app) {
  // On a computer the window may not be shown yet (WindowService.init comes
  // after the data opens): what the start has to say needs one to say it in.
  unawaited(WindowService.ensureVisibleForStartupError());
  _startupWindow.showApp(app);
}

/// What did not open goes to a folder of its own and the app starts again, deleting
/// nothing: the way out of a move that cannot finish, whichever screen it ended on.
/// Null where there is none to set aside: a phone.
Future<void> Function()? _setAsideAndStart() {
  final manager = ProfileManager.instance;
  if (manager == null) return null;
  return () async {
    await manager.setAsideCurrent();
    _startupWindow.retry();
  };
}

/// In a pop-out window: whether the app is locked, as the main window last
/// said (3.0).
final ValueNotifier<bool> _popOutLocked = ValueNotifier<bool>(false);

/// In a pop-out window: tells the main window someone is working here.
void _popOutActivity() {
  unawaited(DesktopMultiWindow.invokeMethod(0, 'activity').catchError((Object _) => null));
}

/// Runs a window of the app's own in its own engine: the file editor's, a
/// remote screen's or the terminals' (macOS and Linux; on Windows they are
/// views of the main window's engine, view_windows.dart).
///
/// Called when `desktop_multi_window` spawns a new window. The [windowId]
/// identifies this window and [args] holds the JSON payload, whose `type`
/// says which it is.
void _runSecondaryWindow(int windowId, List<String> args) {
  WidgetsFlutterBinding.ensureInitialized();
  // Its own engine, in the same process. It reads no secret today; if it ever
  // does, it takes the same lock as the main window.
  installKeychainStore();
  // Fire-and-forget: file logging will be ready shortly after
  AppLogger.init();
  // This window's own errors that nothing caught are written as local crash
  // reports (the native side was set up by the main window, in this process).
  unawaited(startCrashReports(native: false));

  // What the main window handed this window as it opened it.
  Map<String, dynamic>? editorPayload;
  Map<String, dynamic>? terminalPayload;
  Map<String, dynamic>? screenRaw;
  ScreenWindowPayload? screenPayload;

  if (args.length >= 2) {
    try {
      final payload = jsonDecode(args[1]) as Map<String, dynamic>;
      if (payload['type'] == 'editor') editorPayload = payload;
      if (payload['type'] == kTerminalWindowType) terminalPayload = payload;
      if (payload['type'] == kScreenWindowType) {
        screenRaw = payload;
        screenPayload = ScreenWindowPayload.fromJson(payload);
      }
    } catch (e) {
      AppLogger.error('Failed to parse secondary window args', e);
    }
  }

  AppLogger.info('Secondary window $windowId starting');

  // What the main window says to this window (another window of the app's is not heard: it would lift the cover).
  DesktopMultiWindow.setMethodHandler((call, fromWindowId) async {
    switch (fromWindowId == kMainWindowId ? call.method : '') {
      case 'appLock':
        _popOutLocked.value = call.arguments == '1';

      case 'close':
        // Main window requested this window to close
        WindowController.fromWindowId(windowId).close();

      case kScreenWindowEventMethod:
        // What the main window passes on of a screen shown in this window.
        return await answerScreenWindowCall(windowId, call.method, call.arguments, from: fromWindowId) ?? '';

      case 'editorAddTab':
      case 'editorFocusTab':
      case 'editorRecording':
        // A tab handed to this editor window, one to bring to the front, or
        // the main window's recording mode as it changed.
        return await answerEditorWindowCall(windowId, call.method, call.arguments) ?? '';

      case final String method when method.startsWith(kTermWindowPrefix):
        // What the main window passes on of the sessions this window shows.
        return await answerTerminalWindowCall(windowId, method, call.arguments, from: fromWindowId) ?? '';

    }
    return '';
  });

  // Editor pop-out: render the text editor instead of a terminal shell. It
  // pulls its files and proxies every save over the method channel to the
  // main window (which owns the SFTP client).
  // A secondary window has no console: a build failure must say what it was,
  // on the app's own background, instead of Flutter's release-mode grey box
  // (which is all a popped-out editor showed while its screen threw).
  ErrorWidget.builder = (details) => SecondaryWindowError(details);

  // A remote screen in a window of its own: its picture read and its input
  // sent by the session's number, the session itself the main window's.
  final screen = screenPayload;
  if (screen != null && screenRaw != null) {
    final raw = screenRaw;
    runZonedGuarded(() {
      runApp(screenWindowApp(
        windowId: windowId,
        payload: screen,
        raw: raw,
        backend: const PluginEditorWindowBackend(),
        locked: _popOutLocked,
        onActivity: _popOutActivity,
      ));
      unawaited(DesktopMultiWindow.invokeMethod(0, 'appLockState').then((locked) {
        _popOutLocked.value = locked == '1';
      }).catchError((Object _) {/* the main window answers the next change */}));
    }, (error, stack) {
      AppLogger.error('Screen window unhandled error', error, stack);
      DartCrashCapture.uncaught(error, stack);
    });
    return;
  }

  // Terminals in a window of their own: each session's screen and what its
  // terminal is given come from the main window, which owns the session,
  // and what is typed here goes back to it.
  final terminals = terminalPayload;
  if (terminals != null) {
    // A terminal's text input in a window's first frames can find no view yet:
    // harmless, and not said (as for the windows below).
    FlutterError.onError = (details) {
      final msg = details.exceptionAsString();
      if (msg.contains('view ID is null') || msg.contains('no client is set')) return;
      FlutterError.presentError(details);
    };
    runZonedGuarded(() {
      runApp(terminalWindowApp(
        windowId: windowId,
        payload: terminals,
        backend: const PluginEditorWindowBackend(),
        locked: _popOutLocked,
        onActivity: _popOutActivity,
      ));
      unawaited(DesktopMultiWindow.invokeMethod(0, 'appLockState').then((locked) {
        _popOutLocked.value = locked == '1';
      }).catchError((Object _) {/* the main window answers the next change */}));
    }, (error, stack) {
      final msg = error.toString();
      // (A text input error of a window's first frames, as below.)
      if (msg.contains('view ID is null') || msg.contains('no client is set')) return;
      AppLogger.error('Terminal window unhandled error', error, stack);
      DartCrashCapture.uncaught(error, stack);
    });
    return;
  }

  if (editorPayload != null) {
    final editor = editorPayload;
    runZonedGuarded(() {
      runApp(editorWindowApp(
        windowId: windowId,
        payload: editor,
        backend: const PluginEditorWindowBackend(),
        locked: _popOutLocked,
        onActivity: _popOutActivity,
      ));
      // The lock as it stands now: a change sent before this window listened
      // would otherwise be missed.
      unawaited(DesktopMultiWindow.invokeMethod(0, 'appLockState').then((locked) {
        _popOutLocked.value = locked == '1';
      }).catchError((Object _) {/* the main window answers the next change */}));
    }, (error, stack) {
      AppLogger.error('Editor window unhandled error', error, stack);
      DartCrashCapture.uncaught(error, stack);
    });
    return;
  }

  // A payload that names no window this app opens (the tear-off's detached
  // terminal was the last resort here, and nothing opens one any more): the
  // window goes.
  AppLogger.warning('Secondary window $windowId: nothing to show for its payload; closing it');
  unawaited(WindowController.fromWindowId(windowId).close().catchError((Object _) {}));
}

/// Migrate legacy Prometheus credentials/// Migrate legacy Prometheus credentials from plaintext SharedPreferences
/// to encrypted FlutterSecureStorage.
///
/// Before the PrometheusSecureSettings migration, bearer tokens, basic auth
/// user/password were stored in SharedPreferences (unencrypted). This moves
/// any remaining legacy values to secure storage and deletes the plaintext
/// copies. Safe to call on every launch -- it is a no-op when the legacy
/// keys no longer exist.
Future<void> _migrateLegacyPrometheusCredentials(
    SharedPreferences prefs) async {
  try {
    final settings = SettingsService(prefs);
    final secure = PrometheusSecureSettings(appKeychain);

    // Bearer token
    final legacyBearer = settings.prometheusBearerToken;
    if (legacyBearer != null && legacyBearer.isNotEmpty) {
      final existing = await secure.getBearerToken();
      if (existing == null || existing.isEmpty) {
        await secure.setBearerToken(legacyBearer);
      }
      await settings.clearLegacyPrometheusBearerToken();
      AppLogger.info('Migrated Prometheus bearer token to secure storage');
    }

    // Basic auth user
    final legacyUser = settings.prometheusBasicAuthUser;
    if (legacyUser != null && legacyUser.isNotEmpty) {
      final existing = await secure.getBasicAuthUser();
      if (existing == null || existing.isEmpty) {
        await secure.setBasicAuthUser(legacyUser);
      }
      await settings.clearLegacyPrometheusBasicAuthUser();
      AppLogger.info('Migrated Prometheus basic auth user to secure storage');
    }

    // Basic auth password
    final legacyPass = settings.prometheusBasicAuthPassword;
    if (legacyPass != null && legacyPass.isNotEmpty) {
      final existing = await secure.getBasicAuthPassword();
      if (existing == null || existing.isEmpty) {
        await secure.setBasicAuthPassword(legacyPass);
      }
      await settings.clearLegacyPrometheusBasicAuthPassword();
      AppLogger.info(
          'Migrated Prometheus basic auth password to secure storage');
    }
  } catch (e) {
    // Migration failure is non-fatal - the legacy values remain in
    // SharedPreferences and will be migrated on the next launch.
    AppLogger.warning('Prometheus credential migration failed (non-fatal): $e');
  }
}
