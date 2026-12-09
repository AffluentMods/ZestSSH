import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/widgets.dart' show Locale;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
// ignore: implementation_imports
import 'package:zest_ssh_core/src/hostkey/hostkey_ecdsa.dart' show SSHEcdsaPublicKey, SSHEcdsaSignature;
// ignore: implementation_imports
import 'package:zest_ssh_core/src/message/msg_userauth.dart';
// ignore: implementation_imports
import 'package:zest_ssh_core/src/ssh_message.dart' show SSHMessageWriter;
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/networks/engine/connection_resolver.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/l10n/l10n_global.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/network_providers.dart';
import 'package:zestssh/providers/purchase_providers.dart';
import 'package:zestssh/providers/security_providers.dart';
import 'package:zestssh/providers/settings_providers.dart';
import 'package:zestssh/providers/terminal_providers.dart';
import 'package:zestssh/services/device_keys/device_key_sign_in.dart';
import 'package:zestssh/services/device_keys/device_keys.dart';
import 'package:zestssh/services/known_hosts_service.dart';
import 'package:zestssh/services/ssh_service.dart' show SSHHostKey;
import 'package:zestssh/utils/error_translator.dart' show saidByApp;

import '../../packages/zest_ssh_core/test/src/played_listener.dart';
import '../../packages/zest_ssh_core/test/src/played_server.dart';
import '../helpers/soft_device_keys.dart';

/// A session that signs in with a key in this device's secure chip (5.3):
/// the host is offered the key's own ecdsa-sha2-nistp256 public key, and
/// gets a signature over the sign-in that checks against it, made once the
/// person approved a prompt naming the host. A cancel or a refusal ends the
/// sign-in with nothing else tried; a run with nobody there never signs with
/// it; a public key on file that cannot be read is said before anything is
/// dialled.
///
/// The device's chip is a software P-256 key (SoftDeviceKeys); the hosts are
/// played on the loopback address, their keys trusted.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final en = lookupAppLocalizations(const Locale('en'));
  late AppDatabase tree;
  late ProviderContainer container;
  late SoftDeviceKeys chip;
  late String publicLine;

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues(const {});
    final prefs = await SharedPreferences.getInstance();
    L10nGlobal.update(en);
    chip = SoftDeviceKeys();
    debugDeviceKeyPlatform = chip;
    addTearDown(() => debugDeviceKeyPlatform = null);
    publicLine = deviceKeyPublicLine((await chip.create('id-phone')).publicPoint, 'Phone key');
    tree = AppDatabase.forTesting(NativeDatabase.memory());
    container = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      isProProvider.overrideWith((ref) => _Pro()),
      isAppLockedProvider.overrideWith((ref) => _Lock()),
      connectionResolverProvider.overrideWithValue(_AsSaved()),
    ]);
    container.read(databaseSessionProvider.notifier).seed(tree);
    container.read(autoReconnectEnabledProvider.notifier).state = false;
  });

  tearDown(() async {
    container.dispose();
    await tree.close();
  });

  ActiveSessionsNotifier sessions() => container.read(activeSessionsProvider.notifier);
  SessionState? stateOf(String id) => container.read(activeSessionsProvider)[id];
  bool over(String id) =>
      stateOf(id) == null ||
      stateOf(id)?.status == SessionStatus.error ||
      stateOf(id)?.status == SessionStatus.disconnected;

  Future<void> until(bool Function() check, String what) async {
    final clock = Stopwatch()..start();
    while (!check()) {
      if (clock.elapsed > const Duration(seconds: 30)) fail('waited for $what');
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
  }

  Future<void> deviceKey({String? line, bool allowUnattended = false}) =>
      tree.into(tree.identities).insert(IdentitiesCompanion.insert(
            id: 'id-phone',
            label: 'Phone key',
            username: 'deploy',
            authMethod: 'deviceKey',
            keyType: const Value(kDeviceKeyType),
            publicKeyData: Value(line ?? publicLine),
            allowUnattended: Value(allowUnattended),
            createdAt: DateTime(2026, 12, 5),
          ));

  Future<({PlayedListener listener, PlayedHostKey shows})> playedHost() async {
    final listener = await PlayedListener.bind();
    addTearDown(listener.close);
    final shows = PlayedHostKey.ed25519();
    await KnownHostsService(tree.knownHostsDao)
        .trustHost(listener.host, listener.port, SSHHostKey(type: shows.algorithm, bytes: shows.blob));
    final at = DateTime(2026, 12, 5);
    await tree.into(tree.connections).insert(ConnectionsCompanion.insert(
          id: 'h-web',
          label: 'web-01',
          host: listener.host,
          port: Value(listener.port),
          identityId: const Value('id-phone'),
          createdAt: at,
          updatedAt: at,
        ));
    return (listener: listener, shows: shows);
  }

  Future<String> opened({bool unattended = false}) async =>
      sessions().startSession((await tree.connectionsDao.getById('h-web'))!, unattended: unattended);

  /// Plays the host's side of a sign-in that takes keys only: what it was
  /// asked, in order (`key?`, then `key!` with the signature checked against
  /// the key offered, or `password`), until the client is let in or gives up.
  Future<List<String>> playKeyOnly(PlayedServer server, String id) async {
    final seen = <String>[];
    final first = SSH_Message_Userauth_Request.decode(await server.next(SSH_Message_Userauth_Request.messageId));
    expect(first.methodName, 'none');
    Uint8List refusal() => SSH_Message_Userauth_Failure(methodsLeft: ['publickey', 'password']).encode();
    server.send([refusal()]);
    final clock = Stopwatch()..start();
    while (clock.elapsed < const Duration(seconds: 15) && !over(id)) {
      for (final payload in server.takeSent()) {
        if (payload[0] != SSH_Message_Userauth_Request.messageId) continue;
        final r = SSH_Message_Userauth_Request.decode(payload);
        if (r.methodName == 'publickey' && r.signature == null) {
          seen.add('key?');
          expect(r.publicKeyAlgorithm, 'ecdsa-sha2-nistp256');
          expect(base64.encode(r.publicKey!), publicLine.split(' ')[1], reason: 'the key on file');
          server.takesKey(r);
        } else if (r.methodName == 'publickey') {
          // RFC 4252 section 7: what the key signs.
          final signed = (SSHMessageWriter()
                ..writeString(server.sessionId)
                ..writeUint8(SSH_Message_Userauth_Request.messageId)
                ..writeUtf8(r.user)
                ..writeUtf8(r.serviceName)
                ..writeUtf8('publickey')
                ..writeBool(true)
                ..writeUtf8(r.publicKeyAlgorithm!)
                ..writeString(r.publicKey!))
              .takeBytes();
          final key = SSHEcdsaPublicKey.decode(r.publicKey!);
          final ok = key.verify(signed, SSHEcdsaSignature.decode(r.signature!));
          seen.add(ok ? 'key!' : 'key! (bad signature)');
          if (ok) {
            server.send([SSH_Message_Userauth_Success().encode()]);
            return seen;
          }
          server.send([refusal()]);
        } else {
          seen.add(r.methodName);
          server.send([refusal()]);
        }
      }
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    return seen;
  }

  test('signs in: the key on file is offered, and its signature, approved on the device, checks against it',
      () async {
    await deviceKey();
    final host = await playedHost();
    final id = await opened();
    final server = PlayedServer(line: await host.listener.line(), hostKey: host.shows);
    await server.greet();
    expect(await playKeyOnly(server, id), ['key?', 'key!'], reason: '${stateOf(id)?.connectionLog}');
    final channel = await server.confirmChannel();
    expect((await channel.nextRequest()).requestType, 'pty-req');
    server.send([channel.success]);
    expect((await channel.nextRequest()).requestType, 'shell');
    server.send([channel.success]);
    await until(() => stateOf(id)?.status == SessionStatus.connected || over(id), 'the session');
    expect(stateOf(id)?.status, SessionStatus.connected, reason: '${stateOf(id)?.errorMessage}');
    expect(chip.reasons, [en.deviceKeyPromptReason('web-01', 'Phone key')], reason: 'asked once, naming the host');
    await sessions().endSession(id);
  });

  test('cancelled on the device: the session ends as a cancel, with nothing else tried', () async {
    chip.refuse = const DeviceKeyFailure(DeviceKeyFailureKind.cancelled, 'user cancel');
    await deviceKey();
    final host = await playedHost();
    final id = await opened();
    final server = PlayedServer(line: await host.listener.line(), hostKey: host.shows);
    await server.greet();
    final seen = await playKeyOnly(server, id);
    await until(() => over(id), 'the end');
    expect(seen, isNot(contains('password')));
    expect(seen.where((s) => s.startsWith('key!')), isEmpty, reason: 'nothing was signed');
    expect(stateOf(id), isNull, reason: 'a cancel, not a failure: ${stateOf(id)?.errorMessage}');
  });

  test('a refusal (locked out) ends the sign-in, says why and that nothing else was tried', () async {
    chip.refuse = const DeviceKeyFailure(DeviceKeyFailureKind.lockedOut, 'lockout');
    await deviceKey();
    final host = await playedHost();
    final id = await opened();
    final server = PlayedServer(line: await host.listener.line(), hostKey: host.shows);
    await server.greet();
    final seen = await playKeyOnly(server, id);
    await until(() => over(id), 'the end');
    expect(seen, isNot(contains('password')));
    expect(stateOf(id)?.errorMessage, contains(saidByApp(en.fidoSignInEnded(en.deviceKeyFailLockedOut))));
  });

  test('a run with nobody there never signs with it, even allowed for unattended runs; nothing is dialled',
      () async {
    await deviceKey(allowUnattended: true);
    final host = await playedHost();
    final id = await opened(unattended: true);
    await until(() => over(id), 'the refusal');
    expect(stateOf(id)?.errorMessage, contains(en.deviceKeyUnattended('Phone key')));
    expect(chip.reasons, isEmpty);
    await expectLater(host.listener.line().timeout(const Duration(milliseconds: 400)), throwsA(isA<TimeoutException>()));
  });

  test('a public key on file that is missing or cannot be read is said before anything is dialled', () async {
    for (final line in ['', 'ecdsa-sha2-nistp256', 'ecdsa-sha2-nistp256 not*base64', 'ssh-ed25519 AAAA x']) {
      await (tree.delete(tree.identities)).go();
      await (tree.delete(tree.connections)).go();
      await deviceKey(line: line);
      final host = await playedHost();
      final id = await opened();
      await until(() => over(id), 'the refusal');
      expect(stateOf(id)?.errorMessage, contains(en.deviceKeyNotReadable('Phone key')), reason: line);
      await expectLater(
          host.listener.line().timeout(const Duration(milliseconds: 400)), throwsA(isA<TimeoutException>()),
          reason: line);
      await sessions().endSession(id);
    }
    expect(chip.reasons, isEmpty);
  });

  test('a public key line is read back to the point it was made from', () async {
    final point = (await chip.create('k')).publicPoint;
    expect(deviceKeyPointOf(deviceKeyPublicLine(point, 'my phone key')), point);
    expect(deviceKeyPublicLine(point, 'my phone key'), endsWith(' my-phone-key'));
    // An ed25519 key's blob, or a P-384 one, is not a device key's.
    final p384 = base64.encode((SSHMessageWriter()
          ..writeUtf8('ecdsa-sha2-nistp384')
          ..writeUtf8('nistp384')
          ..writeString(Uint8List(97)..[0] = 4))
        .takeBytes());
    expect(() => deviceKeyPointOf('ecdsa-sha2-nistp256 $p384'), throwsFormatException);
  });
}

class _Pro extends StateNotifier<bool> implements ProStatusNotifier {
  _Pro() : super(true);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Lock extends StateNotifier<bool> implements AppLockNotifier {
  _Lock() : super(false);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _AsSaved implements ConnectionResolver {
  @override
  Future<ResolvedConnection> resolve(String hostId) async => throw StateError('no networks here');

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
