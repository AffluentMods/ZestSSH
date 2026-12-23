import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/ui/widgets/zest_refresh_button.dart';

/// A press on a refresh button shows, however quick the answer.
void main() {
  Future<void> pump(WidgetTester tester, Future<void> Function() refresh) => tester.pumpWidget(MaterialApp(
        home: Scaffold(body: ZestRefreshButton(tooltip: 'Check again', color: Colors.white, onRefresh: refresh)),
      ));
  final spinner = find.byType(CircularProgressIndicator);

  testWidgets('a quick one turns for a moment, and a second press meanwhile starts nothing', (tester) async {
    var asked = 0;
    await pump(tester, () async => asked++);
    await tester.tap(find.byType(IconButton));
    await tester.pump();
    expect(spinner, findsOneWidget);
    await tester.tap(find.byType(IconButton));
    await tester.pump(const Duration(milliseconds: 400));
    expect((asked, spinner.evaluate().length), (1, 1));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump();
    expect(spinner, findsNothing);
  });

  testWidgets('a slow one turns until it is done, and may go away meanwhile', (tester) async {
    final done = Completer<void>();
    await pump(tester, () => done.future);
    await tester.tap(find.byType(IconButton));
    await tester.pump(const Duration(seconds: 5));
    await tester.pump();
    expect(spinner, findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    done.complete();
    await tester.pump();
    expect(tester.takeException(), isNull);
  });
}
