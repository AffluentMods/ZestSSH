import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/ui/widgets/window_bar.dart';

/// The frameless title bar's maximize and restore are drawn as a system's
/// own, square and on the pixel grid: restore was Lucide's Copy, a soft
/// cornered clipboard glyph (5.5.4).
void main() {
  final l10n = lookupAppLocalizations(const Locale('en'));

  Future<void> pump(WidgetTester tester, {required bool maximized}) async {
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(const MethodChannel('window_manager'), (call) async {
      if (call.method == 'isMaximized') return maximized;
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(const MethodChannel('window_manager'), null));
    await tester.pumpWidget(const MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      locale: Locale('en'),
      home: Scaffold(body: Align(alignment: Alignment.topRight, child: WindowControls())),
    ));
    await tester.pump();
  }

  testWidgets('a window not maximized: the maximize square', (tester) async {
    await pump(tester, maximized: false);
    expect(find.byKey(const ValueKey('window-maximize')), findsOneWidget);
    expect(find.byTooltip(l10n.pillMaximize), findsOneWidget);
    expect(find.descendant(of: find.byKey(const ValueKey('window-maximize')), matching: find.byType(CustomPaint)),
        findsWidgets);
  });

  testWidgets('maximized: the restore mark, drawn, not the Copy icon', (tester) async {
    await pump(tester, maximized: true);
    expect(find.byKey(const ValueKey('window-restore')), findsOneWidget);
    expect(find.byTooltip(l10n.pillRestore), findsOneWidget);
    expect(find.byIcon(LucideIcons.copy), findsNothing);
    expect(find.byIcon(LucideIcons.square), findsNothing);
  });
}
