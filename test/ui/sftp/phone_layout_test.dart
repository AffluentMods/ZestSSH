import 'dart:async';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/core_providers.dart' show databaseProvider;
import 'package:zestssh/ui/screens/sftp/widgets/sftp_locations_rail.dart';
import 'package:zestssh/ui/screens/sftp/widgets/sftp_pane.dart';
import 'package:zestssh/ui/widgets/host_row.dart';
import 'package:zestssh/ui/widgets/split_pane.dart';

import '../../helpers/phone_sftp_harness.dart';

/// The phone's file screen (5.2): where the screen is narrower than 600 and is
/// not a computer's shell nor the dock, one pane the whole height, opening on
/// the session's host, with a switcher of places at its head (this device and
/// the open hosts) that goes back to the folder each place was last at. A tablet
/// at its full width, a computer (a narrow window too) and the dock keep the two
/// panes as they were. Made-up hosts and files only.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final en = lookupAppLocalizations(const Locale('en'));

  final phoneLayout = find.byKey(const ValueKey('sftp-phone-layout'));
  final switcher = find.byKey(const ValueKey('sftp-phone-source'));
  SftpPaneState pane(WidgetTester tester) => tester.state<SftpPaneState>(find.byType(SftpPane));

  Future<void> choosePlace(WidgetTester tester, String key) async {
    await tester.tap(switcher);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('sftp-phone-source-sheet')), findsOneWidget);
    await tester.tap(find.byKey(ValueKey('sftp-phone-place-$key')));
    // (Not pumpAndSettle: the pane's spinner turns until the played host answers.)
    await tester.pump(const Duration(milliseconds: 400));
    await settlePhoneSftp(tester);
  }

  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    testWidgets('${platform.name} phone 390 x 844: one pane the whole height, on the session\'s host', (tester) async {
      await pumpPhoneSftp(tester, platform: platform);
      expect(phoneLayout, findsOneWidget);
      expect(find.byType(SftpPane), findsOneWidget);
      expect(find.byType(SplitPane), findsNothing);
      expect(find.byType(SftpLocationsRail), findsNothing);
      expect(find.text('notes.txt'), findsOneWidget, reason: "web-01's files");
      expect(find.descendant(of: switcher, matching: find.text('web-01')), findsOneWidget);
      expect(find.byKey(const ValueKey('sftp-phone-place-dot')), findsOneWidget, reason: 'the host has its status dot');
      final paneBox = tester.getRect(find.byType(SftpPane));
      expect(paneBox.top, lessThan(10), reason: 'from the top of the screen');
      expect(paneBox.height, greaterThan(844 * 0.75), reason: 'most of the height, not half of it');
    });
  }

  testWidgets("a saved host's place shows the host's own icon; a session of no saved host the server glyph",
      (tester) async {
    final files = await pumpPhoneSftp(tester);
    final head = find.descendant(of: switcher, matching: find.byType(HostGlyph));
    expect(head, findsNothing, reason: 'no saved host c-s1 yet: the fallback glyph');
    expect(find.descendant(of: switcher, matching: find.byIcon(LucideIcons.server)), findsOneWidget);
    final db = files.container.read(databaseProvider);
    await tester.runAsync(() => db.into(db.connections).insert(ConnectionsCompanion.insert(
          id: 'c-s1',
          label: 'web-01',
          host: 'web-01.example.com',
          createdAt: DateTime.utc(2026, 12, 4),
          updatedAt: DateTime.utc(2026, 12, 4),
        )));
    await tester.pump(const Duration(milliseconds: 300));
    await settlePhoneSftp(tester);
    expect(head, findsOneWidget, reason: 'web-01 is a saved host now: its own icon, as on its card');
    expect(find.descendant(of: switcher, matching: find.byIcon(LucideIcons.server)), findsNothing);
    expect(find.byKey(const ValueKey('sftp-phone-place-dot')), findsOneWidget, reason: 'with its status dot');
    await tester.tap(switcher);
    await tester.pumpAndSettle();
    expect(find.descendant(of: find.byKey(const ValueKey('sftp-phone-place-s1')), matching: find.byType(HostGlyph)),
        findsOneWidget);
    expect(find.descendant(of: find.byKey(const ValueKey('sftp-phone-place-s2')), matching: find.byType(HostGlyph)),
        findsNothing, reason: 'db-01 is no saved host');
  });

  testWidgets('a tablet in split view, 500 wide: the phone\'s one pane too', (tester) async {
    await pumpPhoneSftp(tester, size: const Size(500, 900));
    expect(phoneLayout, findsOneWidget);
    expect(find.byType(SftpPane), findsOneWidget);
  });

  testWidgets('a tablet at 800 wide keeps the two panes and the rail', (tester) async {
    await pumpPhoneSftp(tester, size: const Size(800, 1280));
    expect(phoneLayout, findsNothing);
    expect(tester.widget<SplitPane>(find.byType(SplitPane)).axis, Axis.horizontal);
    expect(find.byType(SftpPane), findsNWidgets(2));
    expect(find.byType(SftpLocationsRail), findsOneWidget);
  });

  testWidgets('a computer is unchanged, a narrow window too', (tester) async {
    await pumpPhoneSftp(tester, platform: TargetPlatform.windows, size: const Size(390, 844), touch: false);
    expect(phoneLayout, findsNothing);
    expect(find.byType(SftpPane), findsNWidgets(2));
    expect(tester.widget<SplitPane>(find.byType(SplitPane)).axis, Axis.vertical);
  });

  testWidgets('the dock beside a terminal is unchanged on a phone\'s width', (tester) async {
    await pumpPhoneSftp(tester, size: const Size(390, 844), docked: true);
    expect(phoneLayout, findsNothing);
    expect(find.byKey(const ValueKey('sftp-toolbar-up')), findsOneWidget, reason: "the dock's own header");
  });

  testWidgets('turning a tablet changes between one pane and two', (tester) async {
    await pumpPhoneSftp(tester, size: const Size(500, 900));
    expect(phoneLayout, findsOneWidget);
    tester.view.physicalSize = const Size(900, 500);
    await settlePhoneSftp(tester);
    expect(phoneLayout, findsNothing);
    expect(find.byType(SftpPane), findsNWidgets(2));
    tester.view.physicalSize = const Size(500, 900);
    await settlePhoneSftp(tester);
    expect(phoneLayout, findsOneWidget);
  });

  testWidgets('the switcher lists the host, this device and the other open hosts, and each place opens at the folder '
      'it was last at', (tester) async {
    final files = await pumpPhoneSftp(tester);
    await tester.tap(switcher);
    await tester.pumpAndSettle();
    final sheet = find.byKey(const ValueKey('sftp-phone-source-sheet'));
    expect(find.descendant(of: sheet, matching: find.text(en.sftpPhoneFilesOn)), findsOneWidget);
    for (final key in ['s1', 'local', 's2', 'connect']) {
      expect(find.byKey(ValueKey('sftp-phone-place-$key')), findsOneWidget, reason: key);
    }
    final order = [
      for (final key in ['s1', 'local', 's2']) tester.getTopLeft(find.byKey(ValueKey('sftp-phone-place-$key'))).dy,
    ];
    expect(order, orderedEquals([...order]..sort()), reason: 'the host in front, this device, then the others');
    expect(find.descendant(of: find.byKey(const ValueKey('sftp-phone-place-s2')), matching: find.text('db-01')),
        findsOneWidget);
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();

    // On web-01 into logs.
    unawaited(pane(tester).navigateTo('/srv/app/logs'));
    await settlePhoneSftp(tester);
    expect(find.text('app.log'), findsOneWidget);

    // db-01: its own files, into backups.
    await choosePlace(tester, 's2');
    expect(find.text('db.conf'), findsOneWidget);
    expect(find.descendant(of: switcher, matching: find.text('db-01')), findsOneWidget);
    unawaited(pane(tester).navigateTo('/var/db/backups'));
    await settlePhoneSftp(tester);
    expect(pane(tester).currentPath, '/var/db/backups');

    // This device.
    await choosePlace(tester, 'local');
    expect(find.text('IMG_0042.jpg'), findsOneWidget);
    expect(pane(tester).currentPath, files.device.path);

    // Back to web-01: in logs again, and to db-01: in backups again.
    await choosePlace(tester, 's1');
    expect(pane(tester).currentPath, '/srv/app/logs');
    expect(find.text('app.log'), findsOneWidget);
    await choosePlace(tester, 's2');
    expect(pane(tester).currentPath, '/var/db/backups');
    expect(find.byType(SftpPane), findsOneWidget);
  });
}
