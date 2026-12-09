import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/ui/screens/sftp/sftp_dual_pane_screen.dart';
import 'package:zestssh/utils/byte_size.dart';

import '../../helpers/phone_sftp_harness.dart';
import '../../helpers/played_sftp_host.dart';

/// The phone's Share (5.2): files (never a folder, which is refused with why)
/// up to 100 MB together are read from where they are and handed to the
/// system's share sheet (ConnectionShareService.shareFiles), here a stand-in
/// that keeps what it was given. Made-up hosts and files only.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final en = lookupAppLocalizations(const Locale('en'));

  late List<Map<String, List<int>>> shared;
  setUp(() {
    shared = [];
    debugSftpShareFiles = (files) async => shared.add(files);
  });
  tearDown(() => debugSftpShareFiles = null);

  Finder row(String name) => find.byKey(ValueKey('sftp-phone-row-$name'));

  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    testWidgets('${platform.name}: two files selected, Share hands their names and bytes to the share sheet',
        (tester) async {
      await pumpPhoneSftp(tester, platform: platform);
      await tester.longPress(row('notes.txt'));
      await tester.pump();
      await tester.tap(row('deploy.sh'));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('sftp-phone-bar-share')));
      await settlePhoneSftpUntil(tester, () => shared.isNotEmpty);
      expect(shared, hasLength(1));
      expect(shared.single.keys.toSet(), {'notes.txt', 'deploy.sh'});
      expect(String.fromCharCodes(shared.single['notes.txt']!), 'notes for the demo');
      expect(String.fromCharCodes(shared.single['deploy.sh']!), '#!/bin/sh\necho deploy\n');
    });
  }

  testWidgets("a file's sheet shares it; a folder's sheet says why it cannot", (tester) async {
    await pumpPhoneSftp(tester);
    await tester.tap(find.byKey(const ValueKey('sftp-phone-row-more-logs')));
    await tester.pumpAndSettle();
    final folderShare = tester.widget<ListTile>(find.byKey(const ValueKey('sftp-phone-item-share')));
    expect(folderShare.enabled, isFalse);
    expect(find.descendant(of: find.byKey(const ValueKey('sftp-phone-item-share')),
        matching: find.text(en.sftpPhoneShareFilesOnly)), findsOneWidget);
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('sftp-phone-row-more-notes.txt')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('sftp-phone-item-share')));
    await settlePhoneSftpUntil(tester, () => shared.isNotEmpty);
    expect(shared.single.keys, ['notes.txt']);
  });

  testWidgets('a selection with a folder in it is refused, with why, and nothing is shared', (tester) async {
    await pumpPhoneSftp(tester);
    await tester.longPress(row('notes.txt'));
    await tester.pump();
    await tester.tap(row('logs'));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('sftp-phone-bar-share')));
    await settlePhoneSftp(tester);
    expect(find.text(en.sftpPhoneShareFilesOnly), findsOneWidget);
    expect(shared, isEmpty);
  });

  testWidgets('more than 100 MB together is refused, with how much, and nothing is read or shared', (tester) async {
    final files = await pumpPhoneSftp(tester, webFiles: {'/srv/app/backup.tar': 'x'});
    files.web.files['/srv/app/backup.tar'] = PlayedFile('x'.codeUnits)..reportsSize = 150 * 1024 * 1024;
    await tester.fling(find.byKey(const ValueKey('sftp-phone-list')), const Offset(0, 400), 1200);
    await tester.pump(const Duration(seconds: 1));
    await settlePhoneSftp(tester);
    await tester.pump(const Duration(seconds: 1));
    files.web.asked.clear();
    await tester.tap(find.byKey(const ValueKey('sftp-phone-row-more-backup.tar')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('sftp-phone-item-share')));
    await settlePhoneSftp(tester);
    expect(find.text(en.sftpPhoneShareTooBig(formatByteSize(150 * 1024 * 1024), formatByteSize(100 * 1024 * 1024))),
        findsOneWidget);
    expect(shared, isEmpty);
    expect(files.web.asked.where((r) => r.startsWith('open')), isEmpty, reason: 'nothing read');
  });

  testWidgets("this device's files are shared too", (tester) async {
    await pumpPhoneSftp(tester);
    await tester.tap(find.byKey(const ValueKey('sftp-phone-source')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('sftp-phone-place-local')));
    await tester.pump(const Duration(milliseconds: 400));
    await settlePhoneSftp(tester);
    await tester.tap(find.byKey(const ValueKey('sftp-phone-row-more-IMG_0042.jpg')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('sftp-phone-item-share')));
    await settlePhoneSftpUntil(tester, () => shared.isNotEmpty);
    expect(String.fromCharCodes(shared.single['IMG_0042.jpg']!), 'photo');
  });
}
