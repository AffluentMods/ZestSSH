import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/ui/screens/sftp/widgets/sftp_pane.dart';

import '../../helpers/phone_sftp_harness.dart';

/// The phone's rows (5.2): two lines, 56 high, a tap opens (a folder is
/// entered; on a computer a tap only selected and opening took a double
/// click), a long press starts selecting with a box on every row and the
/// selection's bar at the bottom, and each row's ... opens its own sheet of
/// actions. No row is dragged. Made-up hosts and files only.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final en = lookupAppLocalizations(const Locale('en'));

  Finder row(String name) => find.byKey(ValueKey('sftp-phone-row-$name'));
  final bar = find.byKey(const ValueKey('sftp-phone-selection-bar'));
  final count = find.byKey(const ValueKey('sftp-phone-select-count'));
  SftpPaneState pane(WidgetTester tester) => tester.state<SftpPaneState>(find.byType(SftpPane));

  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    testWidgets('${platform.name}: rows are two lines, at least 48 high (56), and none is dragged', (tester) async {
      await pumpPhoneSftp(tester, platform: platform);
      for (final name in ['logs', 'releases', 'deploy.sh', 'notes.txt']) {
        final size = tester.getSize(row(name));
        expect(size.height, greaterThanOrEqualTo(48), reason: name);
        expect(size.height, kSftpPhoneRowHeight, reason: name);
        expect(size.width, greaterThan(380), reason: 'the whole width: $name');
      }
      // A file says its size and date on its second line; a folder its date alone.
      final notes = find.descendant(of: row('notes.txt'), matching: find.byType(Text));
      expect(tester.widgetList<Text>(notes).map((t) => t.data).any((d) => d != null && d.contains('18 B')), isTrue);
      final logsLines = tester.widgetList<Text>(find.descendant(of: row('logs'), matching: find.byType(Text))).toList();
      expect(logsLines, hasLength(2));
      expect(logsLines.last.data, isNot(contains(' B')), reason: 'a folder shows no size');
      expect(find.byType(Draggable<PaneDragPayload>), findsNothing);
      expect(find.byType(DragTarget<PaneDragPayload>), findsNothing);
      expect(find.byType(Checkbox), findsNothing, reason: 'boxes only while selecting');
    });
  }

  testWidgets('a tap opens a folder', (tester) async {
    await pumpPhoneSftp(tester);
    await tester.tap(row('logs'));
    await settlePhoneSftp(tester);
    expect(pane(tester).currentPath, '/srv/app/logs');
    expect(find.text('app.log'), findsOneWidget);
    expect(bar, findsNothing, reason: 'a tap opens, it does not select');
  });

  testWidgets('a long press selects: boxes, the bar with its count, taps add and take out, Select all, and the way out',
      (tester) async {
    await pumpPhoneSftp(tester);
    expect(bar, findsNothing);
    await tester.longPress(row('notes.txt'));
    await tester.pump();
    expect(bar, findsOneWidget);
    expect(tester.widget<Text>(count).data, en.hostBulkActionSelectedCount(1));
    expect(find.byType(Checkbox), findsNWidgets(4));
    expect(tester.widget<Checkbox>(find.byKey(const ValueKey('sftp-phone-row-check-notes.txt'))).value, isTrue);
    for (final id in ['permissions', 'delete']) {
      expect(find.byKey(ValueKey('sftp-phone-bar-$id')), findsOneWidget, reason: id);
    }
    expect(tester.getSize(find.byKey(const ValueKey('sftp-phone-bar-delete'))).height, greaterThanOrEqualTo(48));

    // While selecting, a tap adds a row rather than opening it.
    await tester.tap(row('logs'));
    await tester.pump();
    expect(tester.widget<Text>(count).data, en.hostBulkActionSelectedCount(2));
    expect(pane(tester).currentPath, '/srv/app', reason: 'not opened');
    await tester.tap(row('notes.txt'));
    await tester.pump();
    expect(tester.widget<Text>(count).data, en.hostBulkActionSelectedCount(1));

    await tester.tap(find.byKey(const ValueKey('sftp-phone-select-all')));
    await tester.pump();
    expect(tester.widget<Text>(count).data, en.hostBulkActionSelectedCount(4));

    await tester.tap(find.byKey(const ValueKey('sftp-phone-select-close')));
    await tester.pump();
    expect(bar, findsNothing);
    expect(find.byType(Checkbox), findsNothing);
  });

  testWidgets("a file's ... sheet offers what the computer's menu does for it", (tester) async {
    await pumpPhoneSftp(tester);
    await tester.tap(find.byKey(const ValueKey('sftp-phone-row-more-notes.txt')));
    await tester.pumpAndSettle();
    final sheet = find.byKey(const ValueKey('sftp-phone-item-sheet'));
    expect(sheet, findsOneWidget);
    expect(find.descendant(of: sheet, matching: find.text('notes.txt')), findsOneWidget);
    for (final (id, label) in [
      ('open', en.sftpOpenInEditor),
      ('tail', en.sftpFollowLiveTail),
      ('rename', en.sftpRenameEllipsis),
      ('permissions', en.sftpPermissionsEllipsis),
      ('copy-path', en.sftpCopyPathAction),
      ('delete', en.delete),
    ]) {
      expect(find.descendant(of: find.byKey(ValueKey('sftp-phone-item-$id')), matching: find.text(label)), findsOneWidget,
          reason: id);
    }
    expect(find.byKey(const ValueKey('sftp-phone-item-terminal')), findsNothing, reason: 'a folder has it, a file not');
  });

  testWidgets("a folder's ... sheet: Open, a terminal there, no tail; Open enters it", (tester) async {
    await pumpPhoneSftp(tester);
    await tester.tap(find.byKey(const ValueKey('sftp-phone-row-more-logs')));
    await tester.pumpAndSettle();
    expect(find.descendant(of: find.byKey(const ValueKey('sftp-phone-item-open')), matching: find.text(en.hostsHomeMenuOpen)),
        findsOneWidget);
    expect(find.byKey(const ValueKey('sftp-phone-item-terminal')), findsOneWidget);
    expect(find.byKey(const ValueKey('sftp-phone-item-tail')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('sftp-phone-item-open')));
    await tester.pump(const Duration(milliseconds: 400));
    await settlePhoneSftp(tester);
    expect(pane(tester).currentPath, '/srv/app/logs');
  });

  testWidgets('Delete in the ... sheet asks, then the row goes (held, as on a computer)', (tester) async {
    await pumpPhoneSftp(tester);
    await tester.tap(find.byKey(const ValueKey('sftp-phone-row-more-notes.txt')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('sftp-phone-item-delete')));
    await tester.pumpAndSettle();
    expect(find.text(en.sftpDeleteConfirmTitle('"notes.txt"')), findsOneWidget);
    await tester.tap(find.text(en.delete).last);
    await settlePhoneSftp(tester);
    expect(row('notes.txt'), findsNothing);
  });

  testWidgets("Permissions in the selection's bar asks for the selected rows", (tester) async {
    await pumpPhoneSftp(tester);
    await tester.longPress(row('notes.txt'));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('sftp-phone-bar-permissions')));
    await tester.pumpAndSettle();
    expect(find.textContaining('/srv/app/notes.txt'), findsWidgets, reason: 'the permissions dialog names the file');
  });
}
