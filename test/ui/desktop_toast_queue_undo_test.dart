import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/features/notifications/models/app_notification.dart';
import 'package:zestssh/features/notifications/notification_center.dart';
import 'package:zestssh/features/notifications/widgets/notification_toast_overlay.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/work_tabs_provider.dart';
import 'package:zestssh/theme/app_theme.dart';
import 'package:zestssh/ui/screens/desktop/widgets/tab_merge_undo.dart';
import 'package:zestssh/ui/widgets/top_snackbar.dart';

/// On a computer a notice that waits behind others for room is not timed
/// from the moment it was made: its Undo window runs from when it is shown,
/// stops while the pointer is over it or it has focus, and the handle's
/// `closed` completes only when it has really gone.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() {
    NotificationCenter.debugToastsDrawn = null;
    debugTopSnackBarOnPhone = null;
  });

  Future<ProviderContainer> pump(WidgetTester tester, {Widget? body}) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final c = ProviderContainer(overrides: [sharedPreferencesProvider.overrideWithValue(prefs)]);
    addTearDown(c.dispose);
    NotificationCenter.debugToastsDrawn = true;
    debugTopSnackBarOnPhone = false;
    await tester.pumpWidget(UncontrolledProviderScope(
      container: c,
      child: MaterialApp(
        theme: AppTheme.dark(),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(body: NotificationToastOverlay(child: SizedBox.expand(child: body))),
      ),
    ));
    return c;
  }

  /// Four notices that stand 30 seconds: every slot taken.
  void fillSlots(NotificationCenter nc) {
    for (var i = 0; i < 4; i++) {
      nc.show(AppNotification(id: 'filler$i', title: 'Filler $i', dismissAfter: const Duration(seconds: 30)));
    }
  }

  testWidgets('a queued Undo notice is still there, and works for BOTH tabs, after more than 6 s in the queue',
      (tester) async {
    late String a, b, c1;
    late WorkTabsNotifier tabs;
    late ProviderContainer container;
    container = await pump(tester,
        body: Align(
          alignment: Alignment.bottomLeft,
          child: Consumer(
            builder: (context, ref, _) => TextButton(
              onPressed: () {
                final undo = tabs.mergeTabs(b, a)!;
                offerTabMergeUndo(context, ref, [undo]);
              },
              child: const Text('combine'),
            ),
          ),
        ));
    tabs = container.read(workTabsProvider.notifier);
    a = tabs.createTab('a1');
    b = tabs.createTab('b1');
    c1 = tabs.createTab('c1');
    final nc = container.read(notificationCenterProvider.notifier);
    fillSlots(nc);
    await tester.pump();

    await tester.tap(find.text('combine'));
    await tester.pump();
    expect(container.read(workTabsProvider).tabs.map((t) => t.id), [a, c1], reason: 'combined');
    expect(find.text('Undo'), findsNothing, reason: 'it waits behind four notices');

    // Longer than the 5 s window (and than any error's 6 s) in the queue.
    await tester.pump(const Duration(seconds: 7));
    expect(find.text('Undo'), findsNothing);
    nc.dismissToast('filler0');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Undo'), findsOneWidget, reason: 'its window starts when it is shown');

    await tester.tap(find.text('Undo'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(container.read(workTabsProvider).tabs.map((t) => t.id), [a, b, c1], reason: 'both tabs are back');
    nc.clearAll();
    await tester.pump();
  });

  testWidgets('the handle closes when the notice is gone, not while it waits', (tester) async {
    final c = await pump(tester);
    final nc = c.read(notificationCenterProvider.notifier);
    fillSlots(nc);
    final ctx = tester.element(find.byType(NotificationToastOverlay));
    var closed = false;
    // ignore: discarded_futures
    showTopSnackBar(ctx, 'Combined', duration: const Duration(seconds: 5), actionLabel: 'Undo', onAction: () {})
        .closed
        .then((_) => closed = true);
    await tester.pump(const Duration(seconds: 10));
    expect(closed, isFalse, reason: 'still waiting for room');
    nc.dismissToast('filler1');
    await tester.pump(const Duration(milliseconds: 300));
    expect(closed, isFalse, reason: 'shown now');
    await tester.pump(const Duration(seconds: 11));
    expect(closed, isTrue, reason: 'gone by its own time');
    nc.clearAll();
    await tester.pump();
  });

  testWidgets('the time stops while the pointer is over the notice and runs again when it leaves', (tester) async {
    final c = await pump(tester);
    final nc = c.read(notificationCenterProvider.notifier);
    nc.show(AppNotification(id: 'n', title: 'Hover me', dismissAfter: const Duration(seconds: 5)));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    await mouse.moveTo(tester.getCenter(find.text('Hover me')));
    await tester.pump();
    await tester.pump(const Duration(seconds: 30));
    expect(find.text('Hover me'), findsOneWidget, reason: 'held while hovered');
    await mouse.moveTo(const Offset(5, 700));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Hover me'), findsOneWidget, reason: 'a full time again from now');
    await tester.pump(const Duration(seconds: 10));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Hover me'), findsNothing);
  });

  testWidgets('the time stops while a button on the notice has keyboard focus', (tester) async {
    final c = await pump(tester);
    final nc = c.read(notificationCenterProvider.notifier);
    nc.show(AppNotification(id: 'n', title: 'Focus me', actionLabel: 'Go', onAction: () {}, dismissAfter: const Duration(seconds: 5)));
    await tester.pump(const Duration(milliseconds: 400));
    final focus = Focus.of(tester.element(find.text('Go')));
    FocusManager.instance.primaryFocus?.unfocus();
    final node = FocusScope.of(tester.element(find.text('Go')));
    node.requestFocus(focus);
    await tester.pump();
    await tester.pump(const Duration(seconds: 30));
    expect(find.text('Focus me'), findsOneWidget, reason: 'held while it has focus');
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pump();
    await tester.pump(const Duration(seconds: 20));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Focus me'), findsNothing);
  });
}
