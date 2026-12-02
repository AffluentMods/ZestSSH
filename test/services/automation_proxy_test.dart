import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/widgets.dart' show Locale;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/hosts/proxy_setting.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/l10n/l10n_global.dart';
import 'package:zestssh/services/automation_service.dart';

/// A task on a host set to go through a proxy (5.0). In the app a task signs
/// in as a session does (the TaskSignIn automationServiceProvider gives it,
/// ActiveSessionsNotifier.openRunClient), through the host's proxy; that
/// sign-in is handed the host as saved. Without it the task dials the host's
/// saved address itself, which goes through no proxy: a host set to go
/// through one is refused there, and nothing is sent to it (it was dialled
/// directly, past the proxy).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final en = lookupAppLocalizations(const Locale('en'));
  late AppDatabase tree;

  setUp(() {
    L10nGlobal.update(en);
    FlutterSecureStorage.setMockInitialValues({});
    tree = AppDatabase.forTesting(NativeDatabase.memory());
  });

  tearDown(() => tree.close());

  /// A host at a listener on the loopback address, with [proxy] in its column.
  Future<ServerSocket> hostWith(String? proxy) async {
    final listener = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(listener.close);
    final at = DateTime(2026, 11, 26);
    await tree.into(tree.connections).insert(ConnectionsCompanion.insert(
          id: 'h1',
          label: 'behind-a-proxy',
          host: '127.0.0.1',
          port: Value(listener.port),
          proxy: Value(proxy),
          createdAt: at,
          updatedAt: at,
        ));
    return listener;
  }

  for (final (name, proxy) in [
    ('an HTTP proxy', const ProxySetting(kind: ProxyKind.http, host: 'proxy.example.com', port: 3128).encode()),
    ('a SOCKS5 proxy', const ProxySetting(kind: ProxyKind.socks5, host: 'proxy.example.com').encode()),
    ('a value that cannot be read', '{"type":"tunnel-of-a-later-version"}'),
  ]) {
    test('without the session sign-in, a host set to go through $name is refused, and never dialled directly',
        () async {
      final listener = await hostWith(proxy);
      var dialled = false;
      listener.listen((s) {
        dialled = true;
        s.destroy();
      });
      final tasks = AutomationService(tree, const FlutterSecureStorage());
      addTearDown(tasks.dispose);
      final result = await tasks.executeCommand(connectionId: 'h1', command: 'echo done');
      expect(result.success, isFalse);
      expect(result.error, contains('proxy'));
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(dialled, isFalse, reason: 'the host was dialled directly, past its proxy');
    });
  }

  test('the sign-in a task is given in the app gets the host with its proxy, as a session would', () async {
    final proxy = const ProxySetting(kind: ProxyKind.socks5, host: 'proxy.example.com').encode();
    await hostWith(proxy);
    String? given;
    final tasks = AutomationService(tree, const FlutterSecureStorage(), signIn: (c, {required unattended, onLog}) async {
      given = c.proxy;
      throw const SocketException('stopped here by the test');
    });
    addTearDown(tasks.dispose);
    final result = await tasks.executeCommand(connectionId: 'h1', command: 'echo done');
    expect(result.success, isFalse);
    expect(given, proxy);
  });

  test('a host with no proxy (none, or never set) is still dialled as before', () async {
    for (final value in [null, ProxySetting.none.encode()]) {
      await tree.delete(tree.connections).go();
      final listener = await hostWith(value);
      final dialled = Completer<void>();
      listener.listen((s) {
        if (!dialled.isCompleted) dialled.complete();
        s.destroy();
      });
      final tasks = AutomationService(tree, const FlutterSecureStorage());
      addTearDown(tasks.dispose);
      await tasks.executeCommand(connectionId: 'h1', command: 'echo done', timeout: const Duration(seconds: 5));
      await dialled.future.timeout(const Duration(seconds: 5));
    }
  });
}
