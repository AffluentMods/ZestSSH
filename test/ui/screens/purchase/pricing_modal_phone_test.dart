import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/purchase_providers.dart';
import 'package:zestssh/theme/app_theme.dart';
import 'package:zestssh/ui/screens/purchase/pricing_modal.dart';

import '../../../visual/shots_util.dart';

/// The pricing dialog a phone opens, on a phone 360 wide, in the shipped
/// font: nothing runs over, and no line of it breaks a word in two (the three
/// plan cards side by side were about 50 wide inside, so "Unlimited",
/// "$29.99" and most German words were cut mid word).

class _Pro extends StateNotifier<bool> implements ProStatusNotifier {
  _Pro(super.state);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Cloud extends StateNotifier<bool> implements CloudSyncStatusNotifier {
  _Cloud(super.state);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  Future<void> pump(WidgetTester tester, Locale locale, {required bool pro, required bool cloud}) async {
    await tester.runAsync(loadShotFonts);
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    await tester.pumpWidget(ProviderScope(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        isProProvider.overrideWith((_) => _Pro(pro)),
        isCloudSyncProvider.overrideWith((_) => _Cloud(cloud)),
      ],
      child: MaterialApp(
        theme: AppTheme.dark(),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: locale,
        home: const Scaffold(body: PricingModal()),
      ),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
  }

  /// Every word of every line of text in the dialog on one line: a line may
  /// break at a space, or after a hyphen or a slash.
  void wordsWhole(WidgetTester tester, String where) {
    final paragraphs = tester.renderObjectList<RenderParagraph>(
      find.descendant(of: find.byType(PricingModal), matching: find.byType(RichText)),
    );
    var seen = 0;
    for (final paragraph in paragraphs) {
      final text = paragraph.text.toPlainText();
      if (text.trim().isEmpty) continue;
      // An icon is drawn as one glyph from an icon font.
      if (text.runes.length == 1 && text.runes.first > 0xE000) continue;
      seen++;
      expect(paragraph.didExceedMaxLines, isFalse, reason: '$where: "$text" is cut');
      // The caret before a word's first letter and after its last (upstream:
      // on the line the word ends on), so no offset falls inside a letter
      // drawn from several code units (Devanagari).
      double lineOf(int offset, TextAffinity affinity) => paragraph
          .getOffsetForCaret(TextPosition(offset: offset, affinity: affinity), Rect.zero)
          .dy;
      for (final word in RegExp(r'[^\s\-/]+[\-/]?').allMatches(text)) {
        if (word.end - word.start < 2) continue;
        expect(lineOf(word.end, TextAffinity.upstream), lineOf(word.start, TextAffinity.downstream),
            reason: '$where: "${word.group(0)}" broken in "$text"');
      }
    }
    expect(seen, greaterThan(10), reason: '$where: the dialog is drawn');
  }

  // Languages whose lines break only between words. Chinese, Japanese and
  // Korean text may break between any two characters (the platform's line
  // breaking does so for Hangul too), so for them only running over is
  // checked.
  const spaced = ['en', 'de', 'es', 'fr', 'it', 'pt', 'ru', 'ar', 'hi'];

  for (final locale in AppLocalizations.supportedLocales) {
    testWidgets('$locale: the pricing dialog on a phone 360 wide', (tester) async {
      for (final (pro, cloud) in [(false, false), (true, false), (true, true)]) {
        await pump(tester, locale, pro: pro, cloud: cloud);
        expect(tester.takeException(), isNull, reason: '$locale pro=$pro cloud=$cloud');
        if (spaced.contains(locale.languageCode)) {
          wordsWhole(tester, '$locale pro=$pro cloud=$cloud');
        }
        await tester.pumpWidget(const SizedBox.shrink());
      }
      await tester.pump(const Duration(minutes: 1));
    });
  }

  testWidgets('the real font is loaded (a word is narrower than squares)', (tester) async {
    await tester.runAsync(loadShotFonts);
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.dark(),
      home: const Scaffold(body: Center(child: Text('Unlimited sessions', style: TextStyle(fontSize: 12)))),
    ));
    expect(tester.getSize(find.text('Unlimited sessions')).width, lessThan(150));
  });
}
