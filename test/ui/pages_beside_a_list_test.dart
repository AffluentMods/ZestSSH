import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/desktop_providers.dart';
import 'package:zestssh/ui/screens/desktop/desktop_shell.dart';
import 'package:zestssh/ui/widgets/zest_close_button.dart';
import 'package:zestssh/ui/widgets/zest_detail_scaffold.dart';
import 'package:zestssh/utils/platform_utils.dart';

import '../helpers/quick_wins_fixture.dart';

/// The pages with an editor beside their list, in the computer's shell as it
/// is used. The editor always stands there, so a close button had nothing to
/// close: pressed, it changed nothing. New, with the blank form open already,
/// changed nothing either. (All names made up.)
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  mockQuickWinsChannels();
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
    const MethodChannel('window_manager'),
    (call) async => call.method.startsWith('is') ? false : null,
  );
  final en = lookupAppLocalizations(const Locale('en'));

  for (final (page, newLabel) in [
    (NavSection.portForwarding, en.zestPfNewLabel),
    (NavSection.networks, en.zestNetworkNewLabel),
    (NavSection.snippets, en.zestSnippetsNewLabel),
    (NavSection.triggers, en.trgNewTrigger),
  ]) {
    testWidgets('${page.name}: no X beside the list, New puts the keyboard in the form, text in the middle',
        (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      debugTouchLayout = false;
      final s = await pumpQuickWins(tester, const DesktopShell(), const Size(1600, 900));
      s.container.read(activeSidebarNavProvider.notifier).state = page;
      await settleQuickWins(tester);

      final form = find.byType(ZestDetailScaffold);
      expect(form, findsOneWidget);
      expect(find.descendant(of: form, matching: find.byType(ZestCloseButton)), findsNothing);

      Finder inForm() => find.descendant(of: form, matching: find.byType(EditableText));
      bool typing() => tester.widgetList<EditableText>(inForm()).any((e) => e.focusNode.hasFocus);
      expect(typing(), isFalse);
      await tester.tap(find.text(newLabel).first, kind: PointerDeviceKind.mouse);
      await settleQuickWins(tester);
      expect(typing(), isTrue, reason: 'New does something one can see');

      for (final e in find.byType(EditableText).evaluate()) {
        if ((e.widget as EditableText).maxLines != 1) continue;
        final off = _offCentre(e);
        if (off != null) expect(off.abs(), lessThan(1.1), reason: 'a one-line field\'s text stands in its middle');
      }
      await unpumpQuickWins(tester);
      debugDefaultTargetPlatformOverride = null;
      debugTouchLayout = null;
    });
  }
}

/// How far under the middle of its box (the nearest drawn one) a field's text
/// stands, or null where it has none.
double? _offCentre(Element field) {
  RenderEditable? text;
  void visit(RenderObject o) {
    if (o is RenderEditable) text ??= o;
    o.visitChildren(visit);
  }

  visit(field.renderObject!);
  if (text == null) return null;
  for (RenderObject? o = text!.parent; o != null; o = o.parent) {
    if (o is! RenderDecoratedBox || o.size.height > 80) continue;
    final d = o.decoration;
    if (d is BoxDecoration && (d.border != null || d.color != null)) {
      double middle(RenderBox b) => b.localToGlobal(b.size.center(Offset.zero)).dy;
      return middle(text!) - middle(o);
    }
  }
  return null;
}
