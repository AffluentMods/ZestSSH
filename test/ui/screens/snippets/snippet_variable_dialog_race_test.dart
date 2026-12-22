import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/ui/screens/snippets/widgets/snippet_variable_dialog.dart';

void main() {
  testWidgets('double-tapping an inline option advances only one step and does not auto-submit the next step',
      (tester) async {
    Map<String, String>? result;
    var dialogClosed = false;

    await tester.pumpWidget(MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      locale: const Locale('en'),
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () async {
              result = await showVariableInputDialog(
                context: context,
                variables: const [],
                snippetLabel: 'Deploy',
                command: r'deploy $[staging,prod] $[restart,wipe]',
              );
              dialogClosed = true;
            },
            child: const Text('Run'),
          ),
        ),
      ),
    ));

    await tester.tap(find.text('Run'));
    await tester.pumpAndSettle();

    // Double-tap "staging" on step 1 within 200ms.
    await tester.tap(find.text('staging'));
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tap(find.text('staging'));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();

    expect(dialogClosed, isFalse,
        reason: 'double-tapping step 1 must not auto-submit step 2 with its pre-selected default');
    expect(result, isNull);
    expect(find.text('wipe'), findsOneWidget, reason: 'dialog must stay on step 2');
  });
}
