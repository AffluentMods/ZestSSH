import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/hosts/wake_through.dart';
import 'package:zestssh/features/notifications/models/app_notification.dart';
import 'package:zestssh/features/notifications/notification_center.dart';
import 'package:zestssh/features/orchards/rules/crate_offline.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/settings_providers.dart';
import 'package:zestssh/services/wol_remote_command.dart';
import 'package:zestssh/services/wol_service.dart';
import 'package:zestssh/ui/widgets/wake_host.dart';
import 'package:zestssh/utils/redactor.dart';

/// Wake through (5.5): a host's Wake-on-LAN packet sent by another saved SSH
/// host. The command is built only from checked values, and anything else
/// is refused before the other host is looked up or signed in to; the other
/// host must be an SSH host, not the host itself, and in no Crate closed on
/// this device; "sent through" is said only where its command ended with 0
/// and said which program sent the packet. With none chosen, the packet goes
/// from this device as before.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final l10n = lookupAppLocalizations(const Locale('en'));
  final section = l10n.connectionWakeOnLan;

  late AppDatabase db;
  setUp(() => db = AppDatabase.forTesting(NativeDatabase.memory()));
  tearDown(() async {
    Redactor.instance.enabled = false;
    await db.close();
  });

  /// A saved host as the database gives it.
  Future<Connection> saved(
    String id, {
    String label = 'gaming-pc',
    String protocol = 'rdp',
    String? mac = 'aa-bb-cc-0d-0e-0f',
    String? broadcast,
    int? port,
    String? via,
  }) async {
    final now = DateTime(2026, 12, 16);
    await db.into(db.connections).insert(ConnectionsCompanion.insert(
          id: id,
          label: label,
          host: id == 'pi' ? '192.168.10.2' : '192.168.10.40',
          protocol: Value(protocol),
          createdAt: now,
          updatedAt: now,
          wolMacAddress: Value(mac),
          wolBroadcastAddress: Value(broadcast),
          wolPort: Value(port),
          wolViaHostId: Value(via),
        ));
    return (db.select(db.connections)..where((c) => c.id.equals(id))).getSingle();
  }

  /// What was sent from this device: (address to wake, where to, port).
  late List<(String, String, int)> sentHere;

  /// What was run on another host: (its id, the command).
  late List<(String, String)> ranThrough;

  /// Which hosts were looked up as the one to send through.
  late List<String> lookedUp;

  Future<ProviderContainer> wake(
    WidgetTester tester,
    Connection connection, {
    FutureOr<WakeThroughRun> Function(Connection via, String command)? runner,
    Future<CrateClosedOffline?> Function(String hostId)? closed,
  }) async {
    sentHere = [];
    ranThrough = [];
    lookedUp = [];
    final container = ProviderContainer(overrides: [
      recordingModeProvider.overrideWith((ref) => false),
      wolSenderProvider.overrideWithValue(({required macAddress, required broadcastAddress, required port}) async {
        sentHere.add((macAddress, broadcastAddress, port));
        return const WolResult.sent(1);
      }),
      hostClosedProvider.overrideWithValue(closed ?? (_) async => null),
      wolViaHostProvider.overrideWithValue((id) async {
        lookedUp.add(id);
        return (db.select(db.connections)..where((c) => c.id.equals(id))).getSingleOrNull();
      }),
      wakeThroughRunnerProvider.overrideWithValue((via, command) async {
        ranThrough.add((via.id, command));
        return (runner ?? (_, _) => const WakeThroughRun(exitCode: 0, output: 'zestssh-wol:wakeonlan\n'))(via, command);
      }),
    ]);
    addTearDown(container.dispose);
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('en'),
        home: Scaffold(
          body: Consumer(
            builder: (context, ref, _) => Center(
              child: TextButton(onPressed: () => wakeHost(context, ref, connection), child: const Text('wake')),
            ),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('wake'));
    await tester.pumpAndSettle();
    return container;
  }

  List<AppNotification> notices(ProviderContainer c) => c.read(notificationCenterProvider).history;
  String said(AppNotification n) => [n.title, if (n.body != null) n.body].join(' ');

  Future<Connection> withPi(WidgetTester tester, {String piProtocol = 'ssh', String? mac = 'aa-bb-cc-0d-0e-0f', String? broadcast, int? port}) async =>
      (await tester.runAsync(() async {
        await saved('pi', label: 'pi-gateway', protocol: piProtocol, mac: null);
        return saved('pc', mac: mac, broadcast: broadcast, port: port, via: 'pi');
      }))!;

  testWidgets('with no host chosen, the packet goes from this device as before', (tester) async {
    for (final via in [null, '', '   ']) {
      await tester.runAsync(() => db.delete(db.connections).go());
      final pc = (await tester.runAsync(() => saved('pc', broadcast: '192.168.10.255', port: 7, via: via)))!;
      final c = await wake(tester, pc);
      expect(sentHere, [('aa-bb-cc-0d-0e-0f', '192.168.10.255', 7)], reason: '$via');
      expect(ranThrough, isEmpty);
      expect(lookedUp, isEmpty);
      expect(said(notices(c).single), l10n.homeWolSent('gaming-pc'));
      await tester.pump(const Duration(minutes: 1));
    }
  });

  testWidgets('through the chosen host: its one command, and "sent through" where it ended with 0', (tester) async {
    final pc = await withPi(tester, broadcast: '192.168.10.255', port: 7);
    final c = await wake(tester, pc);
    expect(sentHere, isEmpty, reason: 'nothing goes from this device');
    expect(lookedUp, ['pi']);
    expect(ranThrough, hasLength(1));
    expect(ranThrough.single.$1, 'pi');
    expect(ranThrough.single.$2,
        WolRemoteCommand.build(macAddress: 'AA:BB:CC:0D:0E:0F', address: '192.168.10.255', port: 7).command);
    expect(ranThrough.single.$2, contains('wakeonlan -i 192.168.10.255 -p 7 AA:BB:CC:0D:0E:0F '));
    final notice = notices(c).single;
    expect(said(notice), l10n.wolThroughSent('pi-gateway', 'gaming-pc'));
    expect(said(notice), 'Wake on LAN packet sent through pi-gateway to gaming-pc');
    expect(notice.severity, NotificationSeverity.success);
    await tester.pump(const Duration(minutes: 1));
  });

  testWidgets('no address saved: every machine on the network, on port 9', (tester) async {
    final pc = await withPi(tester, broadcast: '  ');
    await wake(tester, pc);
    expect(ranThrough.single.$2, contains('wakeonlan -i 255.255.255.255 -p 9 AA:BB:CC:0D:0E:0F '));
    await tester.pump(const Duration(minutes: 1));
  });

  testWidgets('a command that ended with another status is not sent, and says it with Copy details', (tester) async {
    final pc = await withPi(tester);
    final c = await wake(tester, pc,
        runner: (_, _) => const WakeThroughRun(exitCode: 1, output: '', errors: 'socket: Network is unreachable'));
    expect(ranThrough, hasLength(1));
    final notice = notices(c).single;
    expect(said(notice), l10n.wolThroughFailed('pi-gateway', '1'));
    expect(notice.severity, NotificationSeverity.error);
    expect(notice.details, contains('Network is unreachable'));
    expect(notice.details, contains('Exit status: 1'));
  });

  testWidgets('0 that says nothing sent is not sent: the host ran something else', (tester) async {
    final pc = await withPi(tester);
    final c = await wake(tester, pc, runner: (_, _) => const WakeThroughRun(exitCode: 0, output: 'restricted'));
    expect(said(notices(c).single), l10n.wolThroughNotRun('pi-gateway'));
    expect(notices(c).single.severity, NotificationSeverity.error);
  });

  testWidgets('none of the programs on the host: which to install', (tester) async {
    final pc = await withPi(tester);
    final c = await wake(tester, pc,
        runner: (_, _) => const WakeThroughRun(exitCode: WolRemoteCommand.noToolExit, output: 'zestssh-wol:none\n'));
    final words = said(notices(c).single);
    expect(words, l10n.wolThroughNoTool('pi-gateway'));
    expect(words, allOf(contains('wakeonlan'), contains('python3')));
    expect(notices(c).single.severity, NotificationSeverity.error);
  });

  testWidgets('a sign-in that failed is said, with what stopped it to copy', (tester) async {
    final pc = await withPi(tester);
    final c = await wake(tester, pc, runner: (_, _) => throw const SocketException('Connection refused'));
    final notice = notices(c).single;
    expect(said(notice), startsWith('Not sent: ZestSSH could not sign in to pi-gateway or run the command there.'));
    expect(notice.severity, NotificationSeverity.error);
    expect(notice.details, contains('Connection refused'));
  });

  testWidgets('a command that did not end in time is said as that', (tester) async {
    final pc = await withPi(tester);
    final c = await wake(tester, pc, runner: (_, _) => throw TimeoutException('late'));
    expect(said(notices(c).single), l10n.wolThroughCouldNotRun('pi-gateway', l10n.wolThroughTookTooLong(30)));
  });

  group('refused before anything connects', () {
    testWidgets('an injection in the MAC address', (tester) async {
      for (final mac in [r'aabbccddeeff$(reboot)', 'aa:bb:cc:dd:ee:ff; reboot', 'aabbccddeeff`id`']) {
        await tester.runAsync(() => db.delete(db.connections).go());
        final pc = await withPi(tester, mac: mac);
        final c = await wake(tester, pc);
        expect(lookedUp, isEmpty, reason: mac);
        expect(ranThrough, isEmpty, reason: mac);
        expect(sentHere, isEmpty, reason: mac);
        expect(said(notices(c).single), l10n.wolNotSentBadMac('gaming-pc', section), reason: mac);
        await tester.pump(const Duration(minutes: 1));
      }
    });

    testWidgets('an injection in where to send to, and a name, which is never passed on', (tester) async {
      for (final address in ['192.168.10.255; reboot', r'$(id)', 'wake.example.com', 'gaming-pc.local', '::1']) {
        await tester.runAsync(() => db.delete(db.connections).go());
        final pc = await withPi(tester, broadcast: address);
        final c = await wake(tester, pc);
        expect(lookedUp, isEmpty, reason: address);
        expect(ranThrough, isEmpty, reason: address);
        expect(sentHere, isEmpty, reason: address);
        // (A long title is broken with an ellipsis where it is shown.)
        expect(said(notices(c).single).replaceAll('…', ''), l10n.wolThroughNotIpv4(address, section),
            reason: address);
        await tester.pump(const Duration(minutes: 1));
      }
    });

    testWidgets('a port that is not one', (tester) async {
      final pc = await withPi(tester, port: 70000);
      final c = await wake(tester, pc);
      expect(lookedUp, isEmpty);
      expect(ranThrough, isEmpty);
      expect(said(notices(c).single), l10n.wolNotSentBadPort('gaming-pc', '70000'));
    });

    testWidgets('a host to send through that is not an SSH host: Telnet, SFTP only, a remote screen, Mosh',
        (tester) async {
      for (final protocol in ['telnet', 'sftp', 'rdp', 'vnc', 'mosh', 'serial', 'localShell']) {
        await tester.runAsync(() => db.delete(db.connections).go());
        final pc = await withPi(tester, piProtocol: protocol);
        final c = await wake(tester, pc);
        expect(ranThrough, isEmpty, reason: protocol);
        expect(sentHere, isEmpty, reason: protocol);
        expect(said(notices(c).single), l10n.wolThroughViaNotSsh('pi-gateway', section), reason: protocol);
        await tester.pump(const Duration(minutes: 1));
      }
    });

    testWidgets('a host to send through that is no longer saved', (tester) async {
      final pc = (await tester.runAsync(() => saved('pc', via: 'gone')))!;
      final c = await wake(tester, pc);
      expect(lookedUp, ['gone']);
      expect(ranThrough, isEmpty);
      expect(sentHere, isEmpty, reason: 'not sent from here behind the person\'s back');
      expect(said(notices(c).single), l10n.wolThroughViaGone('gaming-pc', section));
    });

    testWidgets('the host itself', (tester) async {
      final pc = (await tester.runAsync(() => saved('pc', protocol: 'ssh', via: 'pc')))!;
      final c = await wake(tester, pc);
      expect(ranThrough, isEmpty);
      expect(said(notices(c).single), l10n.wolThroughViaIsSelf('gaming-pc', section));
    });

    testWidgets('a host to send through whose Crate is closed on this device', (tester) async {
      final pc = await withPi(tester);
      final asked = <String>[];
      final c = await wake(tester, pc, closed: (id) async {
        asked.add(id);
        return id == 'pi'
            ? const CrateClosedOffline(crateId: 'crate-1', hours: 24, message: 'Home lab is closed on this device.')
            : null;
      });
      expect(asked, ['pc', 'pi']);
      expect(ranThrough, isEmpty, reason: 'nothing a closed Crate holds is used');
      expect(sentHere, isEmpty);
      expect(said(notices(c).single), 'Home lab is closed on this device.');
      expect(notices(c).single.severity, NotificationSeverity.warning);
      await tester.pump(const Duration(minutes: 1));
    });

    testWidgets('a host to wake whose own Crate is closed: the other host is not even looked up', (tester) async {
      final pc = await withPi(tester);
      final c = await wake(tester, pc, closed: (id) async => id == 'pc'
          ? const CrateClosedOffline(crateId: 'crate-1', hours: 24, message: 'Home lab is closed on this device.')
          : null);
      expect(lookedUp, isEmpty);
      expect(ranThrough, isEmpty);
      expect(said(notices(c).single), 'Home lab is closed on this device.');
      await tester.pump(const Duration(minutes: 1));
    });
  });

  testWidgets('while recording, neither host is named', (tester) async {
    final pc = await withPi(tester);
    Redactor.instance.enabled = true;
    final c = await wake(tester, pc);
    expect(said(notices(c).single), isNot(contains('gaming-pc')));
    expect(said(notices(c).single), isNot(contains('pi-gateway')));
    await tester.pump(const Duration(minutes: 1));
  });

  test('every language has its own words for each, with the hosts and the section in them', () {
    final seen = <String>{};
    for (final locale in AppLocalizations.supportedLocales) {
      final w = lookupAppLocalizations(locale);
      final s = w.connectionWakeOnLan;
      final each = [
        w.wolThroughSent('VIA', 'HOST'),
        w.wolThroughNotIpv4('ADDRESS', s),
        w.wolThroughViaGone('HOST', s),
        w.wolThroughViaNotSsh('VIA', s),
        w.wolThroughViaIsSelf('HOST', s),
        w.wolThroughCouldNotRun('VIA', 'REASON'),
        w.wolThroughNoTool('VIA'),
        w.wolThroughNotRun('VIA'),
        w.wolThroughFailed('VIA', 'CODE'),
      ];
      expect(each[0], allOf(contains('VIA'), contains('HOST')), reason: '$locale');
      expect(each[1], allOf(contains('ADDRESS'), contains(s), contains('255.255.255.255')), reason: '$locale');
      expect(each[2], allOf(contains('HOST'), contains(s)), reason: '$locale');
      expect(each[3], allOf(contains('VIA'), contains(s), contains('SSH')), reason: '$locale');
      expect(each[4], allOf(contains('HOST'), contains(s)), reason: '$locale');
      expect(each[5], allOf(contains('VIA'), contains('REASON')), reason: '$locale');
      expect(each[6], allOf(contains('VIA'), contains('wakeonlan'), contains('python3')), reason: '$locale');
      expect(each[7], contains('VIA'), reason: '$locale');
      expect(each[8], allOf(contains('VIA'), contains('CODE')), reason: '$locale');
      expect(w.wolThroughTookTooLong(30), contains('30'), reason: '$locale');
      seen.addAll(each);
    }
    expect(seen, hasLength(AppLocalizations.supportedLocales.length * 9), reason: 'each language has its own');
  });
}
