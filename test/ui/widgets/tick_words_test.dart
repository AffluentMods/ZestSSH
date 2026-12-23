import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/ui/widgets/tick_words.dart';

/// The words beside a checkbox press as the box does, and a screen reader
/// finds one control, not two.
void main() {
  testWidgets('pressing the words ticks the box; turned off, nothing', (tester) async {
    var on = false;
    var enabled = true;
    late StateSetter set;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: StatefulBuilder(builder: (context, setState) {
          set = setState;
          return MergeSemantics(
            child: Row(children: [
              Checkbox(value: on, onChanged: enabled ? (v) => setState(() => on = v!) : null),
              TickWords(onTap: enabled ? () => setState(() => on = !on) : null, child: const Text('Include it')),
            ]),
          );
        }),
      ),
    ));
    await tester.tap(find.text('Include it'));
    await tester.pump();
    expect(on, isTrue);
    expect(tester.getSemantics(find.byType(Checkbox)), isSemantics(label: 'Include it', isChecked: true, hasTapAction: true));
    set(() => enabled = false);
    await tester.pump();
    await tester.tap(find.text('Include it'));
    await tester.pump();
    expect(on, isTrue);
  });
}
