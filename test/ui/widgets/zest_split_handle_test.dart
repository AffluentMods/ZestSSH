import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/theme/zest_tokens.dart';
import 'package:zestssh/ui/widgets/list_editor_split.dart';
import 'package:zestssh/ui/widgets/zest_split_handle.dart';

/// The app's one split handle (5.5.4, taken out of the panes' divider): it
/// lights up under the pointer, a double click resets, a drag reports its
/// steps. Four of the five splitters of a computer had no highlight or no
/// double click.
void main() {
  Color lineOf(WidgetTester tester, Finder handle) => tester
      .widget<AnimatedContainer>(find.descendant(of: handle, matching: find.byType(AnimatedContainer)))
      .decoration
      .let((d) => (d as BoxDecoration?)?.color ?? Colors.transparent);

  testWidgets('it lights up under the pointer, reports a drag, and a double click resets', (tester) async {
    final steps = <double>[];
    var resets = 0;
    var ends = 0;
    await tester.pumpWidget(MaterialApp(
      home: Row(children: [
        const Expanded(child: SizedBox()),
        ZestSplitHandle(
          key: const ValueKey('h'),
          axis: Axis.horizontal,
          restLine: Colors.grey,
          onDragUpdate: (d) => steps.add(d.delta.dx),
          onDragEnd: () => ends++,
          onReset: () => resets++,
        ),
        const Expanded(child: SizedBox()),
      ]),
    ));
    final handle = find.byKey(const ValueKey('h'));
    expect(lineOf(tester, handle), Colors.grey, reason: 'its line at rest');
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: tester.getCenter(handle));
    addTearDown(mouse.removePointer);
    await tester.pump();
    expect(lineOf(tester, handle), ZestTokens.brand, reason: 'lit under the pointer');
    await tester.drag(handle, const Offset(40, 0));
    await tester.pumpAndSettle();
    expect(steps.fold<double>(0, (a, b) => a + b), closeTo(40, 0.01));
    expect(ends, 1);
    await tester.tap(handle);
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tap(handle);
    await tester.pumpAndSettle();
    expect(resets, 1);
  });

  testWidgets('a list beside its editor: a double click on the handle puts the share back', (tester) async {
    tester.view.physicalSize = const Size(1200, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(
        body: ListEditorSplit(
          list: SizedBox.expand(key: ValueKey('list')),
          editor: SizedBox.expand(key: ValueKey('editor')),
        ),
      ),
    ));
    await tester.pumpAndSettle();
    final list = find.byKey(const ValueKey('list'));
    final width = tester.getSize(list).width;
    final handle = find.byKey(const ValueKey('list-editor-resize'));
    await tester.drag(handle, const Offset(150, 0));
    await tester.pumpAndSettle();
    expect(tester.getSize(list).width, greaterThan(width + 100));
    await tester.tap(handle);
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tap(handle);
    await tester.pumpAndSettle();
    expect(tester.getSize(list).width, closeTo(width, 1));
  });
}

extension<T> on T {
  R let<R>(R Function(T) f) => f(this);
}
