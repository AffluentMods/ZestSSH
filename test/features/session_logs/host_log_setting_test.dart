import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:zestssh/features/session_logs/host_log_setting.dart';

void main() {
  final at = DateTime(2026, 11, 24, 9, 5, 7);

  String name(String template, {String host = '10.50.0.12', String label = 'web-01', String user = 'ops', String session = 'web-01'}) =>
      LogFileName.expand(template, LogNameValues(host: host, label: label, user: user, session: session), at);

  group('file name template', () {
    test('fills every placeholder', () {
      expect(name('{host}_{label}_{user}_{date}_{time}_{session}'),
          '10.50.0.12_web-01_ops_2026-11-24_09-05-07_web-01.log');
      expect(name(HostLogSetting.defaultTemplate), 'web-01_2026-11-24_09-05-07.log');
    });

    test('a label that climbs out of the folder stays a name in it', () {
      for (final label in ['../../x', '..\\..\\x', '/etc/passwd', 'C:\\Windows\\x', '..', '.', '...', '~/x', '\\\\server\\share']) {
        final n = name('{label}', label: label);
        expect(n, isNot(contains('/')), reason: label);
        expect(n, isNot(contains('\\')), reason: label);
        expect(n, isNot(contains('..')), reason: label);
        expect(n, isNot(contains(':')), reason: label);
        expect(n.startsWith('.'), isFalse, reason: label);
        expect(LogFileName.within(Directory.systemTemp.path, n), isNotNull, reason: label);
      }
      expect(name('{label}', label: '../../x'), '____x.log');
    });

    test('a template that names a folder or a drive is one name all the same', () {
      for (final t in ['../{label}', '..\\{label}', '/tmp/{label}', 'C:{label}', 'logs/{date}/{label}', '{label}/../../up']) {
        final n = name(t);
        expect(p.basename(n), n, reason: t);
        expect(n, isNot(contains('..')), reason: t);
        expect(LogFileName.within(Directory.systemTemp.path, n), isNotNull, reason: t);
      }
    });

    test('a host with slashes, colons and a port reads as one name', () {
      expect(name('{host}', host: 'fe80::1%eth0'), 'fe80__1%eth0.log');
      expect(name('{host}', host: 'web/01:2222'), 'web_01_2222.log');
      expect(name('{user}@{host}', user: 'r\x1boot', host: '192.168.10.4'), 'r_oot@192.168.10.4.log');
    });

    test('Windows device names become ordinary names', () {
      for (final label in ['CON', 'con', 'NUL', 'aux', 'COM1', 'lpt9', 'PRN', 'CON.txt', 'nul ']) {
        final n = name('{label}', label: label);
        expect(n.startsWith('_'), isTrue, reason: '$label gave $n');
      }
      expect(name('{label}', label: 'console'), 'console.log');
    });

    test('characters that turn the text around are taken out', () {
      expect(name('{label}', label: 'invoice\u202Egol.exe'), 'invoicegol.exe.log');
    });

    test('names are bounded, never empty, and end in .log once', () {
      expect(name('{label}', label: 'a' * 500).length, lessThanOrEqualTo(LogFileName.maxValue + 4));
      expect(name('{label}' * 10, label: 'b' * 60).length, lessThanOrEqualTo(LogFileName.maxName + 4));
      expect(name('{user}', user: ''), 'session.log');
      expect(name('{label}', label: ''), 'session.log');
      expect(name('{label}.log'), 'web-01.log');
      expect(name('{label}.LOG'), 'web-01.log');
      expect(name('{label}.txt'), 'web-01.txt.log');
    });

    test('a template with a problem falls back to the default name', () {
      expect(HostLogSetting.templateProblem(''), 'empty');
      expect(HostLogSetting.templateProblem('{nope}'), 'unknown');
      expect(HostLogSetting.templateProblem('a\nb'), 'control');
      expect(HostLogSetting.templateProblem('x' * 201), 'long');
      expect(HostLogSetting.templateProblem('{host}_{date}'), isNull);
      expect(name('{nope}'), 'web-01_2026-11-24_09-05-07.log');
    });
  });

  group('connect and disconnect texts', () {
    test('fill their placeholders, with a timestamp, and lose control characters', () {
      final text = LogFileName.fillText(
        'Connected to {label} ({host}) as {user} at {timestamp}\r\non {date} {time}\x07',
        const LogNameValues(host: '10.50.0.12', label: 'web\x1b[31m-01', user: 'ops', session: 's'),
        at,
      );
      expect(text, 'Connected to web[31m-01 (10.50.0.12) as ops at 2026-11-24 09:05:07\non 2026-11-24 09:05:07');
    });
  });

  group('the setting', () {
    test('round-trips, and keeps only what differs from the defaults', () {
      const s = HostLogSetting(
        mode: HostLogMode.on,
        template: '{host}_{date}',
        format: HostLogFormat.asReceived,
        daily: true,
        timestamps: true,
        onConnect: 'hello {host}',
        onDisconnect: 'bye',
      );
      expect(HostLogSetting.decode(s.encode()), s);
      expect(HostLogSetting.inherit.encode(), '{"v":1,"mode":"inherit"}');
      expect(HostLogSetting.decode('{"v":1,"mode":"off"}'), const HostLogSetting(mode: HostLogMode.off));
    });

    test('what this version cannot read is nothing', () {
      for (final bad in ['', 'x', '[]', '{"mode":"sometimes"}', '{"mode":"on","format":"pdf"}', '{"mode":"on","name":"{x}"}',
        '{"mode":"on","connect":5}', '{"mode":"on","connect":"${'x' * 2001}"}']) {
        expect(HostLogSetting.decode(bad), isNull, reason: bad);
      }
      expect(HostLogSetting.sanitize(42), isNull);
      expect(HostLogSetting.sanitize('{"mode":"on","daily":true}'), '{"v":1,"mode":"on","daily":true}');
    });

    test('toKeep: nothing while nothing was set, inherit once taken away', () {
      expect(HostLogSetting.toKeep(HostLogSetting.inherit, null), isNull);
      expect(HostLogSetting.toKeep(HostLogSetting.inherit, '{"v":1,"mode":"on"}'), HostLogSetting.inherit.encode());
      expect(HostLogSetting.toKeep(const HostLogSetting(mode: HostLogMode.off), null), '{"v":1,"mode":"off"}');
    });
  });

  group('which setting a session uses', () {
    const on = '{"v":1,"mode":"on","name":"{host}"}';
    const off = '{"v":1,"mode":"off"}';
    const inherit = '{"v":1,"mode":"inherit"}';

    EffectiveSessionLog of({String? host, String? group, bool app = false}) => resolveSessionLog(
        hostId: 'h1', hostSetting: host, groupId: 'g1', groupSetting: group, appWideOn: app, appWideTimestamps: true);

    test('a host beats its group, which beats the app-wide setting', () {
      expect(of(host: off, group: on, app: true).on, isFalse);
      expect(of(host: off, group: on, app: true).source, SessionLogSource.host);
      expect(of(host: on, group: off).scopeId, 'host:h1');
      expect(of(host: inherit, group: on).source, SessionLogSource.group);
      expect(of(host: inherit, group: on).scopeId, 'group:g1');
      expect(of(group: off, app: true).on, isFalse);
      expect(of(host: inherit, group: inherit, app: true).source, SessionLogSource.app);
      expect(of(app: true).on, isTrue);
      expect(of(app: true).setting.timestamps, isTrue);
      expect(of(app: true).setting.template, HostLogSetting.defaultTemplate);
      expect(of().on, isFalse);
    });

    test('a setting this version cannot read passes to the next', () {
      expect(of(host: '{"mode":"later"}', group: on).source, SessionLogSource.group);
    });

    test('a host with no group, or a quick connect, uses the app-wide setting', () {
      final r = resolveSessionLog(hostSetting: on, groupSetting: on, appWideOn: true, appWideTimestamps: false);
      expect(r.source, SessionLogSource.app);
    });
  });

  test('folders are a map by scope, and anything else reads as none', () {
    expect(SessionLogFolders.decode(SessionLogFolders.encode({'host:h1': 'D:\\logs'})), {'host:h1': 'D:\\logs'});
    expect(SessionLogFolders.decode('nope'), isEmpty);
    expect(SessionLogFolders.decode('{"host:h1":5,"group:g":""}'), isEmpty);
  });
}
