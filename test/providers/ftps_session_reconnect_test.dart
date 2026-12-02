import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/widgets.dart' show Locale, ValueNotifier;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zest_native/ftps.dart';
import 'package:zestssh/core/theme/group_color.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/hosts/data/host_network_overrides_repository.dart';
import 'package:zestssh/features/hosts/models/host_network_override.dart';
import 'package:zestssh/features/networks/data/network_repository.dart';
import 'package:zestssh/features/networks/models/network.dart';
import 'package:zestssh/features/networks/models/network_trigger.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/l10n/l10n_global.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/network_providers.dart';
import 'package:zestssh/providers/purchase_providers.dart';
import 'package:zestssh/providers/security_providers.dart';
import 'package:zestssh/providers/settings_providers.dart' show scrollbackLinesProvider;
import 'package:zestssh/providers/terminal_providers.dart';
import 'package:zestssh/services/ftps/ftps_session.dart';
import 'package:zestssh/services/ssh_service.dart' show ShellService;

import '../services/ftps/fake_ftps_native.dart';

/// An FTPS session that connects again by itself (its file browser's next
/// action, or its keep-alive, after the connection dropped):
///
/// * a certificate it is asked about then is asked about for the session,
///   which is still open: Trust connects again. (Every question after the
///   first try had finished counted as one for a try that was over: the
///   dialog was shown, and the reconnect failed whatever the answer.)
/// * it dials the host's route on the network the device is on now, as a
///   session opened now would: a rule's other port is followed, and a host
///   set to skip here is not dialled. (It dialled the address and port of
///   the first try, whatever the rule said by then.)
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final en = lookupAppLocalizations(const Locale('en'));
  late AppDatabase tree;
  late ProviderContainer container;
  late FakeFtpsNative native;

  Future<void> start({required bool byAuthority, bool setUpFails = false}) async {
    FlutterSecureStorage.setMockInitialValues({
      'identity_password_id-ftp': 'demo-files-1',
      'identity_password_id-ftp-office': 'alex-files-2',
    });
    SharedPreferences.setMockInitialValues(const {});
    final prefs = await SharedPreferences.getInstance();
    L10nGlobal.update(en);
    native = FakeFtpsNative(byAuthority: byAuthority);
    ActiveSessionsNotifier.debugFtpsNative = native;
    tree = AppDatabase.forTesting(NativeDatabase.memory());
    container = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      isProProvider.overrideWith((ref) => _Pro(true)),
      isAppLockedProvider.overrideWith((ref) => _Lock()),
      manualNetworkOverrideProvider.overrideWith((ref) => ValueNotifier<String?>('n-office')),
      // A step after the shell is made and before it connects fails.
      if (setUpFails) scrollbackLinesProvider.overrideWith((ref) => throw StateError('the setting could not be read')),
    ]);
    container.read(databaseSessionProvider.notifier).seed(tree);
    for (final (id, user) in [('id-ftp', 'demo'), ('id-ftp-office', 'alex')]) {
      await tree.into(tree.identities).insert(IdentitiesCompanion.insert(
            id: id,
            label: '$user-files',
            username: user,
            authMethod: 'password',
            allowUnattended: const Value(true),
            createdAt: DateTime(2026, 11, 26),
          ));
    }
    await NetworkRepository(tree.networksDao).create(const Network(
      id: 'n-office',
      name: 'Office',
      color: GroupColor.blue,
      icon: LucideIcons.globe,
      triggers: [AlwaysTrigger()],
      isFallback: false,
    ));
    final at = DateTime(2026, 11, 26);
    await tree.into(tree.connections).insert(ConnectionsCompanion.insert(
          id: 'h-files',
          label: 'h-files',
          host: '192.168.10.30',
          port: const Value(21),
          identityId: const Value('id-ftp'),
          protocol: const Value('ftps'),
          createdAt: at,
          updatedAt: at,
        ));
  }

  tearDown(() async {
    ActiveSessionsNotifier.debugFtpsNative = null;
    ActiveSessionsNotifier.debugShellMade = null;
    container.dispose();
    await tree.close();
  });

  ActiveSessionsNotifier sessions() => container.read(activeSessionsProvider.notifier);
  SessionState? stateOf(String id) => container.read(activeSessionsProvider)[id];
  List<Map<String, Object?>> connects() => [for (final r in native.requests) if (r['op'] == 'connect') r];

  Future<void> until(bool Function() check, String what) async {
    final clock = Stopwatch()..start();
    while (!check()) {
      if (clock.elapsed > const Duration(seconds: 30)) fail('waited for $what');
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
  }

  /// Opens the host and waits until its session is connected; its FTPS shell.
  Future<(String, FtpsShellService)> open() async {
    final id = sessions().startSession((await tree.connectionsDao.getById('h-files'))!)!;
    await until(
        () =>
            stateOf(id)?.status == SessionStatus.connected ||
            stateOf(id)?.status == SessionStatus.error ||
            stateOf(id)?.status == SessionStatus.disconnected,
        'the session');
    expect(stateOf(id)?.status, SessionStatus.connected, reason: '${stateOf(id)?.errorMessage}');
    return (id, stateOf(id)!.session!.shell as FtpsShellService);
  }

  Future<void> rule({int? port, bool skip = false, String? identity}) =>
      HostNetworkOverridesRepository(tree.networksDao).create(HostNetworkOverride(
        id: 'o-h-files',
        hostId: 'h-files',
        networkId: 'n-office',
        port: port,
        identityKeyId: identity,
        skipHost: skip ? true : null,
      ));

  test('a certificate asked about as the session connects again: Trust connects again', () async {
    await start(byAuthority: false);
    // Every question about a certificate is answered Trust.
    final asked = <HostKeyVerification>[];
    container.listen<List<HostKeyVerification>>(hostKeyVerificationQueueProvider, (_, next) {
      for (final v in next) {
        if (asked.contains(v)) continue;
        asked.add(v);
        Future.microtask(() => container.read(hostKeyVerificationQueueProvider.notifier).resolve(v, true));
      }
    });
    final (id, shell) = await open();
    expect(asked, hasLength(1), reason: 'the first certificate was asked about');

    // The server's certificate was replaced while the connection was down.
    native.certificateSha = 'cd' * 32;
    final again = await shell.reconnect();
    expect(asked, hasLength(2), reason: 'the changed certificate was asked about');
    expect(asked.last.isChanged, isTrue);
    expect(again.certificate.sha256, 'cd' * 32);
    expect(identical(shell.client, again), isTrue);
    await sessions().endSession(id);
  });

  test('a question asked after the session was closed trusts nothing', () async {
    await start(byAuthority: false);
    final asked = <HostKeyVerification>[];
    container.listen<List<HostKeyVerification>>(hostKeyVerificationQueueProvider, (_, next) {
      for (final v in next) {
        if (!asked.contains(v)) asked.add(v);
      }
    });
    Future<void> answer() async {
      await until(() => container.read(hostKeyVerificationQueueProvider).isNotEmpty, 'the question');
      final v = container.read(hostKeyVerificationQueueProvider).first;
      container.read(hostKeyVerificationQueueProvider.notifier).resolve(v, true);
    }

    final opening = open();
    await answer();
    final (id, shell) = await opening;
    final trust = shell.trust as KnownHostsFtpsTrust;
    native.certificateSha = 'cd' * 32;
    // The question comes once the session has ended: Trust trusts nothing.
    await sessions().endSession(id);
    final question = trust.question(
        host: '192.168.10.30', port: 21, certificate: _cert('cd' * 32), previous: 'ab');
    await answer();
    await expectLater(question, throwsA(isA<ConnectionCancelledException>()));
  });

  test('connecting again follows the rule for this network as it is now: another port', () async {
    await start(byAuthority: true);
    final (id, shell) = await open();
    expect(connects().last['port'], 21);
    await rule(port: 2121);
    await shell.reconnect();
    expect(connects().last['host'], '192.168.10.30');
    expect(connects().last['port'], 2121);
    await sessions().endSession(id);
  });

  test('connecting again where the host is now set to skip on this network: nothing is dialled', () async {
    await start(byAuthority: true);
    final (id, shell) = await open();
    final before = connects().length;
    await rule(skip: true);
    await expectLater(shell.reconnect(), throwsA(anything));
    expect(connects().length, before, reason: 'nothing was dialled');
    await sessions().endSession(id);
  });

  test('connecting again where the rule now signs in with another key: not signed in with the first one', () async {
    await start(byAuthority: true);
    final (id, shell) = await open();
    final before = connects().length;
    await rule(identity: 'id-ftp-office');
    await expectLater(shell.reconnect(), throwsA(isA<FtpsException>()));
    expect(connects().length, before, reason: 'nothing was dialled with the password of the first key');
    await sessions().endSession(id);
  });

  test('a try that fails after its shell was made and before it connected closes that shell', () async {
    await start(byAuthority: true, setUpFails: true);
    final made = <ShellService>[];
    ActiveSessionsNotifier.debugShellMade = made.add;
    final id = sessions().startSession((await tree.connectionsDao.getById('h-files'))!)!;
    await until(() => stateOf(id) == null || stateOf(id)?.status == SessionStatus.error, 'the failure');
    expect(made, hasLength(1));
    // Closed, so it connects nowhere when asked (it stayed open, with nothing left to close it).
    await expectLater((made.single as FtpsShellService).reconnect(),
        throwsA(isA<FtpsException>().having((e) => e.kind, 'kind', FtpsErrorKind.closed)));
    expect(connects(), isEmpty);
  });
}

FtpsCertificate _cert(String sha) => FtpsCertificate.fromJson({'sha256': sha, 'byAuthority': false, 'der': '30820101'})!;

class _Pro extends StateNotifier<bool> implements ProStatusNotifier {
  _Pro(super.pro);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Lock extends StateNotifier<bool> implements AppLockNotifier {
  _Lock() : super(false);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
