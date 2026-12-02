// The host form's Proxy (5.0), under Network: None, an HTTP or a SOCKS5 proxy
// with its address, port and an optional sign-in (a saved key, sent
// unencrypted only where the switch allows it), or on a computer a proxy
// command. A host saved with no proxy keeps none; a command typed here is
// agreed to on this device, as a local host's program is.
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/hosts/proxy_setting.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/purchase_providers.dart';
import 'package:zestssh/services/local_program_failure.dart';
import 'package:zestssh/theme/app_theme.dart';
import 'package:zestssh/theme/ui_density.dart' show ZestDensity;
import 'package:zestssh/ui/screens/connection/connection_edit_screen.dart';

class _Pro extends StateNotifier<bool> implements ProStatusNotifier {
  _Pro(super.state);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final en = lookupAppLocalizations(const Locale('en'));
  const http = ProxySetting(kind: ProxyKind.http, host: 'proxy.example.com', port: 3128);
  const command = ProxySetting(kind: ProxyKind.command, command: 'nc -X connect -x proxy.example.com:3128 %h %p');

  const later = '{"type":"quic-relay","host":"relay.example"}';
  late AppDatabase db;
  late SharedPreferences prefs;

  setUp(() async {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    final at = Value(DateTime.utc(2026, 11, 24));
    Future<void> add(String id, {String? proxy, String protocol = 'ssh'}) =>
        db.connectionsDao.insertConnection(ConnectionsCompanion(
          id: Value(id),
          label: Value(id),
          host: const Value('192.0.2.10'),
          port: const Value(22),
          protocol: Value(protocol),
          proxy: Value(proxy),
          createdAt: at,
          updatedAt: at,
        ));
    await add('h-plain');
    await add('h-http', proxy: http.encode());
    await add('h-cmd', proxy: command.encode());
    await add('h-serial', proxy: http.encode(), protocol: 'serial');
    await add('h-mosh', proxy: http.encode(), protocol: 'mosh');
    await add('h-later', proxy: later);
  });

  tearDown(() async {
    await db.close();
  });

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 40)));
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> pump(WidgetTester tester, Widget home) async {
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
        const MethodChannel('dev.fluttercommunity.plus/connectivity'), (call) async => ['wifi']);
    messenger.setMockStreamHandler(const EventChannel('dev.fluttercommunity.plus/connectivity_status'),
        MockStreamHandler.inline(onListen: (arguments, events) {}));
    tester.view.physicalSize = const Size(1300, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues(const {});
    prefs = await SharedPreferences.getInstance();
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
        theme: AppTheme.dark().copyWith(extensions: [...AppTheme.dark().extensions.values, const ZestDensity(touch: false)]),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('en'),
        home: Scaffold(body: home),
      ),
    ));
    await settle(tester);
  }

  Future<void> finish(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(hours: 1));
  }

  Finder keyed(String key) => find.byKey(ValueKey(key), skipOffstage: false);
  String typed(WidgetTester tester, String key) => tester.widget<TextFormField>(keyed(key)).controller!.text;

  Future<void> toNetwork(WidgetTester tester) async {
    await tester.tap(find.text(en.connectionEditRailNetwork));
    await settle(tester);
  }

  Future<void> type(WidgetTester tester, String key, String text) async {
    await tester.ensureVisible(keyed(key));
    await tester.pump();
    await tester.enterText(keyed(key), text);
    await tester.pump();
  }

  Future<void> save(WidgetTester tester) async {
    await tester.tap(find.text(en.connectionSaveChanges));
    await settle(tester);
  }

  testWidgets("a host's HTTP proxy shows in its form, and a change of its port is saved", (tester) async {
    await pump(tester, ConnectionEditScreen(connectionId: 'h-http', inDialog: true, onClose: () {}));
    await toNetwork(tester);
    expect(keyed('host-edit-proxy'), findsOneWidget);
    expect(typed(tester, 'host-edit-proxy-host'), 'proxy.example.com');
    expect(typed(tester, 'host-edit-proxy-port'), '3128');
    expect(find.text(en.proxyKindHttp, skipOffstage: false), findsWidgets);
    expect(keyed('host-edit-proxy-plain'), findsNothing, reason: 'no sign-in is chosen');

    await type(tester, 'host-edit-proxy-port', '8080');
    await save(tester);
    expect(ProxySetting.decode((await db.connectionsDao.getById('h-http'))!.proxy), http.copyWith(port: 8080));
    await tester.pump(const Duration(seconds: 7));
    await finish(tester);
  });

  // Serial over SSH signs in to its console server through the proxy, as an SSH host does, so its
  // form offers it. Mosh goes through none (a Mosh host set to go through one is not opened,
  // ZS-1029), so its form offers none.
  testWidgets("a serial console's proxy shows in its form; a Mosh host's form offers none", (tester) async {
    await pump(tester, ConnectionEditScreen(connectionId: 'h-serial', inDialog: true, onClose: () {}));
    await toNetwork(tester);
    expect(keyed('host-edit-proxy'), findsOneWidget);
    expect(typed(tester, 'host-edit-proxy-host'), 'proxy.example.com');
    await finish(tester);

    await pump(tester, ConnectionEditScreen(connectionId: 'h-mosh', inDialog: true, onClose: () {}));
    await toNetwork(tester);
    expect(keyed('host-edit-proxy'), findsNothing);
    await finish(tester);
  });

  testWidgets('an address that would read as an option is refused, and nothing is saved', (tester) async {
    await pump(tester, ConnectionEditScreen(connectionId: 'h-http', inDialog: true, onClose: () {}));
    await toNetwork(tester);
    await type(tester, 'host-edit-proxy-host', '-oProxyCommand=calc');
    await save(tester);
    expect(find.text(en.proxyAddressInvalid, skipOffstage: false), findsOneWidget);
    expect((await db.connectionsDao.getById('h-http'))!.proxy, http.encode());
    await tester.pump(const Duration(seconds: 7));
    await finish(tester);
  });

  // A proxy of a kind a later version made (from sync): the form cannot show it, says so, and keeps it as
  // it is on Save, so the host stays refused (ZS-1028) rather than dialled directly. (Save wrote None over
  // it.) Remove this proxy takes it away.
  testWidgets("a later version's proxy is kept on a save of another change, and Remove takes it away",
      (tester) async {
    await pump(tester, ConnectionEditScreen(connectionId: 'h-later', inDialog: true, onClose: () {}));
    await toNetwork(tester);
    expect(keyed('host-edit-proxy-unreadable'), findsOneWidget);
    await tester.tap(find.text(en.connectionEditRailBasic));
    await settle(tester);
    await tester.enterText(find.widgetWithText(TextField, 'h-later'), 'h-later renamed');
    await tester.pump();
    await save(tester);
    final kept = (await db.connectionsDao.getById('h-later'))!;
    expect(kept.label, 'h-later renamed');
    expect(kept.proxy, later, reason: 'kept as it came');
    await tester.pump(const Duration(seconds: 7));
    await finish(tester);

    await pump(tester, ConnectionEditScreen(connectionId: 'h-later', inDialog: true, onClose: () {}));
    await toNetwork(tester);
    await tester.ensureVisible(keyed('host-edit-proxy-unreadable-remove'));
    await tester.tap(keyed('host-edit-proxy-unreadable-remove'));
    await tester.pump();
    expect(keyed('host-edit-proxy-unreadable'), findsNothing);
    await save(tester);
    expect((await db.connectionsDao.getById('h-later'))!.proxy, ProxySetting.none.encode());
    await tester.pump(const Duration(seconds: 7));
    await finish(tester);
  });

  testWidgets('a host with no proxy saved with another change keeps none', (tester) async {
    await pump(tester, ConnectionEditScreen(connectionId: 'h-plain', inDialog: true, onClose: () {}));
    await toNetwork(tester);
    expect(keyed('host-edit-proxy-host'), findsNothing, reason: 'None: no address to type');
    await tester.tap(find.text(en.connectionEditRailBasic));
    await settle(tester);
    await tester.enterText(find.widgetWithText(TextField, 'h-plain'), 'h-plain renamed');
    await tester.pump();
    await save(tester);
    expect((await db.connectionsDao.getById('h-plain'))!.proxy, isNull,
        reason: 'it travels exactly as a host from before proxies');
    await tester.pump(const Duration(seconds: 7));
    await finish(tester);
  });

  testWidgets('a proxy command changed here is saved, refused while it needs a shell, and agreed to on this device',
      (tester) async {
    await pump(tester, ConnectionEditScreen(connectionId: 'h-cmd', inDialog: true, onClose: () {}));
    await toNetwork(tester);
    expect(typed(tester, 'host-edit-proxy-command'), command.command);

    await type(tester, 'host-edit-proxy-command', 'nc %h %p | tee /tmp/x');
    await save(tester);
    expect(find.text(en.proxyCommandInvalidShell, skipOffstage: false), findsOneWidget);
    expect((await db.connectionsDao.getById('h-cmd'))!.proxy, command.encode());

    const changed = 'nc -X 5 -x socks.example.com:1080 %h %p';
    await type(tester, 'host-edit-proxy-command', changed);
    await save(tester);
    expect(ProxySetting.decode((await db.connectionsDao.getById('h-cmd'))!.proxy),
        const ProxySetting(kind: ProxyKind.command, command: changed));
    expect(LocalProgramTrust(prefs).agreed(proxyCommandTrustKey('h-cmd'), ProxyCommandLine.fingerprint(changed)), isTrue,
        reason: 'typed here: not asked about when it first runs here');
    await tester.pump(const Duration(seconds: 7));
    await finish(tester);
  });
}
