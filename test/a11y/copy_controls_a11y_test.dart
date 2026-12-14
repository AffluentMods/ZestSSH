import 'dart:ui' show Tristate;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/theme/app_colors.dart';
import 'package:zestssh/theme/themes/all_themes.dart';
import 'package:zestssh/ui/screens/triggers/widgets/trigger_edit_dialog.dart';
import 'package:zestssh/ui/widgets/zest_dialog.dart';
import 'package:zestssh/ui/widgets/zest_switch.dart';
import 'package:zestssh/ui/widgets/zest_list_search_field.dart';

/// The 5.5.4 accessibility items for the dialogs' own fields and the hand
/// drawn controls (review item 8): a password field's eye is a Tab stop
/// with a name (it sat in an ExcludeFocus, so a keyboard alone could not
/// reveal what it had typed), and a search field is said by its name even
/// once its hint has gone (it was said by its hint alone, so a filled one
/// had no name).
void main() {
  Widget app(Widget body) => MaterialApp(
        theme: BuiltInThemes.getById('default_dark').toThemeData(),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('en'),
        home: Scaffold(body: Padding(padding: const EdgeInsets.all(24), child: body)),
      );

  setUp(() => AppColors.applyTheme(BuiltInThemes.getById('default_dark').colorScheme));

  testWidgets('a password field\'s eye is reached with Tab, says Show, and reveals with Enter', (tester) async {
    final c = TextEditingController(text: 'hunter2');
    addTearDown(c.dispose);
    final handle = tester.ensureSemantics();
    SharedPreferences.setMockInitialValues({});
    final prefs = await tester.runAsync(SharedPreferences.getInstance);
    await tester.pumpWidget(ProviderScope(
      overrides: [sharedPreferencesProvider.overrideWithValue(prefs!)],
      child: app(Column(children: [
        ZestTextField(controller: c, obscureText: true, autofocus: true),
        TextButton(onPressed: () {}, child: const Text('Save')),
      ])),
    ));
    await tester.pumpAndSettle();
    EditableText editable() => tester.widget<EditableText>(find.byType(EditableText));
    expect(editable().focusNode.hasFocus, isTrue);
    expect(editable().obscureText, isTrue);

    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    final eye = find.byType(IconButton);
    final focus = Focus.of(tester.element(find.descendant(of: eye, matching: find.byType(Icon))));
    expect(focus.hasPrimaryFocus, isTrue, reason: 'Tab from the field goes to the eye');
    expect(tester.widget<IconButton>(find.byType(IconButton)).tooltip, 'Show');

    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(editable().obscureText, isFalse, reason: 'Enter on the eye reveals');
    expect(tester.widget<IconButton>(find.byType(IconButton)).tooltip, 'Hide');
    handle.dispose();
  });

  testWidgets('a list\'s search field is said by its name once something is typed in it', (tester) async {
    final c = TextEditingController(text: 'web');
    addTearDown(c.dispose);
    final handle = tester.ensureSemantics();
    await tester.pumpWidget(app(ZestListSearchField(controller: c, hintText: 'Search hosts', onChanged: (_) {})));
    await tester.pumpAndSettle();
    final node = tester.getSemantics(find.byType(EditableText));
    expect(node.flagsCollection.isTextField, isTrue);
    expect(node.label, contains('Search hosts'));
    handle.dispose();
  });

  testWidgets("a trigger's highlight colours are Tab stops said by their names, one of a group", (tester) async {
    final handle = tester.ensureSemantics();
    final en = lookupAppLocalizations(const Locale('en'));
    await tester.pumpWidget(ProviderScope(
      child: app(Builder(
        builder: (context) => TextButton(
          onPressed: () => showTriggerEditDialog(context: context, connections: const []),
          child: const Text('open'),
        ),
      )),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    final row = find.ancestor(of: find.text(en.trgHighlight), matching: find.byType(Row)).first;
    await tester.tap(find.descendant(of: row, matching: find.byType(ZestSwitch)));
    await tester.pumpAndSettle();
    for (final name in ['#ef4444', '#eab308', '#3b82f6']) {
      // (The style picker below has swatches of the same colours: the
      // trigger's own are the ones of a group.)
      final nodes = [
        for (final e in find.bySemanticsLabel(name).evaluate()) tester.getSemantics(find.byWidget(e.widget)),
      ].where((d) => d.flagsCollection.isInMutuallyExclusiveGroup);
      expect(nodes, hasLength(1), reason: name);
      final data = nodes.single;
      expect(data.flagsCollection.isButton, isTrue, reason: name);
      expect(data.flagsCollection.isFocused, isNot(Tristate.none), reason: '$name is a Tab stop');
    }
    handle.dispose();
  });
}
