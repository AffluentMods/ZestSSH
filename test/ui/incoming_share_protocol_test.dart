import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/settings_providers.dart';
import 'package:zestssh/services/connection_share_service.dart';
import 'package:zestssh/ui/screens/connection/incoming_share_dialog.dart';
import 'package:zestssh/utils/redactor.dart';

/// The question before a host shared as a file is added says how the host
/// is reached when it is not SSH, and for Telnet that a password typed there
/// crosses the network unencrypted: a hand-edited file can say `telnet`.
void main() {
  final l10n = lookupAppLocalizations(const Locale('en'));

  ZestImportData file(String protocol) => ZestImportData(
        label: 'web 01',
        host: '192.168.10.5',
        port: protocol == 'telnet' ? 23 : 22,
        protocol: protocol,
        colorIndex: 0,
        zlibCompression: false,
        keepAliveSeconds: 0,
        username: 'deploy',
        password: 'from-the-file',
      );

  Future<void> show(WidgetTester tester, ZestImportData data) async {
    tester.view.physicalSize = const Size(1200, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(ProviderScope(
      overrides: [
        recordingModeProvider.overrideWith((ref) => false),
        recordingRedactLevelProvider.overrideWith((ref) => RedactLevel.layout),
      ],
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('en'),
        home: Scaffold(body: IncomingShareDialog.file(file: data)),
      ),
    ));
    await tester.pumpAndSettle();
  }

  testWidgets('Telnet is named, with what it means for the password', (tester) async {
    await show(tester, file('telnet'));
    expect(find.byKey(const ValueKey('incoming-share-protocol')), findsOneWidget);
    expect(find.text(l10n.incomingShareFieldProtocol), findsOneWidget);
    expect(find.text('Telnet'), findsOneWidget);
    expect(find.text(l10n.connectionEditTelnetWarning), findsOneWidget);
  });

  testWidgets('another kind is named, with no Telnet warning; SSH needs no row', (tester) async {
    await show(tester, file('mosh'));
    expect(find.text('Mosh'), findsOneWidget);
    expect(find.text(l10n.connectionEditTelnetWarning), findsNothing);

    await show(tester, file('ssh'));
    expect(find.byKey(const ValueKey('incoming-share-protocol')), findsNothing);
    expect(find.text(l10n.connectionEditTelnetWarning), findsNothing);
  });
}
