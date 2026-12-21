import 'dart:io';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/sftp_transfers_provider.dart';
import 'package:zestssh/ui/screens/sftp/sftp_dual_pane_screen.dart';
import 'package:zestssh/ui/screens/sftp/widgets/transfer_queue_panel.dart';

import '../../helpers/phone_sftp_harness.dart';

/// The phone's Save (5.2): a host's files and folders, one or several, go into
/// this device's downloads (downloadSaveFolder: Android's Download folder, the
/// ZestSSH folder in Files on an iPhone), through the same transfer as a drop
/// (its questions, Activity and sudo), and a message says where they went. The
/// folder is the test's own here. Made-up hosts and files only.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final en = lookupAppLocalizations(const Locale('en'));

  late Directory saves;
  setUp(() {
    saves = Directory.systemTemp.createTempSync('zest_phone_saves_');
    debugSftpSaveFolder = () async => saves;
  });
  tearDown(() {
    debugSftpSaveFolder = null;
    saves.deleteSync(recursive: true);
  });

  Finder row(String name) => find.byKey(ValueKey('sftp-phone-row-$name'));

  testWidgets('Android: two files and a folder selected, Save: all of them in the folder, and it is said where',
      (tester) async {
    final files = await pumpPhoneSftp(tester);
    await tester.longPress(row('notes.txt'));
    await tester.pump();
    await tester.tap(row('deploy.sh'));
    await tester.tap(row('logs'));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('sftp-phone-bar-save')));
    await settlePhoneSftp(tester);
    // Several: the transfer's own question first, as for a drop.
    await tester.tap(find.byKey(const ValueKey('transfer-selection-go')));
    await settlePhoneSftpUntil(tester, () => find.text(en.sftpPhoneSavedTo(3, saves.path)).evaluate().isNotEmpty);
    expect(File('${saves.path}/notes.txt').readAsStringSync(), 'notes for the demo');
    expect(File('${saves.path}/deploy.sh').existsSync(), isTrue);
    expect(File('${saves.path}/logs/app.log').readAsStringSync(), 'started\n');
    expect(find.text(en.sftpPhoneSavedTo(3, saves.path)), findsOneWidget);
    expect(find.byKey(const ValueKey('sftp-phone-selection-bar')), findsNothing, reason: 'the selection is let go');
    final done = files.container.read(sftpTransfersProvider).where((t) => t.status == TransferStatus.completed);
    expect(done, hasLength(3), reason: 'in Activity, as any transfer');
  });

  testWidgets("iOS: a file's Save says it is in the ZestSSH folder in Files", (tester) async {
    await pumpPhoneSftp(tester, platform: TargetPlatform.iOS);
    await tester.tap(find.byKey(const ValueKey('sftp-phone-row-more-notes.txt')));
    await tester.pumpAndSettle();
    expect(find.text(en.sftpPhoneSaveToDevice), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('sftp-phone-item-save')));
    await settlePhoneSftpUntil(
        tester, () => find.text(en.sftpPhoneSavedTo(1, en.sftpPlaceIosFiles)).evaluate().isNotEmpty);
    expect(File('${saves.path}/notes.txt').readAsStringSync(), 'notes for the demo');
    expect(find.text(en.sftpPhoneSavedTo(1, en.sftpPlaceIosFiles)), findsOneWidget);
  });

  testWidgets('a file already there is asked about, not replaced unasked', (tester) async {
    File('${saves.path}/notes.txt').writeAsStringSync('mine');
    await pumpPhoneSftp(tester);
    await tester.tap(find.byKey(const ValueKey('sftp-phone-row-more-notes.txt')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('sftp-phone-item-save')));
    await settlePhoneSftp(tester);
    expect(find.text(en.sftpOverwriteKeepBoth), findsWidgets, reason: "the drop's question about a file there");
    expect(File('${saves.path}/notes.txt').readAsStringSync(), 'mine');
  });

  testWidgets("this device's files offer no Save", (tester) async {
    await pumpPhoneSftp(tester);
    await tester.tap(find.byKey(const ValueKey('sftp-phone-source')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('sftp-phone-place-local')));
    await tester.pump(const Duration(milliseconds: 400));
    await settlePhoneSftp(tester);
    expect(row('IMG_0042.jpg'), findsOneWidget);
    await tester.longPress(row('IMG_0042.jpg'));
    await tester.pump();
    expect(find.byKey(const ValueKey('sftp-phone-bar-save')), findsNothing);
  });
}
