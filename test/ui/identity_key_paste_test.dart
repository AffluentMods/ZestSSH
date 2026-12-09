import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/services/key_import_service.dart';
import 'package:zestssh/ui/screens/identity/identity_edit_screen.dart';

void main() {
  final l10n = lookupAppLocalizations(const Locale('en'));

  const pkcs8Ed25519 = '''-----BEGIN PRIVATE KEY-----
MC4CAQAwBQYDK2VwBCIEICb9Rh1Z8TTJOSXp/SWbFjcxcXr5AoF7NhjJI10Chryn
-----END PRIVATE KEY-----''';

  const pkcs8X25519 = '''-----BEGIN PRIVATE KEY-----
MC4CAQAwBQYDK2VuBCIEIJAsA6YyV+PCYWnbxYGC7NplYO1BC01IBrr/WIblRedL
-----END PRIVATE KEY-----''';

  const truncatedOpenSsh = '''-----BEGIN OPENSSH PRIVATE KEY-----
b3BlbnNzaC1rZXktdjEAAAAABG5vbmUAAAAEbm9uZQ==
-----END OPENSSH PRIVATE KEY-----''';

  Future<({String? pem, String? keyType, String? passphrase})> pasteAndSubmit(
    WidgetTester tester,
    String text,
  ) async {
    String? loadedPem;
    String? loadedType;
    String? loadedPassphrase;

    tester.view.physicalSize = const Size(1200, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          locale: const Locale('en'),
          home: Scaffold(
            body: Consumer(
              builder: (context, ref, _) => KeySetupDialog(
                ref: ref,
                initialTab: 1, // Paste tab
                onKeyLoaded: (pem, fingerprint, keyType, [passphrase]) {
                  loadedPem = pem;
                  loadedType = keyType;
                  loadedPassphrase = passphrase;
                },
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField).first, text);
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('key-setup-go')));
    await tester.pumpAndSettle();

    return (pem: loadedPem, keyType: loadedType, passphrase: loadedPassphrase);
  }

  testWidgets('pasting a PKCS#8 Ed25519 key succeeds without a passphrase prompt', (tester) async {
    final loaded = await pasteAndSubmit(tester, pkcs8Ed25519);
    expect(loaded.keyType, 'ssh-ed25519');
    expect(loaded.passphrase, isNull);
    expect(publicKeyLineOf(loaded.pem!),
        'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAII17MoTdTpHOuzlxuXp1WRLGxFLljPy2u7nhh9jsdOVd');
    expect(find.text(l10n.identityKeyPassphrase), findsNothing);
  });

  testWidgets('pasting an OpenSSH key with stray spaces succeeds without a passphrase prompt', (tester) async {
    final clean = File('packages/zest_ssh_core/test/fixtures/ssh-ed25519/id_ed25519').readAsStringSync();
    final messy = clean
        .split('\n')
        .map((l) => l.startsWith('-----') ? '  $l  ' : '  ${l.length > 8 ? '${l.substring(0, 8)}   ${l.substring(8)}' : l}  ')
        .join('\n');
    final loaded = await pasteAndSubmit(tester, messy);
    expect(loaded.keyType, 'ssh-ed25519');
    expect(loaded.passphrase, isNull);
    expect(publicKeyLineOf(loaded.pem!), publicKeyLineOf(clean));
    expect(find.text(l10n.identityKeyPassphrase), findsNothing);
  });

  testWidgets('pasting a corrupt OpenSSH key shows the real error, not a passphrase prompt', (tester) async {
    final loaded = await pasteAndSubmit(tester, truncatedOpenSsh);
    expect(loaded.pem, isNull);
    expect(find.text(l10n.identityKeyPassphrase), findsNothing);
    expect(find.text(l10n.keyImportDamaged), findsOneWidget);
  });

  testWidgets('pasting an unsupported PKCS#8 key shows unsupported error, not a passphrase prompt', (tester) async {
    final loaded = await pasteAndSubmit(tester, pkcs8X25519);
    expect(loaded.pem, isNull);
    expect(find.text(l10n.identityKeyPassphrase), findsNothing);
    expect(find.text(l10n.keyImportUnsupportedKind), findsOneWidget);
  });
}
