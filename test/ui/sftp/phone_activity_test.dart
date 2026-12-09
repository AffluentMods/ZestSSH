import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/sftp_transfers_provider.dart';
import 'package:zestssh/ui/screens/sftp/widgets/transfer_queue_panel.dart';

import '../../helpers/phone_sftp_harness.dart';

/// The phone's Activity (5.2): one bar at the bottom, clear of the system's
/// navigation bar, that says what runs and how far it is, and opens the whole
/// queue (cancel, retry, Undo) in a sheet. Made-up hosts and files only.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final en = lookupAppLocalizations(const Locale('en'));

  final bar = find.byKey(const ValueKey('sftp-phone-activity'));
  String line(WidgetTester tester) => tester.widget<Text>(find.byKey(const ValueKey('sftp-phone-activity-line'))).data!;

  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    testWidgets('${platform.name}: a bar, not the panel, at the bottom above the navigation bar, 48 high', (tester) async {
      await pumpPhoneSftp(tester, platform: platform);
      tester.view.padding = const FakeViewPadding(bottom: 34);
      tester.view.viewPadding = const FakeViewPadding(bottom: 34);
      await settlePhoneSftp(tester, rounds: 2);
      expect(bar, findsOneWidget);
      expect(find.byType(TransferQueuePanel), findsNothing, reason: "the computer's panel is not on a phone's screen");
      final box = tester.getRect(bar);
      expect(box.height, greaterThanOrEqualTo(48));
      expect(box.bottom, lessThanOrEqualTo(844 - 34), reason: 'inside the safe area');
      expect(box.bottom, greaterThan(844 - 34 - 2), reason: 'at the bottom');
      expect(line(tester), en.sftpActivityNone);
      expect(find.byKey(const ValueKey('sftp-phone-activity-progress')), findsNothing);
    });
  }

  testWidgets('it says what runs with its progress, and opens the queue in a sheet', (tester) async {
    final files = await pumpPhoneSftp(tester);
    files.container.read(sftpTransfersProvider.notifier).add(TransferItem(
          id: 't1',
          localPath: '/storage/emulated/0/Download/release-2026.tar',
          remotePath: '/srv/app/release-2026.tar',
          fileName: 'release-2026.tar',
          direction: TransferDirection.download,
          totalBytes: 1000,
          transferredBytes: 400,
          status: TransferStatus.active,
        ));
    // (The queue is published a few times a second.)
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pump();
    expect(line(tester), startsWith(en.sftpActivityRunning(1)));
    final progress = tester.widget<LinearProgressIndicator>(find.byKey(const ValueKey('sftp-phone-activity-progress')));
    expect(progress.value, closeTo(0.4, 0.001));

    await tester.tap(bar);
    await tester.pumpAndSettle();
    final sheet = find.byKey(const ValueKey('sftp-phone-activity-sheet'));
    expect(sheet, findsOneWidget);
    expect(find.descendant(of: sheet, matching: find.text('release-2026.tar')), findsWidgets,
        reason: 'its list open, with the transfer');
  });
}
