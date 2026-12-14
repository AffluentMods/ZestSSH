import 'package:drift/drift.dart' show driftRuntimeOptions, Value;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/hosts/proxy_setting.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/features/ai/ai_provider.dart';
import 'package:zestssh/features/ai/ai_settings.dart';
import 'package:zestssh/features/ai/widgets/ai_settings_parts.dart';
import 'package:zestssh/features/orchards/spaces.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/ui/screens/connection/connection_edit_screen.dart';
import 'package:zestssh/ui/screens/desktop/widgets/settings_inline_view.dart';

import 'hosts_a11y_harness.dart';

/// Each field's name written out (`--dart-define=ZEST_NAMES_DUMP=true`).
const _dump = bool.fromEnvironment('ZEST_NAMES_DUMP');

class _NoOrchards implements OrchardDatabaseStorage {
  @override
  Future<bool> exists(String orchardId) async => false;
  @override
  Future<AppDatabase> open(String orchardId, String keyHex) async => throw StateError('no team here');
  @override
  Future<void> delete(String orchardId) async {}
  @override
  Future<List<String>> list() async => const [];
}

/// Text fields said by a name, not by their hint alone (5.5.4, review item
/// 8): a field named only by its example ("22", "proxy.example.com",
/// "MY_VAR") had no name for a screen reader once something was typed in
/// it and the hint went. Every field of the host editor, on a computer and
/// on a phone, in each of its parts, is said by its name with something in
/// it, and said once (a name the field's frame already says is not said
/// again). The same of the AI settings' fields and the Settings search.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final en = lookupAppLocalizations(const Locale('en'));

  /// The fleet, with a host reached through an HTTP proxy, one through a
  /// proxy command, and a program run on this device.
  Future<AppDatabase> withProxies() async {
    final db = await fleetDatabase();
    final at = Value(DateTime.utc(2026, 11, 24));
    Future<void> add(String id, ProxySetting proxy) => db.connectionsDao.insertConnection(ConnectionsCompanion(
          id: Value(id),
          label: Value(id),
          host: const Value('192.0.2.10'),
          port: const Value(22),
          protocol: const Value('ssh'),
          proxy: Value(proxy.encode()),
          createdAt: at,
          updatedAt: at,
        ));
    await add('h-http', const ProxySetting(kind: ProxyKind.http, host: 'proxy.example.com', port: 3128));
    await add('h-cmd', const ProxySetting(kind: ProxyKind.command, command: 'nc -X connect -x proxy.example.com:3128 %h %p'));
    // A program run on this device: its program, arguments and folder.
    await db.connectionsDao.insertConnection(ConnectionsCompanion(
      id: const Value('h-local'),
      label: const Value('h-local'),
      host: const Value('localhost'),
      port: const Value(0),
      protocol: const Value('localShell'),
      createdAt: at,
      updatedAt: at,
    ));
    return db;
  }

  /// What is wrong with the names of the text fields on screen once
  /// something is typed in them: a field said by no name, or by one name
  /// twice. Each as its hint (or its place) and what it is said as.
  Future<Map<String, String>> problems(WidgetTester tester) async {
    final out = <String, String>{};
    // Found again each time: a field typed in may build those after it anew.
    for (var i = 0;; i++) {
      final fields = find.byType(EditableText).evaluate().toList();
      if (i >= fields.length) break;
      final element = fields[i];
      final editable = element.widget as EditableText;
      if (editable.readOnly) continue;
      final at = find.byElementPredicate((e) => identical(e, element));
      if (at.hitTestable().evaluate().isEmpty) {
        await tester.ensureVisible(at);
        await a11ySettle(tester, rounds: 2);
      }
      final decorator = find.ancestor(of: at, matching: find.byType(InputDecorator));
      final hint = decorator.evaluate().isEmpty
          ? null
          : tester.widget<InputDecorator>(decorator.first).decoration.hintText;
      final typed = editable.controller.text.isEmpty ? 'x' : editable.controller.text;
      editable.controller.text = typed;
      // (The hint fades out: until it has, it is still said.)
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 1500));
      final parts = [
        for (final p in tester.getSemantics(at).label.split('\n'))
          // (What is typed, and the example, are not its name.)
          if (p.trim().isNotEmpty && p.trim() != typed && p.trim() != hint) p.trim(),
      ];
      final where = hint ?? 'field $i';
      if (_dump) debugPrint('NAME $where => ${tester.getSemantics(at).label.split(String.fromCharCode(10)).join(' | ')}');
      if (parts.isEmpty) {
        out[where] = 'no name';
      } else if (parts.toSet().length != parts.length) {
        out[where] = 'a name said twice: ${parts.join(' | ')}';
      }
    }
    return out;
  }

  /// Opens the part, fold or row named [text], where the host has it (a
  /// program run on this device has no network or sign-in).
  Future<void> open(WidgetTester tester, String text) async {
    final at = find.text(text, skipOffstage: false);
    if (at.evaluate().isEmpty) return;
    await tester.ensureVisible(at.first);
    await a11ySettle(tester, rounds: 2);
    await tester.tap(at.first);
    await a11ySettle(tester, rounds: 3);
  }

  void onComputer(bool computer) {
    debugDefaultTargetPlatformOverride = computer ? TargetPlatform.windows : TargetPlatform.android;
    debugHostFormOnComputer = computer;
    addTearDown(() {
      debugDefaultTargetPlatformOverride = null;
      debugHostFormOnComputer = null;
    });
  }

  for (final host in ['c8', 'h-http', 'h-cmd', 'h-local']) {
    testWidgets('the host editor on a computer ($host): every text field of every part is said by its name, once',
        (tester) async {
      onComputer(true);
      final handle = tester.ensureSemantics();
      final db = (await tester.runAsync(withProxies))!;
      await pumpA11y(tester, ConnectionEditScreen(connectionId: host, inDialog: true, onClose: () {}),
          db: db, size: const Size(1100, 1400));
      final found = <String, String>{};
      for (final part in [
        en.connectionEditRailBasic,
        en.connectionEditRailAuth,
        en.connectionEditRailNetwork,
        en.connectionEditRailTerminal,
        en.connectionEditRailAdvanced,
      ]) {
        await open(tester, part);
        if (part == en.connectionEditRailAdvanced) {
          // A variable and a step, with their fields.
          await open(tester, en.connectionEditEnvAdd);
          await open(tester, en.logonActionsAddStep);
        }
        found.addAll({for (final e in (await problems(tester)).entries) '$part: ${e.key}': e.value});
      }
      expect(found, isEmpty);
      handle.dispose();
      await finishA11y(tester);
    });
  }

  for (final host in ['c0', 'h-http', 'h-cmd', 'h-local']) {
    testWidgets('the host editor on a phone ($host): every text field is said by its name, once', (tester) async {
      onComputer(false);
      final handle = tester.ensureSemantics();
      final db = (await tester.runAsync(withProxies))!;
      await pumpA11y(tester, ConnectionEditScreen(connectionId: host), db: db, size: const Size(400, 6000), touch: true);
      await open(tester, en.hostFormMoreOptions);
      await open(tester, en.hostFormAdvancedOptions);
      await open(tester, en.connectionEditEnvAdd);
      await open(tester, en.logonActionsAddStep);
      expect(await problems(tester), isEmpty);
      handle.dispose();
      await finishA11y(tester);
    });
  }

  // The AI settings: its address, key and typed model, on a computer's
  // Settings page and on a phone's, and the computer's Settings search.
  for (final computer in [true, false]) {
    testWidgets('the AI settings on a ${computer ? 'computer' : 'phone'}: the address, key and model fields are said '
        'by their names, once', (tester) async {
      debugDefaultTargetPlatformOverride = computer ? TargetPlatform.windows : TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final handle = tester.ensureSemantics();
      final s = await pumpA11y(
        tester,
        computer ? const SettingsInlineView() : const AiSettingsScreen(),
        size: computer ? const Size(1274, 2400) : const Size(400, 2400),
        touch: !computer,
        scaffold: computer,
        prefs: {kSettingsLastSectionKey: 'assistant'},
        overrides: [orchardDatabaseStorageProvider.overrideWithValue(_NoOrchards())],
      );
      // A compatible service: its address is typed, and its model's name.
      await s.container.read(aiSettingsProvider.notifier).setKind(AiProviderKind.compatible);
      await a11ySettle(tester);
      expect(find.byKey(const ValueKey('ai-address')), findsOneWidget);
      expect(find.byKey(const ValueKey('ai-key-input')), findsOneWidget);
      expect(await problems(tester), isEmpty);
      handle.dispose();
      await finishA11y(tester);
    });
  }
}
