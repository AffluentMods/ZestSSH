import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/core/errors/error_codes.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/trigger_providers.dart';
import 'package:zestssh/ui/screens/triggers/triggers_screen.dart';
import 'package:zestssh/ui/widgets/top_snackbar.dart' show debugTopSnackBarOnPhone;

/// Every write fails, as a full disk would.
class _Failing implements TriggerCrud {
  @override
  dynamic noSuchMethod(Invocation invocation) => Future<void>.error(StateError('disk full'));
}

/// The phone's alert editor: a save that fails says so, with a code (it said nothing, and the
/// dialog was gone). (All names made up.)
void main() {
  final en = lookupAppLocalizations(const Locale('en'));

  testWidgets('a save that fails says so, with its code', (tester) async {
    debugTopSnackBarOnPhone = true;
    addTearDown(() => debugTopSnackBarOnPhone = null);
    final alert = TerminalTrigger(
      id: 'tr-1',
      name: 'Disk full',
      pattern: 'No space left',
      caseSensitive: false,
      notify: true,
      highlight: false,
      playSound: false,
      enabled: true,
      sortOrder: 0,
      createdAt: DateTime(2026, 11, 24),
    );
    await tester.pumpWidget(ProviderScope(
      overrides: [
        triggerCrudProvider.overrideWithValue(_Failing()),
        triggerScopeConnectionsProvider.overrideWith((ref) => Stream.value(const [])),
      ],
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('en'),
        home: Scaffold(
          body: Consumer(
            builder: (context, ref, _) => TextButton(
              onPressed: () => openTriggerEditor(context, ref, trigger: alert),
              child: const Text('edit'),
            ),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('edit'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('trigger-edit-save')));
    await tester.pumpAndSettle();
    expect(find.text(en.alertsSaveFailed(ErrorCodes.localSaveFailed.code)), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(minutes: 1));
  });
}
