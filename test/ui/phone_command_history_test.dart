import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/database/daos/command_history_dao.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/command_history/history_actions.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/settings_providers.dart';
import 'package:zestssh/ui/screens/command_history/command_history_screen.dart';
import 'package:zestssh/ui/screens/snippets/widgets/snippet_edit_dialog.dart';

import '../a11y/hosts_a11y_harness.dart';

/// A history whose search cannot be read.
class _NotRead extends CommandHistoryDao {
  _NotRead(super.db);

  @override
  Stream<List<CommandHistoryEntry>> watchSearch(String query, {int limit = 500}) => Stream.error(StateError('not read'));
}

/// A phone's Command history does what a computer's page does with a command:
/// run it again on its host, save it as a snippet, delete it; filtered by
/// host, by whether it failed and without the trivial ones. A search follows
/// the history, and one that cannot be read says so.
void main() {
  final en = lookupAppLocalizations(const Locale('en'));
  late List<(String, String)> ran;

  /// The page over the made-up fleet: on web-01 (c0) a failed restart and an
  /// ls, on db-primary (c8) a backup.
  Future<AppDatabase> pump(WidgetTester tester, {bool recording = false, bool searchFails = false}) async {
    ran = [];
    final db = (await tester.runAsync(() async {
      final db = await fleetDatabase();
      final at = DateTime.now().subtract(const Duration(hours: 2));
      for (final (id, command, host, label, exit) in [
        ('h1', 'systemctl restart nginx', 'c0', 'web-01', 1),
        ('h2', 'ls', 'c0', 'web-01', 0),
        ('h3', 'pg_dump orders', 'c8', 'db-primary', 0),
      ]) {
        await db.into(db.commandHistory).insert(CommandHistoryCompanion.insert(
              id: id,
              command: command,
              connectionId: Value(host),
              hostLabel: Value(label),
              exitCode: Value(exit),
              createdAt: at,
            ));
      }
      return db;
    }))!;
    await pumpA11y(
      tester,
      const CommandHistoryScreen(),
      db: db,
      scaffold: false,
      size: const Size(390, 844),
      touch: true,
      prefs: {'command_history_enabled': true},
      overrides: [
        historyRunOnHostProvider.overrideWithValue((context, ref, {required host, required command}) async {
          ran.add((host.connection.id, command));
          return true;
        }),
        if (recording) recordingModeProvider.overrideWith((ref) => true),
        if (searchFails) commandHistoryDaoProvider.overrideWithValue(_NotRead(db)),
      ],
    );
    await a11ySettle(tester);
    return db;
  }

  Future<void> choose(WidgetTester tester, String id, String what) async {
    await tester.tap(find.byKey(ValueKey('history-more-$id')));
    await a11ySettle(tester);
    await tester.tap(find.byKey(ValueKey('history-$what-$id')));
    await a11ySettle(tester);
  }

  testWidgets('a command deleted from what a search found leaves it', (tester) async {
    final db = await pump(tester);
    await tester.enterText(find.byType(TextField), 'nginx');
    await a11ySettle(tester);
    expect(find.text('systemctl restart nginx'), findsOneWidget);
    expect(find.text('pg_dump orders'), findsNothing);
    await choose(tester, 'h1', 'delete');
    expect(find.text('systemctl restart nginx'), findsNothing);
    expect(find.text(en.cmdhNoMatches), findsOneWidget);
    expect((await tester.runAsync(() => db.commandHistoryDao.getAll()))!.map((e) => e.id), isNot(contains('h1')));
    await finishA11y(tester);
  });

  testWidgets('a search that cannot be read says so', (tester) async {
    await pump(tester, searchFails: true);
    await tester.enterText(find.byType(TextField), 'nginx');
    await a11ySettle(tester);
    expect(find.text(en.cmdhCouldNotLoad), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    await finishA11y(tester);
  });

  testWidgets('Failed only, Hide trivial and the host filter', (tester) async {
    await pump(tester);
    final restart = find.text('systemctl restart nginx'), ls = find.text('ls'), dump = find.text('pg_dump orders');
    expect([restart, ls, dump].every((f) => f.evaluate().length == 1), isTrue, reason: 'all of it at first');

    final failed = find.byKey(const ValueKey('history-failed-only'));
    await tester.tap(failed);
    await a11ySettle(tester);
    expect(restart, findsOneWidget);
    expect(ls, findsNothing);
    expect(dump, findsNothing);
    await tester.tap(failed);

    final trivial = find.byKey(const ValueKey('history-hide-trivial'));
    await tester.ensureVisible(trivial);
    await a11ySettle(tester);
    await tester.tap(trivial);
    await a11ySettle(tester);
    expect(restart, findsOneWidget);
    expect(ls, findsNothing);
    expect(dump, findsOneWidget);

    final host = find.byKey(const ValueKey('history-host-filter'));
    await tester.ensureVisible(host);
    await a11ySettle(tester);
    await tester.tap(host);
    await a11ySettle(tester);
    await tester.tap(find.widgetWithText(MenuItemButton, 'db-primary'));
    await a11ySettle(tester);
    expect(restart, findsNothing);
    expect(dump, findsOneWidget);
    await finishA11y(tester);
  });

  testWidgets('run again on its host, and saved as a snippet with the command filled in', (tester) async {
    await pump(tester);
    await tester.tap(find.byKey(const ValueKey('history-more-h3')));
    await a11ySettle(tester);
    expect(find.text(en.histPageRunAgainOn('db-primary')), findsOneWidget);
    expect(find.text(en.zestSnippetsRunOn), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('history-run-host-h3')));
    await a11ySettle(tester);
    expect(ran, [('c8', 'pg_dump orders')]);

    await choose(tester, 'h3', 'save');
    expect(find.descendant(of: find.byType(SnippetEditor), matching: find.text('pg_dump orders')), findsOneWidget);
    await finishA11y(tester);
  });

  testWidgets('while recording, only Delete is on', (tester) async {
    await pump(tester, recording: true);
    await tester.tap(find.byKey(const ValueKey('history-more-h3')));
    await a11ySettle(tester);
    bool on(String what) => tester.widget<PopupMenuItem<String>>(find.byKey(ValueKey('history-$what-h3'))).enabled;
    expect([on('run-host'), on('run-on'), on('save'), on('delete')], [false, false, false, true]);
    await finishA11y(tester);
  });
}
