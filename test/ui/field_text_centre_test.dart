import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/ui/widgets/centred_line_padding.dart';
import 'package:zestssh/ui/widgets/zest_field.dart';
import 'package:zestssh/ui/widgets/zest_list_search_field.dart';
import 'package:zestssh/utils/platform_utils.dart' show debugTouchLayout;

/// A one-line field's text stands in the middle of its box. With a computer's
/// compact density it stood 4 above it, in every field of every form.
void main() {
  Future<void> pump(WidgetTester tester, Widget child, VisualDensity density) => tester.pumpWidget(MaterialApp(
        theme: ThemeData(visualDensity: density),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('en'),
        home: Scaffold(body: Center(child: SizedBox(width: 400, child: child))),
      ));

  double textOffCentre(WidgetTester tester, Type box) {
    RenderEditable? text;
    void find_(RenderObject o) {
      if (o is RenderEditable) text ??= o;
      o.visitChildren(find_);
    }

    find_(tester.renderObject(find.byType(EditableText)));
    return text!.localToGlobal(text!.size.center(Offset.zero)).dy - tester.getCenter(find.byType(box)).dy;
  }

  for (final touch in [true, false]) {
    testWidgets('a field for several lines, one typed, ${touch ? 'a phone' : 'a computer'}', (tester) async {
      debugTouchLayout = touch;
      addTearDown(() => debugTouchLayout = null);
      final c = TextEditingController(text: 'docker ps');
      addTearDown(c.dispose);
      await pump(tester, ZestField(label: 'Command', controller: c, maxLines: 6), VisualDensity.standard);
      expect(textOffCentre(tester, TextField), closeTo(0, 0.6));
      expect(tester.getSize(find.byType(TextField)).height, closeTo(touch ? 48 : 40, 0.01));
    });
  }

  for (final touch in [true, false]) {
    testWidgets('a choice is as high as a text beside it, ${touch ? 'a phone' : 'a computer'}', (tester) async {
      debugTouchLayout = touch;
      addTearDown(() => debugTouchLayout = null);
      await pump(tester, const ZestField.custom(label: 'Category', child: Text('Docker')), VisualDensity.standard);
      expect(tester.getSize(find.byType(ZestField)).height, closeTo(touch ? 48 : 40, 0.01));
    });
  }

  // A search field held to a height of its own (Settings, the vaults, the
  // shortcuts, the tabs' menu, an editor's find bar).
  for (final (height, fontSize) in [(26.0, 11.5), (30.0, 12.0), (32.0, 12.5), (34.0, 13.0), (36.0, 13.0), (48.0, 14.0)]) {
    for (final scale in [1.0, 1.2]) {
      testWidgets('a field $height high, text $fontSize, text size $scale', (tester) async {
        final c = TextEditingController(text: 'web-01');
        addTearDown(c.dispose);
        await pump(
          tester,
          MediaQuery(
            data: MediaQueryData(textScaler: TextScaler.linear(scale)),
            child: Builder(
              builder: (context) => SizedBox(
                height: height,
                child: TextField(
                  controller: c,
                  style: TextStyle(fontSize: fontSize),
                  decoration: InputDecoration(
                    isDense: true,
                    visualDensity: VisualDensity.standard,
                    contentPadding: centredLinePadding(context, height: height, fontSize: fontSize),
                    border: const OutlineInputBorder(),
                  ),
                ),
              ),
            ),
          ),
          VisualDensity.compact,
        );
        expect(textOffCentre(tester, TextField), closeTo(0, 0.6));
      });
    }
  }

  for (final density in [VisualDensity.compact, VisualDensity.standard]) {
    for (final typed in ['', 'web-01']) {
      testWidgets('ZestField, $density, "$typed"', (tester) async {
        final c = TextEditingController(text: typed);
        addTearDown(c.dispose);
        await pump(tester, ZestField(label: 'Name', controller: c, placeholder: 'MySQL'), density);
        expect(textOffCentre(tester, ZestField), closeTo(0, 0.6));
        expect(tester.getSize(find.byType(ZestField)).height, closeTo(40, 0.01));
      });

      testWidgets('ZestListSearchField, $density, "$typed"', (tester) async {
        final c = TextEditingController(text: typed);
        addTearDown(c.dispose);
        await pump(tester, ZestListSearchField(controller: c, hintText: 'Filter rules', onChanged: (_) {}), density);
        expect(textOffCentre(tester, ZestListSearchField), closeTo(0, 0.6));
      });
    }
  }
}
