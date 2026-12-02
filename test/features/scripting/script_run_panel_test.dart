import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/features/scripting/widgets/script_run_panel.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/l10n/l10n_global.dart';
import 'package:zestssh/theme/app_colors.dart';
import 'package:zestssh/theme/themes/all_themes.dart';

/// A script run's panel lays out the end of the output, bounded, however much the script printed:
/// a line of hundreds of thousands of characters took over a second a frame to lay out, so Stop
/// answered late for as long as the script printed. Copy gives all the panel keeps.
void main() {
  final en = lookupAppLocalizations(const Locale('en'));

  group('what the panel draws', () {
    test('a long line is cut, saying how much more it had; the newest lines first, within the bounds', () {
      final long = 'y' * 250000;
      final shown = scriptPanelShown([...List.filled(300, 'line'), long, 'last'], en.scriptRunLineCut);
      expect(shown.lines.last, 'last');
      final cut = shown.lines[shown.lines.length - 2];
      expect(cut, startsWith('y' * kScriptPanelLineShown));
      expect(cut, endsWith(en.scriptRunLineCut(250000 - kScriptPanelLineShown)));
      expect(shown.lines.length, lessThanOrEqualTo(kScriptPanelLinesShown));
      expect(shown.lines.fold<int>(0, (n, l) => n + l.length), lessThan(kScriptPanelShown + kScriptPanelLinesShown * 80));
      expect(shown.before, 302 - shown.lines.length, reason: 'the lines not drawn are counted');
    });

    test('a short output is drawn whole', () {
      final shown = scriptPanelShown(['one', 'two'], en.scriptRunLineCut);
      expect(shown.lines, ['one', 'two']);
      expect(shown.before, 0);
    });
  });

  testWidgets('with a 250,000 character line kept, the panel lays out its bounded end; Copy gives it whole',
      (tester) async {
    L10nGlobal.update(en);
    final t = BuiltInThemes.getById('default_dark');
    AppColors.applyTheme(t.colorScheme);
    tester.view.physicalSize = const Size(900, 760);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied = (call.arguments as Map)['text'] as String?;
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
    final panel = ScriptRunPanelController(name: 'Disk report');
    final long = 'z' * 250000;
    panel
      ..add('first')
      ..add(long)
      ..add('after');
    await tester.pumpWidget(ProviderScope(
        child: MaterialApp(
      theme: t.toThemeData(),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      locale: const Locale('en'),
      home: Scaffold(body: ScriptRunPanel(panel)),
    )));
    await tester.pump();
    final drawn = tester.widgetList<SelectableText>(find.byType(SelectableText)).map((w) => w.data ?? '').join();
    expect(drawn, contains('after'));
    expect(drawn.length, lessThan(kScriptPanelShown + 1000));
    expect(drawn, contains(en.scriptRunLineCut(250000 - kScriptPanelLineShown)));
    await tester.tap(find.byKey(const ValueKey('script-run-copy')));
    await tester.pump();
    expect(copied, 'first\n$long\nafter');
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 5));
    panel.dispose();
  });
}
