import 'dart:async';
import 'dart:io';
import 'dart:ui' show AppExitResponse;

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart' show Database;
import 'package:zestssh/database/background_database.dart';
import 'package:zestssh/services/app_quit.dart';
import 'package:zestssh/services/window_service.dart';

/// Quitting on a computer closes every database, and sees the isolate each
/// one runs on end, BEFORE the window goes or the system is told the app may
/// end. A database that was still closing while the engine shut the Dart VM
/// down crashed the app as it quit (a Mac report: SIGABRT in SQLite's
/// functionDestroy, called from sqlite3_close on a database isolate).
class _Db extends GeneratedDatabase {
  _Db(super.e);

  @override
  Iterable<TableInfo<Table, dynamic>> get allTables => const [];

  @override
  int get schemaVersion => 1;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUp(AppQuit.resetForTesting);
  tearDown(AppQuit.resetForTesting);

  group('the app\'s own quit (destroyAppWindow: Quit, the window\'s close, the tray, an update)', () {
    test('the tray icon goes, then the databases close, and only once they have the window goes', () async {
      final steps = <String>[];
      final closing = Completer<void>();
      final done = destroyAppWindow(
        removeTrayIcon: () async => steps.add('tray icon'),
        closeDatabases: () async {
          steps.add('databases closing');
          await closing.future;
          steps.add('databases closed');
        },
        destroy: () async => steps.add('window destroyed'),
      );
      await pumpEventQueue();
      expect(steps, ['tray icon', 'databases closing'], reason: 'the window waits for the databases');
      closing.complete();
      await done;
      expect(steps, ['tray icon', 'databases closing', 'databases closed', 'window destroyed']);
    });

    test('a tray icon that fails to go does not stop the quit', () async {
      final steps = <String>[];
      await destroyAppWindow(
        removeTrayIcon: () async => throw PlatformException(code: 'tray'),
        closeDatabases: () async => steps.add('databases closed'),
        destroy: () async => steps.add('window destroyed'),
      );
      expect(steps, ['databases closed', 'window destroyed']);
    });

    test('with real databases open: when the window is destroyed every database isolate has already ended', () async {
      final dir = await Directory.systemTemp.createTemp('zest_quit_');
      addTearDown(() async {
        await BackgroundDatabases.closeAll(limit: const Duration(seconds: 5));
        try {
          await dir.delete(recursive: true);
        } catch (_) {/* the temp folder keeps it */}
      });
      final opened = <BackgroundDatabase>[];
      for (final name in ['zestssh.db', 'team.db']) {
        final background = openBackgroundDatabase(
          File('${dir.path}${Platform.pathSeparator}$name'),
          closeWhenAppIsolateEnds: false,
          setup: _wal,
        );
        final db = _Db(background.executor);
        background.closeWith(db.close);
        await db.customStatement('CREATE TABLE t (x INTEGER)');
        await db.customStatement('INSERT INTO t VALUES (1)');
        opened.add(background);
      }

      List<bool>? endedAtDestroy;
      await destroyAppWindow(
        removeTrayIcon: () async {},
        destroy: () async => endedAtDestroy = [for (final b in opened) b.hasEnded],
      );

      expect(endedAtDestroy, [true, true]);
      expect(BackgroundDatabases.openCount, 0);
    });
  });

  group('the databases close', () {
    test('within the quit limit, once: a second quit waits for the same close', () async {
      final limits = <Duration>[];
      var calls = 0;
      final closing = Completer<bool>();
      AppQuit.closeAllDatabases = (limit) {
        calls++;
        limits.add(limit);
        return closing.future;
      };
      final first = AppQuit.closeDatabases();
      final second = AppQuit.closeDatabases();
      closing.complete(true);
      await Future.wait([first, second]);
      await AppQuit.closeDatabases();
      expect(calls, 1);
      expect(limits, [AppQuit.closeLimit]);
      expect(AppQuit.closeLimit, lessThanOrEqualTo(const Duration(seconds: 2)), reason: 'a quit never waits long');
    });

    test('a close that fails or does not end in time is left: the quit goes on', () async {
      AppQuit.closeAllDatabases = (limit) async => throw StateError('closing failed');
      await AppQuit.closeDatabases();
      AppQuit.resetForTesting();
      AppQuit.closeAllDatabases = (limit) async => false;
      await AppQuit.closeDatabases();
    });
  });

  group("the system's own quit (a Mac: Cmd+Q from the system, the Dock, logging out)", () {
    test('asked first where something asks: no keeps the app open and closes nothing', () async {
      var closed = 0;
      AppQuit.closeAllDatabases = (limit) async {
        closed++;
        return true;
      };
      AppQuit.askToEnd = () async => false;
      expect(await AppQuit.onExitRequested(), AppExitResponse.cancel);
      expect(closed, 0);
    });

    test('yes: what ends the app ends first, then the databases close, then the system may end it', () async {
      final steps = <String>[];
      AppQuit.closeAllDatabases = (limit) async {
        steps.add('databases closed');
        return true;
      };
      AppQuit.askToEnd = () async {
        steps.add('sessions ended, tabs kept');
        return true;
      };
      expect(await AppQuit.onExitRequested(), AppExitResponse.exit);
      expect(steps, ['sessions ended, tabs kept', 'databases closed']);
    });

    test('with nothing to ask (the app locked, its main screen gone) the databases still close first', () async {
      var closed = 0;
      AppQuit.closeAllDatabases = (limit) async {
        closed++;
        return true;
      };
      expect(await AppQuit.onExitRequested(), AppExitResponse.exit);
      expect(closed, 1);
    });

    testWidgets("on a Mac the system's ask reaches it", (tester) async {
      var closed = 0;
      AppQuit.closeAllDatabases = (limit) async {
        closed++;
        return true;
      };
      AppQuit.listen();
      AppQuit.listen();
      expect(await tester.binding.handleRequestAppExit(), AppExitResponse.exit);
      expect(closed, 1);
      AppQuit.resetForTesting();
    }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

    testWidgets('on Windows and Linux it is not listened for: every quit there is the app\'s own', (tester) async {
      var closed = 0;
      AppQuit.closeAllDatabases = (limit) async {
        closed++;
        return true;
      };
      AppQuit.listen();
      expect(await tester.binding.handleRequestAppExit(), AppExitResponse.exit);
      expect(closed, 0);
      AppQuit.resetForTesting();
    }, variant: TargetPlatformVariant(const {TargetPlatform.windows, TargetPlatform.linux}));
  });

  test('every way out of the app comes through it', () {
    String read(String path) => File(path).readAsStringSync().replaceAll('\r\n', '\n');
    // The window's own end closes the databases first.
    final window = read('lib/services/window_service.dart');
    final destroy = window.substring(window.indexOf('Future<void> destroyAppWindow('));
    expect(destroy.indexOf('AppQuit.closeDatabases'), greaterThan(0));
    expect(destroy.indexOf('AppQuit.closeDatabases'), lessThan(destroy.indexOf('windowManager.destroy')));
    // Nothing else destroys the window or ends the process with the app's data open.
    for (final file in Directory('lib').listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart'))) {
      final text = read(file.path);
      final path = file.path.replaceAll(r'\', '/');
      if (path != 'lib/services/window_service.dart') {
        expect(text, isNot(contains('windowManager.destroy(')), reason: '$path destroys the window itself');
      }
      expect(text, isNot(contains('SystemNavigator.pop')), reason: path);
      expect(text, isNot(contains('exitApplication(')), reason: path);
    }
    // The system's quit on a Mac: the main screen asks through AppQuit, and the
    // app listens whether or not that screen is up.
    final shell = read('lib/ui/screens/desktop/desktop_shell.dart');
    expect(shell, contains('AppQuit.askToEnd = _onSystemQuit;'));
    expect(shell, isNot(contains('AppLifecycleListener(onExitRequested')));
    expect(read('lib/app.dart'), contains('AppQuit.listen();'));
    // A command run (zestssh admin) closes them before its exit.
    final admin = read('lib/features/orchards/setup/setup_command_host.dart');
    expect(admin.indexOf('await AppQuit.closeDatabases();'), greaterThan(0));
    expect(admin.indexOf('await AppQuit.closeDatabases();'), lessThan(admin.indexOf('await _endWith(code);')));
  });
}

// Top-level: sent to the database's isolate.
void _wal(Database raw) => raw.execute('PRAGMA journal_mode = WAL');
