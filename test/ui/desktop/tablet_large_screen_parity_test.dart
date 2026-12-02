import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/ui/screens/desktop/desktop_shell.dart';
import 'package:zestssh/utils/platform_utils.dart';

import '../../helpers/quick_wins_fixture.dart';

/// A tablet's large screen (the computer's shell at touch size): controls that do nothing there are
/// not offered. Names are made up.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  mockQuickWinsChannels();
  final en = lookupAppLocalizations(const Locale('en'));
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  setUp(() => messenger.setMockMethodCallHandler(const MethodChannel('window_manager'), (call) async => false));
  tearDown(() => messenger.setMockMethodCallHandler(const MethodChannel('window_manager'), null));

  Future<void> pumpShell(WidgetTester tester, {required bool touch}) async {
    debugTouchLayout = touch;
    addTearDown(() => debugTouchLayout = null);
    await pumpQuickWins(tester, const DesktopShell(), const Size(1280, 800));
    await settleQuickWins(tester);
  }

  /// The palette, with [query] typed into it.
  Future<void> palette(WidgetTester tester, String query) async {
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await settleQuickWins(tester);
    await tester.enterText(find.byKey(const ValueKey('palette-query')), query);
    await settleQuickWins(tester);
  }

  // The audit: the palette listed Toggle full screen and Always on top on a tablet, where no window
  // service starts (main.dart) and both did nothing.
  for (final touch in [false, true]) {
    testWidgets("the palette's window rows: on a computer, and not on a tablet's large screen (touch: $touch)",
        (tester) async {
      await pumpShell(tester, touch: touch);
      for (final row in [en.desktopShortcutToggleFullscreen, en.desktopMenuToggleAlwaysOnTop]) {
        await palette(tester, row);
        final rows = find.byWidgetPredicate((w) => w.key is ValueKey && '${(w.key! as ValueKey).value}'.startsWith('palette-row-'));
        expect(find.descendant(of: rows, matching: find.textContaining(row, findRichText: true)),
            touch ? findsNothing : findsWidgets,
            reason: row);
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await settleQuickWins(tester);
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await settleQuickWins(tester);
      }
    });
  }
}
