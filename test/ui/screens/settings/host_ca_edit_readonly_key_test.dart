import 'dart:io';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/host_cas/host_cas.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/ui/screens/settings/host_cas_screen.dart';

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  testWidgets('editing an existing Host CA marks the public key field readOnly', (tester) async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final pubLine = File('packages/zest_ssh_core/test/fixtures/host-certs/ca_ed25519.pub').readAsStringSync().trim();
    final parsed = HostCaKey.parse(pubLine);
    await HostCas(db).add(name: 'Corp CA', key: parsed, patterns: '*.example.invalid');
    final existing = (await db.select(db.hostCas).get()).single;

    await tester.pumpWidget(MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      locale: const Locale('en'),
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => HostCaForm.show(context, db: db, editing: existing, vaults: const []),
            child: const Text('Edit CA'),
          ),
        ),
      ),
    ));

    await tester.tap(find.text('Edit CA'));
    await tester.pumpAndSettle();

    final keyField = find.descendant(
      of: find.byKey(const ValueKey('host-ca-key')),
      matching: find.byType(TextField),
    );
    expect(keyField, findsOneWidget);
    expect(tester.widget<TextField>(keyField).readOnly, isTrue,
        reason: 'Host CA public key is immutable on edit and must not appear editable');
  });
}
