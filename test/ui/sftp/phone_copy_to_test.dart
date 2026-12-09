import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/ui/screens/sftp/widgets/sftp_pane.dart';

import '../../helpers/phone_sftp_harness.dart';

/// The phone's Copy to... (5.2): another place is picked (this device or
/// another open host, never the one the files are on), then a question names
/// it and has the folder to copy into, filled in with the folder last open
/// there (or its home), which can be changed. The copy lands there and nowhere
/// else. Made-up hosts and files only.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final en = lookupAppLocalizations(const Locale('en'));

  Finder row(String name) => find.byKey(ValueKey('sftp-phone-row-$name'));
  SftpPaneState pane(WidgetTester tester) => tester.state<SftpPaneState>(find.byType(SftpPane));
  Finder folderField() => find.byType(TextField).last;

  Future<void> copyFromSheet(WidgetTester tester, String name) async {
    await tester.tap(find.byKey(ValueKey('sftp-phone-row-more-$name')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('sftp-phone-item-copy-to')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('sftp-phone-copy-sheet')), findsOneWidget);
  }

  Future<void> choosePlace(WidgetTester tester, String key) async {
    await tester.tap(find.byKey(const ValueKey('sftp-phone-source')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(ValueKey('sftp-phone-place-$key')));
    await tester.pump(const Duration(milliseconds: 400));
    await settlePhoneSftp(tester);
  }

  testWidgets('a file of web-01 to db-01: the places are this device and db-01, the question names db-01 with its '
      'home, and the copy lands in the folder typed, on db-01 alone', (tester) async {
    final files = await pumpPhoneSftp(tester);
    await copyFromSheet(tester, 'notes.txt');
    expect(find.byKey(const ValueKey('sftp-phone-copy-dest-local')), findsOneWidget);
    expect(find.byKey(const ValueKey('sftp-phone-copy-dest-s2')), findsOneWidget);
    expect(find.byKey(const ValueKey('sftp-phone-copy-dest-s1')), findsNothing, reason: 'not where it is');
    await tester.tap(find.byKey(const ValueKey('sftp-phone-copy-dest-s2')));
    await settlePhoneSftp(tester);
    await tester.pumpAndSettle();
    expect(find.text(en.sftpCopyItems(1)), findsOneWidget);
    expect(find.text(en.sftpPhoneCopyToHost('db-01')), findsOneWidget, reason: 'the host shown before copying');
    expect(find.text(en.sftpPhoneCopyToFolder), findsOneWidget);
    expect(tester.widget<TextField>(folderField()).controller!.text, '/var/db', reason: "db-01's home");
    await tester.enterText(folderField(), '/var/db/backups');
    await tester.tap(find.text(en.copy).last);
    await settlePhoneSftpUntil(tester, () => files.db.files.containsKey('/var/db/backups/notes.txt'));
    expect(String.fromCharCodes(files.db.files['/var/db/backups/notes.txt']!.bytes), 'notes for the demo');
    expect(files.db.files.keys.where((k) => k == '/var/db/notes.txt'), isEmpty, reason: 'the folder typed only');
    expect(File('${files.device.path}/notes.txt').existsSync(), isFalse, reason: 'not this device');
    expect(files.web.files.keys, contains('/srv/app/notes.txt'), reason: 'a copy: the file stays');
    expect(pane(tester).currentPath, '/srv/app', reason: 'the pane stays where it was');
  });

  testWidgets('the folder is filled in with the one last open on that place', (tester) async {
    final files = await pumpPhoneSftp(tester);
    await choosePlace(tester, 's2');
    unawaited(pane(tester).navigateTo('/var/db/backups'));
    await settlePhoneSftp(tester);
    await choosePlace(tester, 's1');
    expect(pane(tester).currentPath, '/srv/app');
    await copyFromSheet(tester, 'deploy.sh');
    await tester.tap(find.byKey(const ValueKey('sftp-phone-copy-dest-s2')));
    await settlePhoneSftp(tester);
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(folderField()).controller!.text, '/var/db/backups');
    await tester.tap(find.text(en.copy).last);
    await settlePhoneSftpUntil(tester, () => files.db.files.containsKey('/var/db/backups/deploy.sh'));
    expect(files.db.files.keys, contains('/var/db/backups/deploy.sh'));
  });

  testWidgets('two files selected, Copy to this device: in the folder last open there, nowhere else', (tester) async {
    final files = await pumpPhoneSftp(tester);
    await choosePlace(tester, 'local');
    await choosePlace(tester, 's1');
    await tester.longPress(row('notes.txt'));
    await tester.pump();
    await tester.tap(row('deploy.sh'));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('sftp-phone-bar-copy-to')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('sftp-phone-copy-dest-local')));
    await settlePhoneSftp(tester);
    await tester.pumpAndSettle();
    expect(find.text(en.sftpCopyItems(2)), findsOneWidget);
    expect(tester.widget<TextField>(folderField()).controller!.text, files.device.path);
    await tester.tap(find.text(en.copy).last);
    await settlePhoneSftp(tester);
    await tester.tap(find.byKey(const ValueKey('transfer-selection-go')));
    await settlePhoneSftpUntil(tester, () => File('${files.device.path}/deploy.sh').existsSync());
    expect(File('${files.device.path}/notes.txt').readAsStringSync(), 'notes for the demo');
    expect(File('${files.device.path}/deploy.sh').existsSync(), isTrue);
    expect(files.db.files.keys.where((k) => k.endsWith('notes.txt')), isEmpty, reason: 'not the other host');
  });
}
