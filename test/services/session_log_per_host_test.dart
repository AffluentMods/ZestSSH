import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:zestssh/features/session_logs/host_log_setting.dart';
import 'package:zestssh/services/session_log_service.dart';

/// Session logs as a host's or a group's own setting writes them (5.0): file
/// names from a template, raw logs, a new file each day, pause and resume,
/// and a text on connect and disconnect.
void main() {
  late Directory tmp;
  late DateTime now;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('zestssh_host_log_');
    now = DateTime(2026, 11, 24, 23, 59, 50);
    SessionLogService.clock = () => now;
  });

  tearDown(() async {
    await SessionLogService.endAll();
    for (final id in ['a', 'b', 'c', 'd', 'e', 'f', 'g', 'h', 'i']) {
      SessionLogService.forget(id);
    }
    SessionLogService.clock = DateTime.now;
    SessionLogService.onError = null;
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  const values = LogNameValues(host: '10.50.0.12', label: 'web-01', user: 'ops', session: 'web-01');

  Future<String> start(String id, SessionLogOptions options, {bool timestamps = false}) async {
    final path = await SessionLogService.start(id,
        label: 'web-01', target: 'ops@10.50.0.12:22', directory: tmp.path, timestamps: timestamps, options: options);
    expect(path, isNotNull);
    return path!;
  }

  List<String> files() => (tmp.listSync().whereType<File>().map((f) => p.basename(f.path)).toList()..sort());

  test('the file is named by its template, in the chosen folder', () async {
    final path = await start('a', const SessionLogOptions(template: '{user}@{host}_{date}', values: values));
    expect(p.basename(path), 'ops@10.50.0.12_2026-11-24.log');
    expect(p.dirname(path), tmp.path);
    await SessionLogService.end('a');
  });

  test('a label that names another folder still writes in the chosen one', () async {
    final path = await start(
        'a', const SessionLogOptions(template: '{label}', values: LogNameValues(label: '../../../escaped')));
    expect(p.dirname(path), tmp.path);
    expect(p.basename(path), '______escaped.log');
    await SessionLogService.end('a');
    expect(File(p.join(tmp.parent.path, 'escaped.log')).existsSync(), isFalse);
  });

  test('two sessions that would share a name each get a file of their own', () async {
    const options = SessionLogOptions(template: '{host}', values: values);
    final one = await start('a', options);
    final two = await start('b', options);
    expect(p.basename(one), '10.50.0.12.log');
    expect(p.basename(two), '10.50.0.12 (2).log');
    SessionLogService.append('a', 'from a\n');
    SessionLogService.append('b', 'from b\n');
    await SessionLogService.end('a');
    await SessionLogService.end('b');
    expect(File(one).readAsStringSync(), isNot(contains('from b')));
    expect(File(two).readAsStringSync(), isNot(contains('from a')));
  });

  test('a plain log keeps the text as shown, a raw log the bytes as they came', () async {
    final plain = await start('a', const SessionLogOptions(values: values));
    final raw = await start('b', const SessionLogOptions(template: '{host}_raw', values: values, raw: true));
    const output = '\x1b[31mred\x1b[0m\r\n';
    final bytes = utf8.encode(output);
    for (final id in ['a', 'b']) {
      SessionLogService.append(id, output);
      SessionLogService.appendBytes(id, bytes);
    }
    await SessionLogService.end('a');
    await SessionLogService.end('b');
    final p1 = File(plain).readAsStringSync();
    expect('red'.allMatches(p1).length, 1, reason: 'a plain log takes the text, not the bytes as well');
    expect(p1, isNot(contains('\x1b')));
    final r = File(raw).readAsBytesSync();
    final rText = utf8.decode(r);
    expect(rText, contains(output), reason: 'escape codes and the carriage return kept');
    expect('red'.allMatches(rText).length, 1, reason: 'a raw log takes the bytes, not the text as well');
    expect(rText, startsWith('=== ZestSSH session log ===\n'));
  });

  test('a raw log keeps bytes that are not text', () async {
    final raw = await start('a', const SessionLogOptions(template: '{host}', values: values, raw: true));
    SessionLogService.appendBytes('a', [0x00, 0xff, 0xfe, 0x1b, 0x5b, 0x48]);
    await SessionLogService.end('a');
    final r = File(raw).readAsBytesSync();
    var found = false;
    for (var i = 0; i + 5 < r.length; i++) {
      if (r[i] == 0x00 && r[i + 1] == 0xff && r[i + 2] == 0xfe && r[i + 3] == 0x1b) found = true;
    }
    expect(found, isTrue);
  });

  test('a daily log goes on in a new file once midnight has passed, naming each other', () async {
    final first = await start('a', const SessionLogOptions(template: '{label}_{date}', values: values, daily: true));
    SessionLogService.append('a', 'before midnight\n');
    now = DateTime(2026, 11, 25, 0, 0, 5);
    SessionLogService.append('a', 'after midnight\n');
    SessionLogService.append('a', 'and more\n');
    final second = SessionLogService.pathOf('a')!;
    await SessionLogService.end('a');

    expect(p.basename(first), 'web-01_2026-11-24.log');
    expect(p.basename(second), 'web-01_2026-11-25.log');
    final a = File(first).readAsStringSync();
    final b = File(second).readAsStringSync();
    expect(a, contains('before midnight\n'));
    expect(a, isNot(contains('after midnight')));
    expect(a, contains('=== Continued in: web-01_2026-11-25.log ==='));
    expect(a, isNot(contains('Session ended')));
    expect(b, startsWith('=== ZestSSH session log ===\n'));
    expect(b, contains('Continued from: web-01_2026-11-24.log'));
    expect(b.indexOf('Continued from'), lessThan(b.indexOf('after midnight')));
    expect(b, contains('after midnight\nand more\n'));
    expect(b, contains('=== Session ended: 2026-11-25 00:00:05 ==='));
  });

  test('a daily log whose name has no date gets one at midnight', () async {
    final first = await start('a', const SessionLogOptions(template: '{host}', values: values, daily: true));
    now = DateTime(2026, 11, 25, 0, 1);
    SessionLogService.append('a', 'x\n');
    final second = SessionLogService.pathOf('a')!;
    await SessionLogService.end('a');
    expect(p.basename(first), '10.50.0.12.log');
    expect(p.basename(second), '10.50.0.12_2026-11-25.log');
  });

  test('a log that is not daily stays in one file across midnight', () async {
    final path = await start('a', const SessionLogOptions(template: '{host}', values: values));
    now = DateTime(2026, 11, 25, 0, 1);
    SessionLogService.append('a', 'x\n');
    expect(SessionLogService.pathOf('a'), path);
    await SessionLogService.end('a');
    expect(files(), ['10.50.0.12.log']);
  });

  test('a daily log connecting again on another day starts a new file; on the same day it goes on', () async {
    const options = SessionLogOptions(template: '{label}_{date}', values: values, daily: true);
    final first = await start('a', options);
    await SessionLogService.end('a');
    expect(await start('a', options), first, reason: 'the same day');
    await SessionLogService.end('a');
    now = DateTime(2026, 11, 25, 8);
    final next = await start('a', options);
    expect(p.basename(next), 'web-01_2026-11-25.log');
    await SessionLogService.end('a');
  });

  test('a rotation with output in flight loses nothing', () async {
    await start('a', const SessionLogOptions(template: '{date}', values: values, daily: true));
    final line = '${'x' * 79}\n';
    SessionLogService.append('a', line * 300);
    now = DateTime(2026, 11, 25, 0, 0, 1);
    SessionLogService.append('a', line * 300);
    SessionLogService.append('a', 'last\n');
    await SessionLogService.end('a');
    final a = File(p.join(tmp.path, '2026-11-24.log')).readAsStringSync();
    final b = File(p.join(tmp.path, '2026-11-25.log')).readAsStringSync();
    expect('x'.allMatches(a).length, 79 * 300);
    expect('x'.allMatches(b).length, 79 * 300);
    expect(b, contains('last\n'));
  });

  // The end of a flush that was on its way as the date changed took the
  // rotation's mark away, so the next flush wrote to the old file while the
  // rotation still had it, and the log stopped for good (found in a review).
  test('a rotation while a flush is on its way, with output going on, keeps the log going', () async {
    final errors = <String>[];
    SessionLogService.onError = (_, message) => errors.add(message);
    await start('a', const SessionLogOptions(template: '{date}', values: values, daily: true));
    final line = '${'x' * 79}\n';
    SessionLogService.append('a', line * 300);
    now = DateTime(2026, 11, 25, 0, 0, 1);
    SessionLogService.append('a', line * 300);
    await Future<void>.delayed(const Duration(milliseconds: 300));
    SessionLogService.append('a', line * 300);
    await Future<void>.delayed(const Duration(milliseconds: 300));
    SessionLogService.append('a', 'last\n');
    expect(errors, isEmpty);
    expect(SessionLogService.pathOf('a'), p.join(tmp.path, '2026-11-25.log'), reason: 'still logging');
    await SessionLogService.end('a');
    final a = File(p.join(tmp.path, '2026-11-24.log')).readAsStringSync();
    final b = File(p.join(tmp.path, '2026-11-25.log')).readAsStringSync();
    expect('x'.allMatches(a).length, 79 * 300);
    expect('x'.allMatches(b).length, 79 * 600);
    expect(b, contains('last\n'));
  });

  test('pause stops the output, resume starts it again, each said in the log', () async {
    final path = await start('a', const SessionLogOptions(values: values));
    expect(SessionLogService.status.value['a'], SessionLogStatus.writing);
    SessionLogService.append('a', 'one\n');
    expect(SessionLogService.pause('a'), isTrue);
    expect(SessionLogService.isPaused('a'), isTrue);
    expect(SessionLogService.status.value['a'], SessionLogStatus.paused);
    expect(SessionLogService.pause('a'), isFalse);
    SessionLogService.append('a', 'secret while paused\n');
    SessionLogService.appendPane('a', '%1', 'pane while paused\n');
    expect(SessionLogService.resume('a'), isTrue);
    SessionLogService.append('a', 'two\n');
    await SessionLogService.end('a');
    expect(SessionLogService.status.value.containsKey('a'), isFalse);
    final text = File(path).readAsStringSync();
    expect(text, contains('one\n'));
    expect(text, isNot(contains('while paused')));
    expect(text, contains('=== Paused: 2026-11-24 23:59:50 ==='));
    expect(text, contains('=== Resumed: 2026-11-24 23:59:50 ==='));
    expect(text, contains('two\n'));
  });

  test('a sequence cut in two by a pause is not written as text afterwards', () async {
    final path = await start('a', const SessionLogOptions(values: values));
    SessionLogService.pause('a');
    SessionLogService.append('a', '\x1b]0;a title that goes on');
    SessionLogService.resume('a');
    SessionLogService.append('a', ' and ends\x07shown\n');
    await SessionLogService.end('a');
    final text = File(path).readAsStringSync();
    expect(text, contains('shown\n'));
    expect(text, isNot(contains('and ends')));
  });

  test('a raw log pauses too', () async {
    final path = await start('a', const SessionLogOptions(template: '{host}', values: values, raw: true));
    SessionLogService.pause('a');
    SessionLogService.appendBytes('a', utf8.encode('hidden'));
    SessionLogService.resume('a');
    SessionLogService.appendBytes('a', utf8.encode('seen'));
    await SessionLogService.end('a');
    final text = File(path).readAsStringSync();
    expect(text, isNot(contains('hidden')));
    expect(text, contains('seen'));
  });

  test('a paused log stays paused through a reconnect, and a forgotten session forgets it', () async {
    final path = await start('a', const SessionLogOptions(values: values));
    SessionLogService.pause('a');
    await SessionLogService.end('a');
    await start('a', const SessionLogOptions(values: values));
    expect(SessionLogService.status.value['a'], SessionLogStatus.paused);
    SessionLogService.append('a', 'not written\n');
    await SessionLogService.end('a');
    expect(File(path).readAsStringSync(), isNot(contains('not written')));
    SessionLogService.forget('a');
    expect(SessionLogService.isPaused('a'), isFalse);
  });

  test('pause and resume do nothing for a session with no log', () {
    expect(SessionLogService.pause('nobody'), isFalse);
    expect(SessionLogService.resume('nobody'), isFalse);
  });

  test('texts on connect and disconnect are written with their placeholders, on every connect', () async {
    const options = SessionLogOptions(
      values: values,
      onConnect: '>> {user}@{host} ({label}) connected {timestamp}',
      onDisconnect: '<< {session} gone at {time}',
    );
    final path = await start('a', options);
    SessionLogService.append('a', 'out');
    now = DateTime(2026, 11, 24, 23, 59, 55);
    await SessionLogService.end('a');
    await start('a', options);
    await SessionLogService.end('a');
    final text = File(path).readAsStringSync();
    final lines = text.split('\n');
    expect(lines, contains('>> ops@10.50.0.12 (web-01) connected 2026-11-24 23:59:50'));
    expect(lines, contains('<< web-01 gone at 23:59:55'));
    expect('>> ops@'.allMatches(text).length, 2);
    expect('<< web-01'.allMatches(text).length, 2);
    // The connect text after the header, the disconnect text before the footer.
    expect(text.indexOf('Started:'), lessThan(text.indexOf('>> ops@')));
    expect(text.indexOf('out'), lessThan(text.indexOf('<< web-01')));
    expect(text.indexOf('<< web-01'), lessThan(text.indexOf('Session ended')));
  });

  test('a raw log takes no timestamps (they would cut its escape codes in two)', () async {
    final path = await start('a', const SessionLogOptions(template: '{host}', values: values, raw: true), timestamps: true);
    SessionLogService.appendBytes('a', utf8.encode('one\ntwo\n'));
    await SessionLogService.end('a');
    expect(File(path).readAsStringSync(), contains('one\ntwo\n'));
  });

  test('tmux panes in a raw log keep their codes', () async {
    final path = await start('a', const SessionLogOptions(template: '{host}', values: values, raw: true));
    SessionLogService.appendPane('a', '%1', '\x1b[1mbold\x1b[0m\n');
    await SessionLogService.end('a');
    expect(File(path).readAsStringSync(), contains('--- pane %1 ---\n\x1b[1mbold\x1b[0m\n'));
  });
}
