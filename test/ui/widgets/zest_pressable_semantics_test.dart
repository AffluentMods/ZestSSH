import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/ui/widgets/zest_pressable.dart';

/// A link stands alone for a screen reader: beside plain words ("Screens",
/// "+ Add a screen") it had all of them for its name, and the middle of what it
/// named was not the control.
void main() {
  testWidgets('a link beside words has its own name and place', (tester) async {
    final handle = tester.ensureSemantics();
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Semantics(
          container: true,
          child: Column(children: [
            const Text('Screens'),
            ZestPressable(onTap: () {}, link: true, child: const Text('+ Add a screen')),
            const Text('See this desktop'),
          ]),
        ),
      ),
    ));
    final node = tester.getSemantics(find.text('+ Add a screen'));
    expect(node, isSemantics(label: '+ Add a screen', isLink: true, hasTapAction: true, isFocusable: true));
    handle.dispose();
  });
}
