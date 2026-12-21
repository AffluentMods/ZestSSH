// The pointer over the app's Material buttons (5.5.4): Flutter's own default
// became the arrow on every button, so the SFTP pane's Retry and every other
// stock button read as something that could not be clicked. The theme sets
// the hand while a button can be pressed and the arrow while it cannot.
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RendererBinding;
import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/theme/themes/all_themes.dart';

void main() {
  final kinds = <String, Widget Function(VoidCallback?)>{
    'filled': (on) => FilledButton(onPressed: on, child: const Text('Filled')),
    'filled icon': (on) => FilledButton.icon(onPressed: on, icon: const Icon(Icons.refresh), label: const Text('Filled icon')),
    'elevated': (on) => ElevatedButton(onPressed: on, child: const Text('Elevated')),
    'outlined': (on) => OutlinedButton(onPressed: on, child: const Text('Outlined')),
    'text': (on) => TextButton(onPressed: on, child: const Text('Text')),
    'icon': (on) => IconButton(onPressed: on, icon: const Icon(Icons.close)),
  };

  for (final compact in [true, false]) {
    for (final enabled in [true, false]) {
      testWidgets('${compact ? 'computer' : 'phone'}: every button kind shows '
          '${enabled ? 'the hand' : 'the arrow while it cannot be pressed'}', (tester) async {
        final theme = BuiltInThemes.getById('default_dark').toThemeData(compact: compact);
        final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse, pointer: 1);
        await mouse.addPointer(location: Offset.zero);
        addTearDown(mouse.removePointer);
        for (final entry in kinds.entries) {
          final key = ValueKey(entry.key);
          await tester.pumpWidget(MaterialApp(
            theme: theme,
            home: Scaffold(body: Center(child: KeyedSubtree(key: key, child: entry.value(enabled ? () {} : null)))),
          ));
          await mouse.moveTo(Offset.zero);
          await tester.pump();
          await mouse.moveTo(tester.getCenter(find.byKey(key)));
          await tester.pump();
          expect(RendererBinding.instance.mouseTracker.debugDeviceActiveCursor(1),
              enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
              reason: entry.key);
        }
      });
    }
  }
}
