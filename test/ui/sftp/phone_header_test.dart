import 'dart:async';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/sftp_pins_provider.dart';
import 'package:zestssh/ui/screens/sftp/widgets/sftp_pane.dart';

import '../../helpers/phone_sftp_harness.dart';
import '../../helpers/played_sftp_host.dart';

/// The head of the phone's pane (5.2): the place switcher with the folder's
/// ... (a sheet: Upload, New folder, New file, Refresh, a terminal here, Copy
/// current path, the sort, hidden files, bookmarks), the folder on one row cut
/// at its start (a tap types a path), and the search, always there. No menu at
/// a pointer, no columns, nothing scrolled sideways; a pull lists the folder
/// again. Made-up hosts and files only.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final en = lookupAppLocalizations(const Locale('en'));

  Finder row(String name) => find.byKey(ValueKey('sftp-phone-row-$name'));
  SftpPaneState pane(WidgetTester tester) => tester.state<SftpPaneState>(find.byType(SftpPane));
  final more = find.byKey(const ValueKey('sftp-phone-more'));

  Future<void> openFolderSheet(WidgetTester tester) async {
    await tester.tap(more);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('sftp-phone-folder-sheet')), findsOneWidget);
  }

  /// Scrolls the folder's sheet to the row [key] (its list builds the rows in view).
  Future<void> showInSheet(WidgetTester tester, String key) async {
    await tester.scrollUntilVisible(find.byKey(ValueKey('sftp-phone-$key')), 80,
        scrollable: find.descendant(
            of: find.byKey(const ValueKey('sftp-phone-folder-sheet')), matching: find.byType(Scrollable)).first);
    await tester.ensureVisible(find.byKey(ValueKey('sftp-phone-$key')));
    await tester.pumpAndSettle();
  }

  Future<void> tapInSheet(WidgetTester tester, String key) async {
    await showInSheet(tester, key);
    await tester.tap(find.byKey(ValueKey('sftp-phone-$key')));
    await tester.pump(const Duration(milliseconds: 400));
    await settlePhoneSftp(tester);
  }

  List<String> rowOrder(WidgetTester tester, List<String> names) {
    final ys = {for (final n in names) n: tester.getTopLeft(row(n)).dy};
    return [...names]..sort((a, b) => ys[a]!.compareTo(ys[b]!));
  }

  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    testWidgets('${platform.name}: switcher, ..., folder row and search; no pointer menu, no columns, no sideways scroll',
        (tester) async {
      await pumpPhoneSftp(tester, platform: platform);
      expect(find.byKey(const ValueKey('sftp-phone-source')), findsOneWidget);
      expect(more, findsOneWidget);
      expect(find.byKey(const ValueKey('sftp-phone-path')), findsOneWidget);
      expect(find.byKey(const ValueKey('sftp-phone-search')), findsOneWidget);
      for (final key in ['sftp-phone-more', 'sftp-phone-up', 'sftp-phone-path', 'sftp-phone-search']) {
        expect(tester.getSize(find.byKey(ValueKey(key))).height, greaterThanOrEqualTo(48), reason: key);
      }
      expect(find.byWidgetPredicate((w) => w is PopupMenuButton), findsNothing);
      expect(find.text(en.sftpColumnName), findsNothing, reason: 'no column headers');
      expect(find.text(en.sftpColumnSize), findsNothing);
      // (A text field's own line scrolls; nothing else does sideways.)
      final sideways = find.byWidgetPredicate((w) =>
          w is Scrollable &&
          w.restorationId != 'editable' &&
          (w.axisDirection == AxisDirection.right || w.axisDirection == AxisDirection.left));
      expect(sideways, findsNothing);
      // A long press selects; it opens no menu.
      await tester.longPress(row('notes.txt'));
      await tester.pumpAndSettle();
      expect(find.byWidgetPredicate((w) => w is PopupMenuItem), findsNothing);
      expect(find.byKey(const ValueKey('sftp-phone-selection-bar')), findsOneWidget);
    });
  }

  testWidgets('a long path is cut at its start, whole on one row; Up goes to the parent', (tester) async {
    const deep = '/srv/app/releases/2026-12-04/build-0042/static/assets/images';
    await pumpPhoneSftp(tester, webFolders: {
      '/srv/app/releases/2026-12-04',
      '/srv/app/releases/2026-12-04/build-0042',
      '/srv/app/releases/2026-12-04/build-0042/static',
      '/srv/app/releases/2026-12-04/build-0042/static/assets',
      deep,
    }, webFiles: {'$deep/logo.png': 'png'});
    unawaited(pane(tester).navigateTo(deep));
    await settlePhoneSftp(tester);
    expect(find.text('logo.png'), findsOneWidget);
    final shown = tester.widget<Text>(find.byKey(const ValueKey('sftp-phone-path-text'))).data!;
    expect(shown, startsWith('…'), reason: 'cut at the start');
    expect(shown, endsWith('/assets/images'), reason: 'the end, which says where one is, is kept');
    final text = find.byKey(const ValueKey('sftp-phone-path-text'));
    expect(tester.getRect(text).right, lessThanOrEqualTo(tester.getRect(find.byKey(const ValueKey('sftp-phone-path'))).right));

    await tester.tap(find.byKey(const ValueKey('sftp-phone-up')));
    await settlePhoneSftp(tester);
    expect(pane(tester).currentPath, '/srv/app/releases/2026-12-04/build-0042/static/assets');
  });

  testWidgets('a tap on the folder row types a path to go to', (tester) async {
    await pumpPhoneSftp(tester);
    await tester.tap(find.byKey(const ValueKey('sftp-phone-path')));
    await tester.pump();
    final field = find.descendant(of: find.byType(SftpPane), matching: find.byType(TextField)).first;
    await tester.enterText(field, '/srv/app/logs');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await settlePhoneSftp(tester);
    expect(pane(tester).currentPath, '/srv/app/logs');
    expect(find.text('app.log'), findsOneWidget);
  });

  testWidgets('the search filters the folder as it is typed, and clears', (tester) async {
    await pumpPhoneSftp(tester);
    await tester.enterText(find.byKey(const ValueKey('sftp-phone-search')), 'notes');
    await tester.pump();
    expect(row('notes.txt'), findsOneWidget);
    expect(row('deploy.sh'), findsNothing);
    expect(row('logs'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('sftp-phone-search-clear')));
    await tester.pump();
    expect(row('deploy.sh'), findsOneWidget);
  });

  testWidgets("the folder's sheet offers what is done in the folder, the sort and hidden files", (tester) async {
    await pumpPhoneSftp(tester);
    await openFolderSheet(tester);
    for (final (key, label) in [
      ('folder-upload', en.sftpUpload),
      ('folder-new-folder', en.sftpNewFolderEllipsis),
      ('folder-new-file', en.sftpNewFileEllipsis),
      ('folder-refresh', en.refresh),
      ('folder-terminal', en.sftpOpenTerminalHere),
      ('folder-copy-path', en.sftpCopyCurrentPath),
      ('sort-name', en.sftpColumnName),
      ('sort-size', en.sftpColumnSize),
      ('sort-modified', en.sftpColumnModified),
      ('hidden-systemOnly', en.sftpHideSystemOnly),
      ('hidden-hiddenAndSystem', en.sftpHideHiddenAndSystem),
      ('hidden-none', en.sftpShowAllFiles),
      ('bookmark-toggle', en.sftpBookmarkThisFolder),
    ]) {
      await showInSheet(tester, key);
      expect(find.descendant(of: find.byKey(ValueKey('sftp-phone-$key')), matching: find.text(label)), findsOneWidget,
          reason: key);
    }
    await showInSheet(tester, 'sort-name');
    expect(find.text(en.sftpPhoneSortAscending), findsOneWidget, reason: 'by name, ascending, at first');
  });

  testWidgets('sorting by size, then the other way round', (tester) async {
    await pumpPhoneSftp(tester, webFiles: {'/srv/app/big.tar': 'x' * 400});
    const files = ['notes.txt', 'deploy.sh', 'big.tar'];
    expect(rowOrder(tester, files), ['big.tar', 'deploy.sh', 'notes.txt'], reason: 'by name');
    await openFolderSheet(tester);
    await tapInSheet(tester, 'sort-size');
    expect(rowOrder(tester, files), ['notes.txt', 'deploy.sh', 'big.tar'], reason: 'smallest first');
    await openFolderSheet(tester);
    await showInSheet(tester, 'sort-size');
    expect(find.text(en.sftpPhoneSortAscending), findsOneWidget);
    await tapInSheet(tester, 'sort-size');
    expect(rowOrder(tester, files), ['big.tar', 'deploy.sh', 'notes.txt'], reason: 'largest first');
    await openFolderSheet(tester);
    await showInSheet(tester, 'sort-size');
    expect(find.text(en.sftpPhoneSortDescending), findsOneWidget);
  });

  testWidgets('hidden files: shown and hidden again from the sheet (the setting Settings has)', (tester) async {
    final files = await pumpPhoneSftp(tester, webFiles: {'/srv/app/.env': 'DEMO=1'});
    files.container.read(sftpHiddenLevelProvider.notifier).setLevel(SftpHiddenLevel.hiddenAndSystem);
    await settlePhoneSftp(tester);
    expect(row('.env'), findsNothing);
    await openFolderSheet(tester);
    await tapInSheet(tester, 'hidden-none');
    expect(row('.env'), findsOneWidget);
    await openFolderSheet(tester);
    await tapInSheet(tester, 'hidden-hiddenAndSystem');
    expect(row('.env'), findsNothing);
  });

  testWidgets('New file in the sheet asks for its name and makes it on the host', (tester) async {
    final files = await pumpPhoneSftp(tester);
    await openFolderSheet(tester);
    await tapInSheet(tester, 'folder-new-file');
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, 'todo.txt');
    await tester.tap(find.text(en.create).last);
    await settlePhoneSftpUntil(tester, () => files.web.files.containsKey('/srv/app/todo.txt'));
    expect(files.web.files.keys, contains('/srv/app/todo.txt'));
    expect(row('todo.txt'), findsOneWidget);
  });

  testWidgets('a pull lists the folder again', (tester) async {
    final files = await pumpPhoneSftp(tester);
    files.web.files['/srv/app/arrived.txt'] = PlayedFile('new'.codeUnits);
    expect(row('arrived.txt'), findsNothing);
    await tester.fling(find.byKey(const ValueKey('sftp-phone-list')), const Offset(0, 400), 1200);
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await settlePhoneSftp(tester);
    await tester.pump(const Duration(seconds: 1));
    expect(row('arrived.txt'), findsOneWidget);
    expect(row('notes.txt'), findsOneWidget);
  });

  testWidgets("the system's Back ends a selection before it leaves", (tester) async {
    await pumpPhoneSftp(tester);
    await tester.longPress(row('notes.txt'));
    await tester.pump();
    expect(find.byKey(const ValueKey('sftp-phone-selection-bar')), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pump();
    expect(find.byKey(const ValueKey('sftp-phone-selection-bar')), findsNothing);
    expect(find.byType(SftpPane), findsOneWidget, reason: 'still on the files');
  });
}
