import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zest_ssh_core/src/message/msg_userauth.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/hosts/host_tester.dart';
import 'package:zestssh/features/hosts/widgets/host_network_overrides_section.dart' show EffectiveTestConfig;
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/terminal_providers.dart' show TestTunnel;
import 'package:zestssh/services/device_keys/device_key_sign_in.dart';
import 'package:zestssh/services/device_keys/device_keys.dart';
import 'package:zestssh/services/known_hosts_service.dart';
import 'package:zestssh/services/ssh_service.dart';

import '../../../packages/zest_ssh_core/test/src/played_server.dart';
import '../../helpers/soft_device_keys.dart';

/// Test connection goes the way a session goes: through the host's Connect
/// via (a report: "the test buttons when you're editing and creating a new
/// host ignore the connect via option"). It dialled the host directly, so a
/// host reached only through its jump host failed its test, and one that
/// answers both ways was tested on the wrong way.
void main() {
  Future<(BuildContext, WidgetRef, AppDatabase)> screen(WidgetTester tester,
      {Map<String, Object> prefsValues = const {}}) async {
    SharedPreferences.setMockInitialValues(prefsValues);
    final prefs = await SharedPreferences.getInstance();
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    await tester.runAsync(() => db.into(db.connections).insert(ConnectionsCompanion.insert(
          id: 'bastion',
          label: 'bastion',
          host: 'bastion.example.com',
          port: const Value(22),
          createdAt: DateTime(2026, 11, 23),
          updatedAt: DateTime(2026, 11, 23),
        )));
    late BuildContext at;
    late WidgetRef widgetRef;
    await tester.pumpWidget(ProviderScope(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        databaseProvider.overrideWithValue(db),
        treeDatabaseProvider.overrideWithValue(db),
      ],
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('en'),
        home: Consumer(builder: (context, ref, _) {
          at = context;
          widgetRef = ref;
          return const SizedBox();
        }),
      ),
    ));
    return (at, widgetRef, db);
  }

  HostTester testerOf(BuildContext at, WidgetRef ref, Future<TestTunnel?> Function(EffectiveTestConfig) tunnel) =>
      HostTester(
        context: at,
        ref: ref,
        addressChosenHere: (_) async => false,
        wouldGoUnwatched: (db, {hostId, keyId}) async => false,
        requireCratesOpen: (db, {hostId, keyId}) async {},
        openTunnel: tunnel,
      );

  // A new host, not saved yet, behind the saved jump host "bastion".
  const cfg = EffectiveTestConfig(host: '10.50.0.20', port: 22, username: 'deploy', jumpChain: ['bastion']);

  /// The host's key, trusted on the way through bastion as a session keeps it.
  Future<PlayedHostKey> trustedThroughBastion(AppDatabase db) async {
    final key = PlayedHostKey.ed25519();
    await KnownHostsService(db.knownHostsDao).trustHost(
      '10.50.0.20',
      22,
      SSHHostKey(type: key.algorithm, bytes: key.blob),
      viaScope: 'bastion.example.com:22',
    );
    return key;
  }

  testWidgets('with Connect via, the test signs in through the jump host, never straight to the host, and the '
      "host's key is the one trusted on that way", (tester) async {
    final (at, ref, db) = await screen(tester);
    final key = (await tester.runAsync(() => trustedThroughBastion(db)))!;
    final server = PlayedServer(hostKey: key);
    var dialledDirectly = false;
    SshService.debugOpenSocket = (host, port, timeout) async {
      dialledDirectly = true;
      throw StateError('dialled $host directly');
    };
    addTearDown(() => SshService.debugOpenSocket = null);
    final asked = <EffectiveTestConfig>[];
    var closed = false;

    final result = await tester.runAsync(() async {
      final testing = testerOf(at, ref, (c) async {
        asked.add(c);
        return TestTunnel(socket: server.socket, viaScope: 'bastion.example.com:22', close: () => closed = true);
      }).fullConnection(cfg);
      await server.greet();
      await server.next(SSH_Message_Userauth_Request.messageId);
      server.send([SSH_Message_Userauth_Success().encode()]);
      return testing.timeout(const Duration(seconds: 20));
    });
    await tester.pump();

    expect(result!.success, isTrue, reason: result.message);
    expect(dialledDirectly, isFalse, reason: 'the test went around the jump host');
    expect(asked.single.jumpChain, ['bastion']);
    expect(find.byType(Dialog), findsNothing, reason: 'a key trusted through bastion was asked about as a new one');
    expect(result.message, isNot(contains('probed directly')), reason: result.message);
    expect(closed, isTrue, reason: "the jump host's connection was left open");
  });

  testWidgets('Reachability goes through the jump host too', (tester) async {
    final (at, ref, _) = await screen(tester);
    final server = PlayedServer(hostKey: PlayedHostKey.ed25519());
    var dialledDirectly = false;
    SshService.debugOpenSocket = (host, port, timeout) async {
      dialledDirectly = true;
      throw StateError('dialled $host directly');
    };
    addTearDown(() => SshService.debugOpenSocket = null);
    var closed = false;

    final result = await tester.runAsync(() => testerOf(at, ref, (c) async {
          return TestTunnel(socket: server.socket, viaScope: 'bastion.example.com:22', close: () => closed = true);
        }).reachability(cfg).timeout(const Duration(seconds: 20)));

    expect(result!.success, isTrue, reason: result.message);
    expect(dialledDirectly, isFalse);
    expect(closed, isTrue);
  });

  testWidgets('where a session would not go through it (Connect via needs Squeezed), the test goes directly and '
      'says so', (tester) async {
    final (at, ref, db) = await screen(tester);
    final key = PlayedHostKey.ed25519();
    await tester.runAsync(() => KnownHostsService(db.knownHostsDao)
        .trustHost('10.50.0.20', 22, SSHHostKey(type: key.algorithm, bytes: key.blob)));
    final server = PlayedServer(hostKey: key);
    SshService.debugOpenSocket = (host, port, timeout) async => server.socket;
    addTearDown(() => SshService.debugOpenSocket = null);

    final result = await tester.runAsync(() async {
      final testing = testerOf(at, ref, (c) async => null).fullConnection(cfg);
      await server.greet();
      await server.next(SSH_Message_Userauth_Request.messageId);
      server.send([SSH_Message_Userauth_Success().encode()]);
      return testing.timeout(const Duration(seconds: 20));
    });

    expect(result!.success, isTrue, reason: result.message);
    expect(result.message, contains('probed directly'), reason: result.message);
  });

  testWidgets('a key held by an SSH agent is offered through the agent, as a session offers it (the test had no '
      'such case and offered no key)', (tester) async {
    final (at, ref, db) = await screen(tester);
    final key = PlayedHostKey.ed25519();
    final agentKey = PlayedHostKey.ed25519();
    await tester.runAsync(() async {
      await KnownHostsService(db.knownHostsDao)
          .trustHost('10.50.0.20', 22, SSHHostKey(type: key.algorithm, bytes: key.blob));
      await db.into(db.identities).insert(IdentitiesCompanion.insert(
            id: 'id-agent',
            label: 'yubikey',
            username: 'deploy',
            authMethod: 'hardwareToken',
            publicKeyData: Value('ssh-ed25519 ${base64.encode(agentKey.blob)} yubikey'),
            // An agent that is not there: what matters is that it is asked.
            agentSocketPath: const Value(r'\\.\pipe\zestssh-test-no-such-agent'),
            createdAt: DateTime(2026, 11, 23),
          ));
    });
    final server = PlayedServer(hostKey: key);
    SshService.debugOpenSocket = (host, port, timeout) async => server.socket;
    addTearDown(() => SshService.debugOpenSocket = null);

    // Every sign-in request the test sends, until it gives up.
    final requests = <SSH_Message_Userauth_Request>[];
    await tester.runAsync(() async {
      final testing = testerOf(at, ref, (c) async => null).fullConnection(
          const EffectiveTestConfig(host: '10.50.0.20', port: 22, identityKeyId: 'id-agent'));
      unawaited(() async {
        try {
          await server.greet();
          while (true) {
            final r = SSH_Message_Userauth_Request.decode(await server.next(SSH_Message_Userauth_Request.messageId));
            requests.add(r);
            // Not taken: the test goes on to what it offers next.
            server.send([SSH_Message_Userauth_Failure(methodsLeft: ['publickey'], partialSuccess: false).encode()]);
          }
        } catch (_) {/* the test hung up */}
      }());
      return testing.timeout(const Duration(seconds: 20));
    });

    final offered = [for (final r in requests) if (r.methodName == 'publickey') r.publicKey];
    expect(offered, isNotEmpty, reason: 'no key was offered: ${[for (final r in requests) r.methodName]}');
    expect(offered.first, agentKey.blob, reason: "the agent's key, named by its public key");
  });

  testWidgets("a key in this device's secure chip (5.3) is offered and signs after the person approves, as a "
      'session signs with it', (tester) async {
    final (at, ref, db) = await screen(tester);
    final key = PlayedHostKey.ed25519();
    final chip = SoftDeviceKeys();
    debugDeviceKeyPlatform = chip;
    addTearDown(() => debugDeviceKeyPlatform = null);
    late String line;
    await tester.runAsync(() async {
      line = deviceKeyPublicLine((await chip.create('id-phone')).publicPoint, 'Phone key');
      await KnownHostsService(db.knownHostsDao)
          .trustHost('10.50.0.20', 22, SSHHostKey(type: key.algorithm, bytes: key.blob));
      await db.into(db.identities).insert(IdentitiesCompanion.insert(
            id: 'id-phone',
            label: 'Phone key',
            username: 'deploy',
            authMethod: 'deviceKey',
            publicKeyData: Value(line),
            createdAt: DateTime(2026, 12, 5),
          ));
    });
    final server = PlayedServer(hostKey: key);
    SshService.debugOpenSocket = (host, port, timeout) async => server.socket;
    addTearDown(() => SshService.debugOpenSocket = null);

    final requests = <SSH_Message_Userauth_Request>[];
    final result = await tester.runAsync(() async {
      final testing = testerOf(at, ref, (c) async => null).fullConnection(
          const EffectiveTestConfig(host: '10.50.0.20', port: 22, identityKeyId: 'id-phone'));
      unawaited(() async {
        try {
          await server.greet();
          while (true) {
            final r = SSH_Message_Userauth_Request.decode(await server.next(SSH_Message_Userauth_Request.messageId));
            requests.add(r);
            if (r.methodName == 'publickey' && r.signature == null) {
              server.takesKey(r);
            } else if (r.methodName == 'publickey') {
              server.send([SSH_Message_Userauth_Success().encode()]);
            } else {
              server.send([SSH_Message_Userauth_Failure(methodsLeft: ['publickey'], partialSuccess: false).encode()]);
            }
          }
        } catch (_) {/* the test hung up */}
      }());
      return testing.timeout(const Duration(seconds: 20));
    });

    final signed = [for (final r in requests) if (r.methodName == 'publickey' && r.signature != null) r];
    expect(signed, hasLength(1), reason: '${[for (final r in requests) r.methodName]}');
    expect(base64.encode(signed.single.publicKey!), line.split(' ')[1]);
    expect(chip.reasons, ['Sign in to 10.50.0.20 with Phone key']);
    expect(result!.success, isTrue, reason: result.message);
  });

  testWidgets("with no key chosen the test signs in as Settings' default user, as a session does (it said root "
      'whatever that was)', (tester) async {
    final (at, ref, db) = await screen(tester, prefsValues: {'default_username': 'ubuntu'});
    final key = PlayedHostKey.ed25519();
    await tester.runAsync(() => KnownHostsService(db.knownHostsDao)
        .trustHost('10.50.0.20', 22, SSHHostKey(type: key.algorithm, bytes: key.blob)));
    final server = PlayedServer(hostKey: key);
    SshService.debugOpenSocket = (host, port, timeout) async => server.socket;
    addTearDown(() => SshService.debugOpenSocket = null);

    final asked = <String>[];
    await tester.runAsync(() async {
      final testing = testerOf(at, ref, (c) async => null)
          .fullConnection(const EffectiveTestConfig(host: '10.50.0.20', port: 22));
      await server.greet();
      asked.add(SSH_Message_Userauth_Request.decode(await server.next(SSH_Message_Userauth_Request.messageId)).user);
      server.send([SSH_Message_Userauth_Success().encode()]);
      return testing.timeout(const Duration(seconds: 20));
    });
    expect(asked, ['ubuntu']);
  });

  testWidgets('a host with no Connect via opens no tunnel', (tester) async {
    final (at, ref, _) = await screen(tester);
    final server = PlayedServer(hostKey: PlayedHostKey.ed25519());
    SshService.debugOpenSocket = (host, port, timeout) async => server.socket;
    addTearDown(() => SshService.debugOpenSocket = null);
    var asked = false;

    final result = await tester.runAsync(() => testerOf(at, ref, (c) async {
          asked = true;
          return null;
        }).reachability(const EffectiveTestConfig(host: '10.50.0.20', port: 22)).timeout(const Duration(seconds: 20)));

    expect(result!.success, isTrue, reason: result.message);
    expect(asked, isFalse);
  });
}
