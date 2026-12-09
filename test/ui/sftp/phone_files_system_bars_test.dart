import 'package:flutter/foundation.dart' show debugDefaultTargetPlatformOverride;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/services/sftp_service.dart';
import 'package:zestssh/ui/screens/sftp/sftp_dual_pane_screen.dart';
import 'package:zestssh/utils/platform_utils.dart' show debugTouchLayout;

import '../../helpers/phone_screen_harness.dart';
import '../../helpers/played_sftp_host.dart';

/// A phone's files, the screen a terminal opens (SftpDualPaneScreen with its own AppBar): nothing that can
/// be tapped sits under the status bar (40) or the navigation bar (48). The AppBar keeps the top clear; the
/// bottom, where Activity and the lower pane's rows are, is the screen's own to keep clear (the retired
/// one-pane browser had a SafeArea at the bottom; the two panes had none). Since 5.2 a phone shows the phone
/// layout: one pane, Activity a bar at the bottom.
void main() {
  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    testWidgets('${platform.name}: nothing that can be tapped sits under a system bar', (tester) async {
      debugDefaultTargetPlatformOverride = platform;
      debugTouchLayout = true;
      final web = PlayedSftpHost()..home = '/srv/app';
      for (var i = 0; i < 40; i++) {
        web.files['/srv/app/file-$i.txt'] = PlayedFile('x'.codeUnits);
      }
      final sftp = SftpService(web.connect().client);
      await tester.runAsync(sftp.open);
      const size = Size(412, 915);
      final problems = <String>[];
      await PhoneScreenHarness.pump(tester, SftpDualPaneScreen(sftp: sftp, connectionLabel: 'web-01'),
          size: size, problems: problems);
      for (var i = 0; i < 6; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 40)));
        await tester.pump(const Duration(milliseconds: 100));
      }
      final under = PhoneScreenHarness.tappablesUnderBars(tester, height: size.height);
      await PhoneScreenHarness.takeDown(tester);
      debugDefaultTargetPlatformOverride = null;
      debugTouchLayout = null;
      expect(under, isEmpty, reason: 'under the status bar (40) or the navigation bar (48): ${under.join('; ')}');
    });
  }
}
