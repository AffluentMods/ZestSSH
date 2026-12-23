import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/desktop_providers.dart';
import 'package:zestssh/ui/screens/desktop/desktop_shell.dart';
import 'package:zestssh/ui/screens/desktop/widgets/host_slide_out_panel.dart';
import 'package:zestssh/utils/platform_utils.dart';

import '../helpers/quick_wins_fixture.dart';
import '../visual/shots_util.dart' show loadShotFonts;

/// The Hosts drawer opened on the Hosts page: its close button, its button for
/// the full page and its shortcut act on the drawer that is on screen. They
/// moved the switch for the other pages, and the drawer stayed.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  mockQuickWinsChannels();
  final en = lookupAppLocalizations(const Locale('en'));

  Future<void> run(WidgetTester tester, NavSection page, Future<void> Function(Finder drawer) body) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    debugTouchLayout = false;
    tester.binding.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('window_manager'), (c) async => c.method.startsWith('is') ? false : null);
    try {
      await tester.runAsync(loadShotFonts);
      final s = await pumpQuickWins(tester, const DesktopShell(), const Size(1600, 900));
      s.container.read(activeSidebarNavProvider.notifier).state = page;
      await settleQuickWins(tester);
      await body(find.byType(HostSlideOutPanel));
      await unpumpQuickWins(tester);
    } finally {
      debugDefaultTargetPlatformOverride = null;
      debugTouchLayout = null;
    }
  }

  Future<void> shortcut(WidgetTester tester) async {
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyH);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await settleQuickWins(tester);
  }

  for (final page in [NavSection.hosts, NavSection.keys]) {
    testWidgets('on ${page.name}: opened by its shortcut, closed by its X and by the shortcut', (tester) async {
      await run(tester, page, (drawer) async {
        expect(drawer, findsNothing);
        await shortcut(tester);
        expect(drawer, findsOneWidget);
        await tester.tap(find.descendant(of: drawer, matching: find.byTooltip(en.hostPanelCloseTooltip)));
        await settleQuickWins(tester);
        expect(drawer, findsNothing);
        await shortcut(tester);
        expect(drawer, findsOneWidget);
        await shortcut(tester);
        expect(drawer, findsNothing);
      });
    });

    testWidgets('on ${page.name}: Open the full Hosts page shows the page without the drawer', (tester) async {
      await run(tester, page, (drawer) async {
        await shortcut(tester);
        await tester.tap(find.descendant(of: drawer, matching: find.byTooltip(en.hostPanelManageTooltip)));
        await settleQuickWins(tester);
        expect(drawer, findsNothing);
      });
    });
  }
}
