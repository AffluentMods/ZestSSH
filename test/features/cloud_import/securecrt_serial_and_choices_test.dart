import 'dart:convert';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/cloud_import/csv/csv_hosts.dart';
import 'package:zestssh/features/cloud_import/csv/csv_import_writer.dart';
import 'package:zestssh/features/cloud_import/csv/other_app_hosts.dart';
import 'package:zestssh/features/hosts/proxy_setting.dart';
import 'package:zestssh/features/serial/serial_config.dart';
import 'package:zestssh/features/serial/serial_texts.dart';

/// SecureCRT exports as they come (6.0): serial sessions at every speed and
/// on a Mac's or a Linux computer's ports, UTF-16, SOCKS 4 firewalls, and
/// lines that stay with their session whatever the review leaves out.

String _session(String name, String fields) => '    <key name="$name">\n$fields    </key>\n';
String _s(String name, String value) => '      <string name="$name">$value</string>\n';
String _d(String name, String value) => '      <dword name="$name">$value</dword>\n';

String _export(String sessions, {String firewalls = ''}) => '<?xml version="1.0" encoding="UTF-8"?>\n'
    '<VanDyke version="3.0">\n$firewalls  <key name="Sessions">\n$sessions  </key>\n</VanDyke>\n';

String _serial(String name, String port, int baud, {int data = 8, int parity = 0, int stop = 0, bool rts = false}) => _session(
    name,
    _s('Protocol Name', 'Serial') +
        _s('Com Port', port) +
        _d('Baud Rate', '$baud') +
        _d('Data Bits', '$data') +
        _d('Parity', '$parity') +
        _d('Stop Bits', '$stop') +
        _d('RTS/CTS Flow Control', rts ? '1' : '0'));

String _ftp(String name) => _session(name, _s('Protocol Name', 'FTP') + _s('Hostname', '$name.example.com') + _d('[FTP] Port', '21'));
String _ssh(String name, {String more = ''}) =>
    _session(name, _s('Protocol Name', 'SSH2') + _s('Hostname', '$name.example.com') + _d('[SSH2] Port', '22') + more);

List<int> _utf16(String text, {bool little = true}) => [
      ...little ? const [0xFF, 0xFE] : const [0xFE, 0xFF],
      for (final u in text.codeUnits) ...little ? [u & 0xFF, u >> 8] : [u >> 8, u & 0xFF],
    ];

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  test('serial sessions come in at every speed and on every system\'s ports, with their whole line', () {
    final file = readSecureCrtHosts(_export(_serial('core', 'COM4', 115200) +
        _serial('mac', '/dev/tty.usbserial-1', 9600, data: 7, parity: 2, stop: 2) +
        _serial('fast', '/dev/ttyUSB0', 921600, rts: true) +
        _serial('odd', 'COM5', 9600, data: 8, stop: 1)));
    expect([for (final r in file.rows) (r.name, r.problem)], [
      ('core', null),
      ('mac', null),
      ('fast', null),
      ('odd', CsvRowProblem.badSerial),
    ]);
    final [core, mac, fast, _] = file.rows;
    expect((core.protocol, core.host, core.port, core.note), ('local_serial', 'COM4', 115200, null));
    expect((mac.host, mac.port), ('/dev/tty.usbserial-1', 9600));
    expect(SerialPortConfig.tryDecode(mac.serial)!.shortSummary, '9600 7E2');
    expect(SerialPortConfig.tryDecode(fast.serial)!.flowControl, SerialFlowControl.rtsCts);
  });

  test('a path is an address on a serial line only', () {
    expect(importedHostRow(line: 1, name: 'x', host: '/dev/ttyUSB0').problem, CsvRowProblem.badHost);
    expect(importedHostRow(line: 1, name: 'x', host: 'web.example.com', port: 115200).problem, CsvRowProblem.badPort);
  });

  test('a spreadsheet may name one: its port as the host, its speed as the port', () {
    final file = readCsvHosts('name,host,port,protocol,tags,note\n'
        'Bench,/dev/ttyACM0,115200,local_serial,lab;bench,Left bench\n'
        'Plain,COM3,,local_serial,,\n'
        'Slow,COM3,12,local_serial,,\n'
        'None,,9600,local_serial,,\n'
        'Web,web.example.com,22,ssh,,\n');
    expect([for (final r in file.rows) (r.line, r.host, r.port, r.problem)], [
      (2, '/dev/ttyACM0', 115200, null),
      (3, 'COM3', 9600, null),
      (4, 'COM3', 12, CsvRowProblem.badSerial),
      (5, '', 9600, CsvRowProblem.noHost),
      (6, 'web.example.com', 22, null),
    ]);
    expect(file.rows.first.tags, ['lab', 'bench']);
    expect(file.rows.first.note, 'Left bench');
  });

  test('UTF-16, as SecureCRT and regedit write, reads as UTF-8 does', () {
    final text = _export(_ssh('router-é') + _serial('core', 'COM4', 9600));
    for (final bytes in [utf8.encode(text), _utf16(text), _utf16(text, little: false)]) {
      final read = readHostBytes(bytes);
      expect(read.kind, HostFileKind.securecrt);
      expect([for (final r in read.file.rows) r.name], ['router-é', 'core']);
    }
  });

  test('a line stays with its session, whatever is left out before it', () {
    final text = _export(_ftp('files') + _ssh('web') + _serial('core', 'COM4', 9600) + _ssh('db'));
    Map<String, int> lines(CsvHostFile f) => {for (final r in f.rows) r.name: r.line};
    final first = readSecureCrtHosts(text);
    expect(lines(first), {'web': 2, 'core': 3, 'db': 4});
    expect(first.undecided, 1);
    final all = readSecureCrtHosts(text, allowPlainFtpAsFtps: true);
    expect(lines(all), {'files': 1, 'web': 2, 'core': 3, 'db': 4});
    expect(all.undecided, 0);
    expect(lines(readSecureCrtHosts(text, includeSerial: false)), {'web': 2, 'db': 4});
  });

  test('a file with only sessions that wait for a choice is not an empty one', () {
    final file = readSecureCrtHosts(_export(_ftp('files') + _ftp('pub')));
    expect((file.problem, file.rows.length, file.undecided), (null, 0, 2));
  });

  test('a SOCKS 4 firewall is not taken for SOCKS 5: the host goes without it, and its note says which it had', () {
    String fw(String name, String type) =>
        '    <key name="$name">\n${_s('Type', type)}${_s('Hostname', 'proxy.example.com')}${_d('Port', '1080')}    </key>\n';
    final file = readSecureCrtHosts(_export(
      _ssh('old', more: _s('Firewall Name', 'four')) +
          _ssh('older', more: _s('Firewall Name', 'fourA')) +
          _ssh('new', more: _s('Firewall Name', 'five')),
      firewalls: '  <key name="Firewalls">\n${fw('four', 'SOCKS version 4')}${fw('fourA', 'SOCKS version 4A')}'
          '${fw('five', 'SOCKS version 5 (no authentication)')}  </key>\n',
    ));
    final [old, older, five] = file.rows;
    for (final r in [old, older]) {
      expect(r.proxy, isNull);
      expect(r.note, 'Proxy: SOCKS4 proxy.example.com:1080');
    }
    expect(ProxySetting.decode(five.proxy)!.kind, ProxyKind.socks5);
    expect(five.note, isNull);
  });

  test('written, a serial session is a host that opens its port with its line, and needs no key', () async {
    FlutterSecureStorage.setMockInitialValues({});
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final rows = readSecureCrtHosts(_export(_serial('mac', '/dev/cu.usbserial-1', 230400, data: 7, parity: 1))).rows;
    final outcome = await applyCsvImport(
      CsvImportTarget(db: db, userKeyLabel: (u) => '$u (imported)', compatibilityMode: true),
      rows,
    );
    expect((outcome.added, outcome.keysMade, outcome.failures.length), (1, 0, 0));
    final host = (await db.connectionsDao.getAll()).single;
    expect((host.protocol, host.host, host.port, host.compatibilityMode), ('local_serial', '/dev/cu.usbserial-1', 230400, false));
    expect(serialConfigOf(host).shortSummary, '230400 7O1');
    expect((host.note, host.envVars), (null, ''));
  });
}
