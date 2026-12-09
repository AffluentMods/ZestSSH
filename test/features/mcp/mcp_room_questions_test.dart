import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/features/ai/widgets/ai_room_waiting.dart';
import 'package:zestssh/features/mcp/mcp_protocol.dart';
import 'package:zestssh/features/mcp/mcp_requests.dart';
import 'package:zestssh/features/mcp/widgets/mcp_dialogs.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/ui/widgets/zest_dialog.dart' show ZestConfirmDialog;

/// Another AI app's question and the AI room (5.2): while a room is on screen and ZestSSH's window is
/// in front, the question waits in the room, and Review opens its usual dialog, where it is answered;
/// with the window behind another, or no room, the dialog comes up at once, as before; and when the
/// last room goes, a question waiting there comes up as a dialog. The in-app AI's questions are not
/// the room's to hold. Hosts and commands are made up.
void main() {
  late ProviderContainer container;
  late bool focused;
  late ValueNotifier<bool> roomShown;
  final navigatorKey = GlobalKey<NavigatorState>();

  Future<void> mount(WidgetTester tester, {required bool room, bool front = true}) async {
    focused = front;
    mcpBringWindowForward = () async {};
    roomShown = ValueNotifier(room);
    container = ProviderContainer(overrides: [
      mcpWindowFocusedProvider.overrideWithValue(() async => focused),
    ]);
    addTearDown(container.dispose);
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        navigatorKey: navigatorKey,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Consumer(builder: (context, ref, _) {
          answerMcpRequests(ref, () => navigatorKey.currentContext);
          return Scaffold(
            body: ValueListenableBuilder<bool>(
              valueListenable: roomShown,
              builder: (_, shown, _) => shown ? const SizedBox(width: 420, child: AiRoomWaiting()) : const SizedBox.shrink(),
            ),
          );
        }),
      ),
    ));
    await tester.pump();
  }

  McpRunRequest run({bool inApp = false}) => McpRunRequest(
        caller: inApp
            ? McpCaller.inApp(arrivedAt: DateTime.now())
            : McpCaller(name: 'Claude Code', label: 'Claude Code', tokenId: '0123456789abcdef', arrivedAt: DateTime.now()),
        hostName: 'web-01',
        command: 'sudo systemctl restart nginx',
        dangers: const [],
      );

  Future<bool> ask(McpRequest r) => askMcp(container.read, r);

  // (Not pumpAndSettle: the waiting card pulses for as long as a question waits.)
  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
  }

  Finder dialog() => find.byType(ZestConfirmDialog);

  testWidgets('with the room on screen and the window in front, the question waits there; Review opens its dialog',
      (tester) async {
    await mount(tester, room: true);
    final r = run();
    final answer = ask(r);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.byKey(const ValueKey('ai-room-waiting')), findsOneWidget);
    expect(find.textContaining('Claude Code'), findsWidgets);
    expect(find.text('web-01'), findsOneWidget);
    expect(find.text('sudo systemctl restart nginx'), findsOneWidget);
    expect(find.byKey(const ValueKey('ai-room-waiting-left')), findsOneWidget);
    expect(dialog(), findsNothing, reason: 'no dialog over the person\'s work');

    await tester.tap(find.byKey(const ValueKey('ai-room-review')));
    await settle(tester);
    expect(dialog(), findsOneWidget, reason: 'Review opens the question\'s own dialog');
    // Review again (the dialog's backdrop covers the button: called as it would be) puts up no second one.
    unawaited(reviewMcpRequest(navigatorKey.currentContext!, r));
    await settle(tester);
    expect(dialog(), findsOneWidget);

    await tester.tap(find.text(AppLocalizations.of(tester.element(dialog()))!.mcpRunAllow));
    await settle(tester);
    expect(await answer, isTrue, reason: 'answered in the dialog');
    expect(find.byKey(const ValueKey('ai-room-waiting')), findsNothing, reason: 'gone once answered');
  });

  testWidgets('with the window behind another, the dialog comes up at once, as before', (tester) async {
    await mount(tester, room: true, front: false);
    final r = run();
    final answer = ask(r);
    await settle(tester);
    expect(dialog(), findsOneWidget);
    await tester.tap(find.text(AppLocalizations.of(tester.element(dialog()))!.mcpDeny));
    await settle(tester);
    expect(await answer, isFalse);
  });

  testWidgets('with no room on screen, the dialog comes up at once', (tester) async {
    await mount(tester, room: false);
    final answer = ask(run());
    await settle(tester);
    expect(dialog(), findsOneWidget);
    await tester.tap(find.text(AppLocalizations.of(tester.element(dialog()))!.mcpDeny));
    await settle(tester);
    expect(await answer, isFalse);
  });

  testWidgets('a question waiting in the room comes up as a dialog when the room goes', (tester) async {
    await mount(tester, room: true);
    final answer = ask(run());
    await tester.pump(const Duration(milliseconds: 50));
    expect(dialog(), findsNothing);
    roomShown.value = false;
    await settle(tester);
    expect(dialog(), findsOneWidget, reason: 'nothing waits unseen');
    await tester.tap(find.text(AppLocalizations.of(tester.element(dialog()))!.mcpDeny));
    await settle(tester);
    expect(await answer, isFalse);
  });

  testWidgets('a question nobody answers is no at its time, and leaves the room', (tester) async {
    await mount(tester, room: true);
    final r = McpRunRequest(
      caller: McpCaller(name: 'Cursor', tokenId: 'fedcba9876543210', arrivedAt: DateTime.now()),
      hostName: 'db-02',
      command: 'uptime',
      dangers: const [],
    );
    bool? got;
    unawaited(askMcp(container.read, r, timeout: const Duration(seconds: 3)).then((v) => got = v));
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.byKey(const ValueKey('ai-room-waiting')), findsOneWidget);
    await tester.pump(const Duration(seconds: 4));
    await tester.pump(const Duration(seconds: 1));
    expect(got, isFalse);
    expect(find.byKey(const ValueKey('ai-room-waiting')), findsNothing);
  });

  testWidgets('the in-app AI\'s questions are not held in the room', (tester) async {
    await mount(tester, room: true);
    final r = run(inApp: true);
    final answer = ask(r);
    await settle(tester);
    expect(find.byKey(const ValueKey('ai-room-waiting')), findsNothing);
    expect(dialog(), findsOneWidget, reason: 'with no AI panel counted, its question is a dialog as before');
    r.reply(false);
    await settle(tester);
    expect(await answer, isFalse);
  });
}
