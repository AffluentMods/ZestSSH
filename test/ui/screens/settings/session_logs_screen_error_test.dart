import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/settings_providers.dart';
import 'package:zestssh/ui/screens/settings/session_logs_screen.dart';

void main() {
  final en = lookupAppLocalizations(const Locale('en'));

  testWidgets('SessionLogsScreen shows empty state instead of an infinite spinner when the log folder fails to resolve',
      (tester) async {
    await tester.pumpWidget(ProviderScope(
      overrides: [
        sessionLogEffectiveDirProvider.overrideWith((ref) => Future<String>.error(StateError('no storage dir'))),
      ],
      child: const MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: Locale('en'),
        home: SessionLogsScreen(),
      ),
    ));
    await tester.pump();
    await tester.pump();

    expect(find.byType(CircularProgressIndicator), findsNothing,
        reason: 'an error resolving the log directory must not leave an infinite spinner');
    expect(find.text(en.sessionLogsEmpty), findsOneWidget);
  });
}
