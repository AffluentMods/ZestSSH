import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/ui/widgets/words_row.dart';

/// Words as wide as told: a box that says what it needs and takes no more
/// than it is offered.
Widget words(String name, double width) => ConstrainedBox(
      key: ValueKey(name),
      constraints: BoxConstraints(maxWidth: width),
      child: const SizedBox(width: 10000, height: 20),
    );

void main() {
  Future<void> show(WidgetTester tester, double width, List<Widget> children,
      {double restAtLeast = 0, TextDirection direction = TextDirection.ltr}) =>
      tester.pumpWidget(Directionality(
        textDirection: direction,
        child: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(width: width, child: WordsRow(restAtLeast: restAtLeast, children: children)),
        ),
      ));
  double widthOf(WidgetTester tester, String name) => tester.getSize(find.byKey(ValueKey(name))).width;

  testWidgets('Words that fit are whole, whatever each one needs', (tester) async {
    await show(tester, 400, [
      Flexible(child: words('long', 300)),
      const SizedBox(width: 10),
      Flexible(child: words('short', 60)),
    ]);
    expect(widthOf(tester, 'long'), 300);
    expect(widthOf(tester, 'short'), 60);
  });

  testWidgets('Where they do not fit the short one stays whole and the long one gives way', (tester) async {
    await show(tester, 300, [
      Flexible(child: words('long', 500)),
      const SizedBox(width: 10),
      Flexible(child: words('short', 60)),
    ]);
    expect(widthOf(tester, 'short'), 60);
    expect(widthOf(tester, 'long'), closeTo(229, 1), reason: 'all that the gap and the short one leave');
  });

  testWidgets('Two long ones share the row evenly', (tester) async {
    await show(tester, 310, [
      Flexible(child: words('a', 500)),
      const SizedBox(width: 10),
      Flexible(child: words('b', 400)),
    ]);
    expect(widthOf(tester, 'a'), closeTo(150, 1));
    expect(widthOf(tester, 'b'), closeTo(150, 1));
  });

  testWidgets('A Spacer or an Expanded takes all the rest: the last child ends where the row does', (tester) async {
    for (final direction in TextDirection.values) {
      await show(tester, 400, direction: direction, [
        Flexible(child: words('name', 80)),
        const Spacer(),
        const SizedBox(key: ValueKey('button'), width: 40, height: 20),
      ]);
      expect(widthOf(tester, 'name'), 80);
      final button = tester.getRect(find.byKey(const ValueKey('button')));
      expect(direction == TextDirection.ltr ? 400 - button.right : button.left, closeTo(0, 0.6));
    }
  });

  testWidgets('An Expanded keeps the least it is given', (tester) async {
    await show(tester, 400, restAtLeast: 120, [
      Flexible(child: words('name', 900)),
      Expanded(child: words('rest', 900)),
    ]);
    expect(widthOf(tester, 'rest'), closeTo(120, 1));
    expect(widthOf(tester, 'name'), closeTo(280, 1));
  });

  testWidgets('It says how wide it is, and is laid out the same every time', (tester) async {
    Widget row(double long) => Directionality(
          textDirection: TextDirection.ltr,
          child: Align(
            alignment: Alignment.topLeft,
            child: IntrinsicWidth(
              child: WordsRow(mainAxisSize: MainAxisSize.min, children: [
                Flexible(child: words('a', long)),
                Flexible(child: words('b', 40)),
              ]),
            ),
          ),
        );
    await tester.pumpWidget(row(200));
    expect(tester.getSize(find.byType(WordsRow)).width, 240);
    await tester.pumpWidget(row(100));
    expect(tester.getSize(find.byType(WordsRow)).width, 140);
    await tester.pumpWidget(row(200));
    expect(tester.getSize(find.byType(WordsRow)).width, 240);
  });
}
