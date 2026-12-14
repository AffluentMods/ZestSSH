import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter/foundation.dart' show debugDefaultTargetPlatformOverride;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/database/daos/connections_dao.dart' show ConnectionWithDetails;
import 'package:zestssh/providers/connection_providers.dart';
import 'package:zestssh/theme/app_colors.dart';
import 'package:zestssh/theme/themes/all_themes.dart';
import 'package:zestssh/ui/screens/desktop/widgets/monitor_table_view.dart';
import 'package:zestssh/ui/screens/monitoring/server_monitor_screen.dart';
import 'package:zestssh/utils/platform_utils.dart' show debugTouchLayout;

import '../helpers/monitor_table_fixture.dart';
import 'shots_util.dart';

/// Pictures of the Monitor's first load (5.5.4, review item 15): a phone's
/// cards and a computer's table while the hosts are on their way, and the
/// phone's cards once they came, in Ember and Daylight. Off unless asked for:
///
///   flutter test --dart-define=ZEST_SHOTS=true test/visual/monitor_loading_shots_test.dart
///
/// Pictures land in ZEST_SHOTS_DIR (default build/shots/monitor_loading),
/// named by ZEST_SHOTS_TAG (before or after).
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  const dir = String.fromEnvironment('ZEST_SHOTS_DIR', defaultValue: 'build/shots/monitor_loading');
  const tag = String.fromEnvironment('ZEST_SHOTS_TAG', defaultValue: 'after');
  final themes = {'ember': 'default_dark', 'daylight': 'default_light'};

  Future<void> shot(WidgetTester tester, String name, String themeId, Widget screen,
      {required bool touch, required bool loading, required Size size}) async {
    await tester.runAsync(loadShotFonts);
    debugTouchLayout = touch;
    debugDefaultTargetPlatformOverride = touch ? TargetPlatform.android : TargetPlatform.windows;
    try {
      final theme = BuiltInThemes.getById(themeId);
      AppColors.applyTheme(theme.colorScheme);
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      final fleet = MonitorFleet();
      final db = (await tester.runAsync(fleet.database))!;
      final prefs = (await tester.runAsync(fleet.preferences))!;
      final never = StreamController<List<ConnectionWithDetails>>();
      final key = GlobalKey();
      await tester.pumpWidget(RepaintBoundary(
        key: key,
        child: fleet.app([
          ...fleet.overrides(db, prefs),
          if (loading) connectionsWithDetailsProvider.overrideWith((ref) => never.stream),
        ], screen, theme: theme.toThemeData()),
      ));
      for (var i = 0; i < 8; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
        await tester.pump(const Duration(milliseconds: 50));
      }
      // The breathing at its fullest, as a still.
      await tester.pump(const Duration(milliseconds: 1600));
      final boundary = key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      await tester.runAsync(() async {
        final image = await boundary.toImage(pixelRatio: 1);
        final data = await image.toByteData(format: ui.ImageByteFormat.png);
        File('$dir/$name-$tag.png')
          ..createSync(recursive: true)
          ..writeAsBytesSync(data!.buffer.asUint8List());
      });
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 5));
      unawaited(never.close());
      await tester.runAsync(db.close);
    } finally {
      tester.view.reset();
      debugTouchLayout = null;
      debugDefaultTargetPlatformOverride = null;
      AppColors.applyTheme(BuiltInThemes.getById('default_dark').colorScheme);
    }
  }

  for (final MapEntry(key: name, value: id) in themes.entries) {
    testWidgets('phone, loading, $name', skip: !shotsEnabled, (tester) async {
      await shot(tester, 'monitor-phone-loading-$name', id, const ServerMonitorScreen(),
          touch: true, loading: true, size: const Size(390, 844));
    });
    testWidgets('phone, loaded, $name', skip: !shotsEnabled, (tester) async {
      await shot(tester, 'monitor-phone-loaded-$name', id, const ServerMonitorScreen(),
          touch: true, loading: false, size: const Size(390, 844));
    });
    testWidgets('computer, loading, $name', skip: !shotsEnabled, (tester) async {
      await shot(tester, 'monitor-desktop-loading-$name', id, const MonitorTableView(),
          touch: false, loading: true, size: const Size(1280, 720));
    });
    testWidgets('computer, loaded, $name', skip: !shotsEnabled, (tester) async {
      await shot(tester, 'monitor-desktop-loaded-$name', id, const MonitorTableView(),
          touch: false, loading: false, size: const Size(1280, 720));
    });
  }
}
