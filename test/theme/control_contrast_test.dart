// The theme findings of the 5.5.3 design and accessibility review (Part 2):
// a switch's white thumb on the orange (2.6:1, under WCAG's 3:1 for a
// control), keyboard focus rings and the chosen tab or page in the raw
// orange on Daylight (2.4 to 2.6:1), resting outlines of fields, switches,
// checkboxes, radios and selects at 1.2 to 2.6:1, placeholders held to 3:1
// instead of 4.5:1, a finger's target shrunk on phones, a standalone
// grouped field that never showed its focus ring, and fixed inks (a key's
// kind, a snippet's category, the monitor's metrics, the words on the error
// red) that Daylight drew at 1.7 to 3.4:1.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/core/theme/zest_colors.dart';
import 'package:zestssh/theme/app_colors.dart';
import 'package:zestssh/theme/themes/all_themes.dart';
import 'package:zestssh/theme/zest_tokens.dart';
import 'package:zestssh/ui/screens/connection/widgets/sign_in_cards.dart';
import 'package:zestssh/ui/screens/desktop/widgets/monitor_detail_pane.dart' show monitorSeriesColorsDrawn;
import 'package:zestssh/ui/widgets/zest_a11y.dart';
import 'package:zestssh/ui/widgets/zest_button.dart';
import 'package:zestssh/ui/widgets/zest_field.dart';
import 'package:zestssh/ui/widgets/zest_switch.dart';

double _c(Color a, Color b) => ZestColors.contrast(a, b);
String _hex(Color c) => '#${c.toARGB32().toRadixString(16).padLeft(8, '0').substring(2).toUpperCase()}';

const _selected = {WidgetState.selected};
const _rest = <WidgetState>{};

void main() {
  tearDown(() => AppColors.applyTheme(BuiltInThemes.getById('default_dark').colorScheme));

  for (final theme in BuiltInThemes.all) {
    group(theme.name, () {
      final cs = theme.colorScheme.readable;
      final ladder = cs.effectiveSurfaces;
      setUp(() => AppColors.applyTheme(theme.colorScheme));

      List<String> under(Map<String, Color> inks, Map<String, Color> grounds, double least) => [
            for (final i in inks.entries)
              for (final g in grounds.entries)
                if (_c(i.value, g.value) < least)
                  '${i.key} ${_hex(i.value)} on ${g.key} ${_hex(g.value)}: ${_c(i.value, g.value).toStringAsFixed(2)}:1',
          ];

      Map<String, Color> grounds() => {
            'panel': ZestTokens.surfaceBase,
            'well': ZestTokens.surfaceSunken,
            'card': ZestTokens.surfaceElevated,
            'menu': ZestTokens.surfaceRaisedAlt,
            'cell': ZestTokens.surfaceRaised,
          };

      test("a control's resting outline stands 3:1 off every ground (ZestTokens.borderControl)", () {
        expect(ZestTokens.borderControl, ladder.borderControl);
        expect(under({'borderControl': ZestTokens.borderControl}, grounds(), 3), isEmpty);
      });

      test("the theme's switch, checkbox, radio, select and input are outlined at 3:1 at rest", () {
        final data = theme.toThemeData(compact: true);
        final fill = data.inputDecorationTheme.fillColor!;
        final outlines = {
          'switch off': data.switchTheme.trackOutlineColor!.resolve(_rest)!,
          'checkbox': WidgetStateProperty.resolveAs<BorderSide?>(data.checkboxTheme.side, _rest)!.color,
          'radio': data.radioTheme.fillColor!.resolve(_rest)!,
          'select': data.dropdownMenuTheme.inputDecorationTheme!.enabledBorder!.borderSide.color,
          'input': data.inputDecorationTheme.enabledBorder!.borderSide.color,
        };
        expect(under(outlines, {'field': fill, 'surface': cs.surface, 'elevated': cs.surfaceElevated}, 3), isEmpty);
      });

      test("a switch's thumb on the accent stands 3:1 off it (a white one was 2.6:1)", () {
        final data = theme.toThemeData(compact: true);
        final accent = data.colorScheme.primary;
        final thumb = data.switchTheme.thumbColor!.resolve(_selected)!;
        expect(_c(thumb, accent), greaterThanOrEqualTo(3), reason: '${_hex(thumb)} on ${_hex(accent)}');
        expect(_c(ZestTokens.onBrand, ZestTokens.brand), greaterThanOrEqualTo(3));
      });

      test('focus rings, the chosen tab and the chosen page are in the accent\'s readable ink', () {
        final data = theme.toThemeData(compact: true);
        final nav = data.navigationBarTheme;
        final inks = {
          'input focus ring': data.inputDecorationTheme.focusedBorder!.borderSide.color,
          'select focus ring': data.dropdownMenuTheme.inputDecorationTheme!.focusedBorder!.borderSide.color,
          'tab words': data.tabBarTheme.labelColor!,
          'tab line': data.tabBarTheme.indicatorColor!,
          'page icon': nav.iconTheme!.resolve(_selected)!.color!,
          'page words': nav.labelTextStyle!.resolve(_selected)!.color!,
          'chosen radio': data.radioTheme.fillColor!.resolve(_selected)!,
          'ring (ZestTokens.brandInk)': ZestTokens.brandInk,
        };
        expect(under(inks, {'surface': cs.surface, 'elevated': cs.surfaceElevated, 'page': cs.background}, 4.5), isEmpty);
      });

      test('placeholders read at 4.5:1 on every ground, as words do (they were held to 3:1)', () {
        expect(under({'placeholder': ZestTokens.textPlaceholder}, grounds(), 4.5), isEmpty);
      });

      test('the inks that say what a thing is read at 4.5:1, and the words on the error red', () {
        final inks = {
          'identityKey': AppColors.identityKey,
          'identityPassword': AppColors.identityPassword,
          'keyStrengthGood': AppColors.keyStrengthGood,
          'cloudSync': AppColors.cloudSync,
          'categorySystem': AppColors.categorySystem,
          'categoryServices': AppColors.categoryServices,
          'categoryDocker': AppColors.categoryDocker,
          'categoryNetwork': AppColors.categoryNetwork,
          'categoryFiles': AppColors.categoryFiles,
          'categorySecurity': AppColors.categorySecurity,
          'categoryPackages': AppColors.categoryPackages,
          'categoryGit': AppColors.categoryGit,
          'categoryDatabase': AppColors.categoryDatabase,
          'categoryLogs': AppColors.categoryLogs,
        };
        expect(under(inks, {...grounds(), 'background': AppColors.v3Background, 'surface': AppColors.v3Surface}, 4.5),
            isEmpty);
        // The monitor's series, on what its pane draws them on.
        expect(
            under({for (final (i, c) in monitorSeriesColorsDrawn.indexed) 'monitor series $i': c},
                {'pane': AppColors.v3Background, 'card': AppColors.v3Surface, 'chart': AppColors.v3ChromeBg}, 4.5),
            isEmpty);
        expect(_c(AppColors.onError, AppColors.error), greaterThanOrEqualTo(4.5),
            reason: '${_hex(AppColors.onError)} on ${_hex(AppColors.error)}');
      });
    });
  }

  test('on Ember the rings, tabs and the inks stay the orange and the colours as they were', () {
    final data = BuiltInThemes.getById('default_dark').toThemeData(compact: true);
    expect(ZestTokens.brandInk, const Color(0xFFFF7A1A));
    expect(data.tabBarTheme.labelColor, const Color(0xFFFF7A1A));
    expect(data.inputDecorationTheme.focusedBorder!.borderSide.color, const Color(0xFFFF7A1A));
    expect(AppColors.identityPassword, const Color(0xFFE8A030));
    expect(monitorSeriesColorsDrawn[1], const Color(0xFFE8C14E));
  });

  test("a switch, a checkbox and a radio keep a finger's target on a phone; shrunk with a mouse only", () {
    final theme = BuiltInThemes.getById('default_light');
    final phone = theme.toThemeData(compact: false);
    final computer = theme.toThemeData(compact: true);
    for (final (name, size) in [
      ('switch', phone.switchTheme.materialTapTargetSize),
      ('checkbox', phone.checkboxTheme.materialTapTargetSize),
      ('radio', phone.radioTheme.materialTapTargetSize),
    ]) {
      expect(size, MaterialTapTargetSize.padded, reason: name);
    }
    expect(computer.switchTheme.materialTapTargetSize, MaterialTapTargetSize.shrinkWrap);
    expect(computer.checkboxTheme.materialTapTargetSize, MaterialTapTargetSize.shrinkWrap);
    expect(computer.radioTheme.materialTapTargetSize, MaterialTapTargetSize.shrinkWrap);
  });

  group('drawn on Daylight', () {
    setUp(() => AppColors.applyTheme(BuiltInThemes.getById('default_light').colorScheme));

    Widget host(Widget child) => MaterialApp(
          theme: BuiltInThemes.getById('default_light').toThemeData(compact: true),
          home: Scaffold(body: Center(child: SizedBox(width: 400, child: child))),
        );

    BoxDecoration ofKey(WidgetTester tester, String key) =>
        tester.widget<Container>(find.byKey(ValueKey(key))).decoration! as BoxDecoration;

    Border edgeOf(WidgetTester tester, Finder field) {
      final boxes = tester.widgetList<Container>(find.descendant(of: field, matching: find.byType(Container)));
      final edged = boxes.where((b) => b.foregroundDecoration is BoxDecoration && (b.foregroundDecoration! as BoxDecoration).border != null);
      return (edged.first.foregroundDecoration! as BoxDecoration).border! as Border;
    }

    testWidgets("ZestSwitch: the thumb on the accent is the brand fill's ink; off, its track is outlined at 3:1",
        (tester) async {
      await tester.pumpWidget(host(Row(children: [
        ZestSwitch(value: true, onChanged: (_) {}),
        ZestSwitch(value: false, onChanged: (_) {}),
      ])));
      final thumbs = tester.widgetList<Container>(find.byKey(const ValueKey('zest-switch-thumb'))).toList();
      final on = (thumbs[0].decoration! as BoxDecoration).color!;
      expect(on, ZestTokens.onBrand);
      expect(_c(on, ZestTokens.brand), greaterThanOrEqualTo(3));
      final offTrack = tester
          .widgetList<AnimatedContainer>(find.byType(AnimatedContainer))
          .map((a) => a.decoration! as BoxDecoration)
          .last;
      expect((offTrack.border! as Border).top.color, ZestTokens.borderControl);
    });

    testWidgets('ZestSwitch.drawing is a picture only: no focus, no name, the same colours', (tester) async {
      await tester.pumpWidget(host(const ZestSwitch.drawing(value: true)));
      expect(find.byType(FocusableActionDetector), findsNothing);
      expect(find.descendant(of: find.byType(ZestSwitch), matching: find.byType(ExcludeSemantics)), findsOneWidget);
      expect(ofKey(tester, 'zest-switch-thumb').color, ZestTokens.onBrand);
    });

    testWidgets("the focus rings of a switch, a button and ZestFocusRing are the accent's readable ink", (tester) async {
      await tester.pumpWidget(host(Column(children: [
        ZestSwitch(value: true, onChanged: (_) {}),
        ZestButton(label: 'Save', onPressed: () {}),
        const ZestFocusRing(show: true, child: SizedBox(width: 40, height: 20)),
      ])));
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      Color ring(Finder f) => ((tester.widget<DecoratedBox>(f).decoration as BoxDecoration).border! as Border).top.color;
      expect(ring(find.byKey(const ValueKey('zest-switch-focus-ring'))), ZestTokens.brandInk);
      expect(ring(find.byKey(ZestFocusRing.ringKey)), ZestTokens.brandInk);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      final buttonRing = tester
          .widgetList<DecoratedBox>(find.descendant(of: find.byType(ZestButton), matching: find.byType(DecoratedBox)))
          .map((d) => d.decoration as BoxDecoration)
          .where((d) => d.border != null && (d.border! as Border).top.width == 2)
          .single;
      expect((buttonRing.border! as Border).top.color, ZestTokens.brandInk);
      expect(_c(ZestTokens.brandInk, Colors.white), greaterThanOrEqualTo(3));
    });

    testWidgets("a field's edge: 1 wide at 3:1 at rest; a standalone grouped field shows the ring while typed in",
        (tester) async {
      final node = FocusNode();
      addTearDown(node.dispose);
      await tester.pumpWidget(host(Column(children: [
        const ZestField(key: ValueKey('labelled'), label: 'Host', placeholder: 'server.example.com'),
        ZestField.grouped(key: const ValueKey('grouped'), label: 'User', placeholder: 'root', focusNode: node),
      ])));
      final rest = edgeOf(tester, find.byKey(const ValueKey('labelled')));
      expect(rest.top.color, ZestTokens.borderControl);
      expect(rest.top.width, 1);
      expect(edgeOf(tester, find.byKey(const ValueKey('grouped'))).top.color, ZestTokens.borderControl);
      node.requestFocus();
      await tester.pump();
      final ring = edgeOf(tester, find.byKey(const ValueKey('grouped')));
      expect(ring.top.color, ZestTokens.brandInk);
      expect(ring.top.width, 1.5);
    });

    testWidgets("a sign-in card's actions are a finger's 44 high on a phone (they were 40)", (tester) async {
      await tester.pumpWidget(ProviderScope(
        child: host(SignInCard(
          semanticsLabel: 'Sign-in 1 of 2',
          removeLabel: 'Remove',
          onRemove: () {},
          removeKey: const ValueKey('remove'),
          phone: true,
          children: const [Text('deploy')],
        )),
      ));
      expect(tester.getSize(find.byKey(const ValueKey('remove'))).height, greaterThanOrEqualTo(44));
    });
  });
}
