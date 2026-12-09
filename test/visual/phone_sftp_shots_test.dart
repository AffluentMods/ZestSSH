import 'dart:async';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/theme/app_colors.dart';
import 'package:zestssh/theme/themes/all_themes.dart';
import 'package:zestssh/ui/screens/sftp/widgets/sftp_pane.dart';

import '../helpers/phone_sftp_harness.dart';
import '../helpers/played_sftp_host.dart';
import 'shots_util.dart';

/// Pictures of the phone's file screen (5.2) at 390 x 844, drawn offscreen with
/// the real fonts over made-up hosts and files (web-01.example.com, db-01). Off
/// unless asked for:
///
///   flutter test --dart-define=ZEST_SHOTS=true test/visual/phone_sftp_shots_test.dart
///
/// Pictures land in build/shots/ (phone-sftp-*.png), at twice the size.
const _shots = shotsEnabled;

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  testWidgets('phone files: the list, selecting, a row\'s sheet, the folder\'s sheet, the switcher, Copy to',
      (tester) async {
    await tester.runAsync(loadShotFonts);
    final theme = BuiltInThemes.getById('default_dark');
    AppColors.applyTheme(theme.colorScheme);
    realShadows();
    final shot = GlobalKey();
    final files = await pumpPhoneSftp(
      tester,
      theme: theme.toThemeData(),
      embedded: false,
      boundary: shot,
      webFolders: {'/srv/app/config', '/srv/app/public'},
      webFiles: {
        '/srv/app/docker-compose.yml': 'services:\n  web:\n    image: demo/web:2.4\n',
        '/srv/app/nginx.conf': 'server { listen 80; server_name web-01.example.com; }\n' * 30,
        '/srv/app/README.md': '# Demo app\n' * 120,
        '/srv/app/backup-2026-12-01.tar.gz': 'x',
        '/srv/app/package.json': '{ "name": "demo-app", "version": "2.4.0" }\n' * 8,
      },
    );
    // Made-up sizes and dates, so the rows read like a real folder.
    final day = DateTime.utc(2026, 12, 3, 9, 41).millisecondsSinceEpoch ~/ 1000;
    var i = 0;
    for (final f in files.web.files.values) {
      f.modified = day - 3600 * 7 * i++;
    }
    files.web.files['/srv/app/backup-2026-12-01.tar.gz'] = PlayedFile('x'.codeUnits, modified: day - 86400 * 2)
      ..reportsSize = 48 * 1024 * 1024;
    unawaited(tester.state<SftpPaneState>(find.byType(SftpPane)).refresh());
    await settlePhoneSftp(tester);

    Future<void> save(String name) async {
      await tester.pump(const Duration(milliseconds: 300));
      if (_shots) await saveShot(tester, shot, 'phone-sftp-$name', pixelRatio: 2);
    }

    Future<void> close() async {
      await tester.tapAt(const Offset(195, 60));
      await tester.pumpAndSettle();
    }

    await save('1-list');

    await tester.longPress(find.byKey(const ValueKey('sftp-phone-row-nginx.conf')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('sftp-phone-row-docker-compose.yml')));
    await tester.pump();
    await save('2-selection');
    await tester.tap(find.byKey(const ValueKey('sftp-phone-select-close')));
    await tester.pump();

    await tester.tap(find.byKey(const ValueKey('sftp-phone-row-more-nginx.conf')));
    await tester.pumpAndSettle();
    await save('3-item-sheet');
    await close();

    await tester.tap(find.byKey(const ValueKey('sftp-phone-more')));
    await tester.pumpAndSettle();
    await save('4-folder-sheet');
    await close();

    await tester.tap(find.byKey(const ValueKey('sftp-phone-source')));
    await tester.pumpAndSettle();
    await save('5-switcher');
    await close();

    await tester.tap(find.byKey(const ValueKey('sftp-phone-row-more-nginx.conf')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('sftp-phone-item-copy-to')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('sftp-phone-copy-dest-s2')));
    await settlePhoneSftp(tester);
    await tester.pumpAndSettle();
    await save('6-copy-to');
    await close();

    plainShadows();
  }, skip: !_shots);
}
