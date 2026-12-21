import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/desktop_providers.dart';
import 'package:zestssh/providers/purchase_providers.dart';
import 'package:zestssh/theme/app_theme.dart';
import 'package:zestssh/ui/screens/connection/connection_edit_screen.dart';
import 'package:zestssh/ui/widgets/zest_select.dart';

class _Pro extends StateNotifier<bool> implements ProStatusNotifier {
  _Pro(super.state);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// The host editor's Wake through (5.5): None (this device) or a saved SSH
/// host, never the host itself and never a host of another kind; Save writes
/// the host chosen, and None after one was chosen as an empty text (so the
/// change travels); with one chosen, Send to must be an IPv4 address. The
/// field once called Broadcast address is Send to, with a line on what a
/// unicast address needs. (All names and addresses made up.)
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final en = lookupAppLocalizations(const Locale('en'));
  final at = DateTime(2026, 12, 16);
  late AppDatabase db;

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 40)));
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> open(WidgetTester tester, {String? via, String broadcast = '192.168.10.255'}) async {
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
        const MethodChannel('dev.fluttercommunity.plus/connectivity'), (call) async => ['wifi']);
    messenger.setMockStreamHandler(const EventChannel('dev.fluttercommunity.plus/connectivity_status'),
        MockStreamHandler.inline(onListen: (arguments, events) {}));
    tester.view.physicalSize = const Size(1300, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    await tester.runAsync(() async {
      Future<void> host(String id, String label, String protocol, {String? mac, String? wolVia, String? bcast}) =>
          db.into(db.connections).insert(ConnectionsCompanion.insert(
                id: id,
                label: label,
                host: '192.168.10.${10 + id.length}',
                protocol: Value(protocol),
                wolMacAddress: Value(mac),
                wolBroadcastAddress: Value(bcast),
                wolViaHostId: Value(wolVia),
                createdAt: at,
                updatedAt: at,
              ));
      await host('pc', 'gaming-pc', 'rdp', mac: 'AA:BB:CC:0D:0E:0F', wolVia: via, bcast: broadcast);
      await host('pi', 'pi-gateway', 'ssh');
      await host('nas', 'nas-01', 'ssh');
      await host('tel', 'old-switch', 'telnet');
      await host('files', 'file-drop', 'sftp');
      await host('vnc', 'lab-screen', 'vnc');
    });
    final c = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      databaseProvider.overrideWithValue(db),
      treeDatabaseProvider.overrideWithValue(db),
      isProProvider.overrideWith((ref) => _Pro(true)),
    ]);
    addTearDown(c.dispose);
    await tester.pumpWidget(UncontrolledProviderScope(
      container: c,
      child: MaterialApp(
        theme: AppTheme.dark(),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: ConnectionEditScreen(
            connectionId: 'pc',
            inDialog: true,
            initialSection: HostEditorSection.advanced,
            onClose: () {},
          ),
        ),
      ),
    ));
    await settle(tester);
  }

  Finder select() => find.byKey(const ValueKey('host-edit-wake-through'));
  ZestSelect<String?> selectWidget(WidgetTester tester) => tester.widget<ZestSelect<String?>>(select());

  Future<void> tap(WidgetTester tester, Finder f) async {
    await tester.ensureVisible(f);
    await tester.pump();
    await tester.tap(f);
    await settle(tester);
  }

  Future<void> pick(WidgetTester tester, String label) async {
    await tap(tester, select());
    await tap(tester, find.descendant(of: find.byType(MenuItemButton), matching: find.text(label)).last);
  }

  Future<void> save(WidgetTester tester) => tap(tester, find.text(en.connectionSaveChanges));

  Future<void> finish(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(hours: 1));
  }

  testWidgets('it offers None and the saved SSH hosts only: not the host itself, Telnet, SFTP only or a screen',
      (tester) async {
    await open(tester);
    expect(find.text(en.connectionWakeThrough), findsOneWidget);
    expect(find.text(en.connectionWakeThroughHelp), findsOneWidget);
    final s = selectWidget(tester);
    expect({for (final i in s.items) i.value}, {null, 'pi', 'nas'});
    expect(s.items.first.label, en.connectionWakeThroughNone);
    expect(s.value, isNull);
    // The field once called Broadcast address, with its line.
    expect(find.text('Send to'), findsOneWidget);
    expect(find.text(en.connectionWolSendToHelp), findsOneWidget);
    expect(find.text('Broadcast address'), findsNothing);
    await finish(tester);
  });

  testWidgets('a host chosen is saved; None after it is saved as an empty text', (tester) async {
    await open(tester);
    await pick(tester, 'pi-gateway');
    await save(tester);
    expect((await tester.runAsync(() => db.connectionsDao.getById('pc')))!.wolViaHostId, 'pi');
    await finish(tester);

    await open(tester, via: 'pi');
    expect(selectWidget(tester).value, 'pi');
    await pick(tester, en.connectionWakeThroughNone);
    await save(tester);
    expect((await tester.runAsync(() => db.connectionsDao.getById('pc')))!.wolViaHostId, '');
    await finish(tester);
  });

  testWidgets('never chosen and left so: Save writes nothing for it', (tester) async {
    await open(tester);
    final mac = find.byWidgetPredicate((w) => w is EditableText && w.controller.text == 'AA:BB:CC:0D:0E:0F');
    await tester.enterText(mac.first, 'AA:BB:CC:0D:0E:10');
    await settle(tester);
    await save(tester);
    final pc = (await tester.runAsync(() => db.connectionsDao.getById('pc')))!;
    expect(pc.wolMacAddress, 'AA:BB:CC:0D:0E:10');
    expect(pc.wolViaHostId, isNull);
    await finish(tester);
  });

  testWidgets('with a host chosen, a name in Send to is refused at Save, and nothing is written', (tester) async {
    await open(tester, broadcast: 'gaming-pc.example.com');
    await pick(tester, 'nas-01');
    await save(tester);
    expect(find.text(en.connectionWolSendToNeedsIp), findsOneWidget);
    expect((await tester.runAsync(() => db.connectionsDao.getById('pc')))!.wolViaHostId, isNull);
    await finish(tester);
  });

  testWidgets('a host chosen that is no longer saved is said to be so, not shown as None', (tester) async {
    await open(tester, via: 'gone');
    final s = selectWidget(tester);
    expect(s.value, 'gone');
    expect(s.items.where((i) => i.value == 'gone').single.label, en.connectionWakeThroughGone);
    await finish(tester);
  });
}
