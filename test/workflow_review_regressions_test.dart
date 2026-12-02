import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zest_ssh_core/dartssh2.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/providers/monitor_poll_providers.dart';
import 'package:zestssh/services/port_forward_service.dart';
import 'package:zestssh/services/session_log_service.dart';
import 'package:zestssh/services/ssh_connection_factory.dart';
import 'package:zestssh/services/ssh_service.dart';

import 'providers/monitor_poll_test.dart' as monitor;

class _PendingForwardClient extends Fake implements SSHClient {
  final reply = Completer<SSHRemoteForward?>();

  @override
  Future<SSHRemoteForward?> forwardRemote({String? host, int? port, SSHRemoteConnectionFilter? filter}) =>
      reply.future;
}

class _Forward extends Fake implements SSHRemoteForward {
  bool closed = false;

  @override
  Stream<SSHForwardChannel> get connections => const Stream.empty();

  @override
  void close() => closed = true;
}

class _StatsClient extends Fake implements SSHClient {
  final entered = Completer<void>();
  Completer<void>? holdDisk;

  @override
  Future<void> ping() async {}

  @override
  Future<Uint8List> runCapped(String command, {required int maxBytes, required Duration timeout}) async {
    var reply = '';
    if (command == 'uname -s') reply = 'Darwin';
    if (command.startsWith('df -h /')) {
      if (!entered.isCompleted) entered.complete();
      if (holdDisk != null) await holdDisk!.future;
      reply = '55%';
    }
    return Uint8List.fromList(utf8.encode(reply));
  }
}

class _MonitoredService extends Fake implements SshService {
  @override
  final _StatsClient client = _StatsClient();

  bool disconnected = false;

  @override
  Future<void> disconnect() async => disconnected = true;
}

void main() {
  group('session logging', () {
    late Directory dir;
    Future<String> begin(String id) async => (await SessionLogService.start(
      id,
      label: 'web',
      target: id,
      directory: dir.path,
      timestamps: false,
      options: const SessionLogOptions(template: 'shared.log'),
    ))!;
    setUp(() async => dir = await Directory.systemTemp.createTemp('zest-log-review-'));
    tearDown(() async {
      await SessionLogService.endAll();
      for (final id in ['parallel-a', 'parallel-b', 'return-a', 'return-b', 'closing']) {
        SessionLogService.forget(id);
      }
      await dir.delete(recursive: true);
    });
    test('parallel starts write separate transcripts', () async {
      final paths = await Future.wait([begin('parallel-a'), begin('parallel-b')]);
      SessionLogService.append('parallel-a', 'alpha-only\n');
      SessionLogService.append('parallel-b', 'bravo-only\n');
      await SessionLogService.endAll();
      final alpha = await File(paths.first).readAsString();
      expect(alpha, contains('alpha-only'));
      expect(alpha, isNot(contains('bravo-only')));
      expect(paths.first, isNot(paths.last));
    });
    test('reconnect leaves another active transcript alone', () async {
      await begin('return-a');
      await SessionLogService.end('return-a');
      final active = await begin('return-b');
      final resumed = await begin('return-a');
      expect(resumed, isNot(active));
    });
    test('a session ending while its log opens leaves no writer', () async {
      final opening = begin('closing');
      await SessionLogService.end('closing');
      await opening;
      expect(SessionLogService.isLogging('closing'), isFalse);
    });
  });

  test('stop all also cancels a forward awaiting its acknowledgement', () async {
    final client = _PendingForwardClient();
    final service = PortForwardService(client);
    addTearDown(service.dispose);
    const rule = PortForward(
      id: 'pending',
      type: PortForwardType.remote,
      bindPort: 1234,
      remoteHost: 'localhost',
      remotePort: 2468,
    );
    final starting = service.startForward(rule);
    await service.stopAll();
    final handle = _Forward();
    client.reply.complete(handle);
    try {
      await starting;
    } on StateError {
      // Cancellation can also be reported back to the caller.
    }
    expect((service.isActive(rule.id), handle.closed), (false, true));
  });

  test('a forward acknowledged after service disposal releases the returned handle', () async {
    final client = _PendingForwardClient();
    final service = PortForwardService(client);
    const rule = PortForward(
      id: 'disposing',
      type: PortForwardType.remote,
      bindPort: 1234,
      remoteHost: 'localhost',
      remotePort: 2468,
    );
    final starting = service.startForward(rule);
    await service.dispose();
    final handle = _Forward();
    client.reply.complete(handle);
    try {
      await starting;
    } on StateError {
      // A disposed service may reject the start, but must release what came back.
    }
    expect((service.isActive(rule.id), handle.closed), (false, true));
  });

  testWidgets(
    'a monitored host whose address changes is dialled at its new address',
    (tester) => monitor.withMonitor(tester, (m) async {
      final old = _MonitoredService();
      m.sessions.answers['web'] = () => MonitorExecResult.ok(old);
      await m.hosts([monitor.host('web')]);
      await m.settle();
      expect(m.shown('web'), MonitorHostState.ok);
      final replacement = _MonitoredService();
      m.sessions.answers['web'] = () => MonitorExecResult.ok(replacement);
      await m.hosts([monitor.host('web', address: 'replacement.example.test')]);
      await m.settle();
      expect((m.dials('web'), old.disconnected), (2, true));
    }),
  );

  testWidgets(
    'removing a monitored host discards its outstanding sample',
    (tester) => monitor.withMonitor(tester, (m) async {
      final service = _MonitoredService();
      final gate = service.client.holdDisk = Completer<void>();
      m.sessions.answers['web'] = () => MonitorExecResult.ok(service);
      await m.hosts([monitor.host('web')]);
      await m.settle();
      expect(service.client.entered.isCompleted, isTrue);
      await m.hosts([]);
      await m.settle();
      expect(service.disconnected, isTrue);
      expect(m.shown('web'), isNull);
      gate.complete();
      await m.settle();
      expect(m.shown('web'), isNull);
    }),
  );

  test('history suggestions accept a supplementary Unicode character in the prefix', () async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    const prefix = 'echo \u{1F4E6}';
    await db.commandHistoryDao.record(command: '${prefix}x');
    expect(await db.commandHistoryDao.latestStartingWith(prefix), '${prefix}x');
  });
}
