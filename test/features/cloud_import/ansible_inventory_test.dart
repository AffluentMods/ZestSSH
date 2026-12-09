import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/features/cloud_import/csv/ansible_inventory.dart';
import 'package:zestssh/features/cloud_import/csv/csv_hosts.dart';
import 'package:zestssh/features/cloud_import/csv/other_app_hosts.dart';
import 'package:zestssh/features/cloud_import/import_detect.dart';

void main() {
  group('format detection', () {
    test('detects INI and YAML Ansible inventories without hijacking other formats', () {
      const ini = '[webservers]\nweb-01.example.com ansible_user=deploy\n';
      const yaml = 'all:\n  hosts:\n    web-01.example.com:\n      ansible_host: 10.50.0.10\n';
      const bareAnsible = 'web-01 ansible_host=10.50.0.10 ansible_port=2222\n';

      expect(isAnsibleInventory(ini), isTrue);
      expect(isAnsibleInventory(yaml), isTrue);
      expect(isAnsibleInventory(bareAnsible), isTrue);
      expect(importKindOf(utf8.encode(ini)), ImportKind.ansibleInventory);
      expect(importKindOf(utf8.encode(yaml)), ImportKind.ansibleInventory);
      expect(hostFileKindOf(ini), HostFileKind.ansible);
      expect(hostFileKindOf(yaml), HostFileKind.ansible);

      // Must NOT misclassify SSH config, CSV, JSON, generic key=value INI, or prose.
      expect(isAnsibleInventory('Host web1\n  HostName 10.50.0.10\n  User deploy\n'), isFalse);
      expect(isAnsibleInventory('name,host,port,user\nWeb,10.50.0.10,22,deploy\n'), isFalse);
      expect(isAnsibleInventory('{"hosts": ["web-01"]}'), isFalse);
      expect(isAnsibleInventory('[settings]\ntheme=dark\nfont_size=14\n'), isFalse);
      expect(isAnsibleInventory('Dear team,\nplease see the list.\n'), isFalse);
      expect(isAnsibleInventory('web-01.example.com\nweb-02.example.com\n'), isFalse);
    });
  });

  group('range expansion', () {
    test('expands zero-padded numeric, unpadded numeric, stepped, alpha, and multi-range patterns', () {
      final padded = expandAnsibleRange('web[01:04].example.com');
      expect(padded.invalid, isFalse);
      expect(padded.capped, isFalse);
      expect(padded.hosts, [
        'web01.example.com',
        'web02.example.com',
        'web03.example.com',
        'web04.example.com',
      ]);

      final stepped = expandAnsibleRange('node[01:07:2].example.com');
      expect(stepped.hosts, [
        'node01.example.com',
        'node03.example.com',
        'node05.example.com',
        'node07.example.com',
      ]);

      final alpha = expandAnsibleRange('db-[a:c].example.com');
      expect(alpha.hosts, ['db-a.example.com', 'db-b.example.com', 'db-c.example.com']);

      final cartesian = expandAnsibleRange('r[1:2]-n[01:02]');
      expect(cartesian.hosts, ['r1-n01', 'r1-n02', 'r2-n01', 'r2-n02']);
    });

    test('caps huge ranges at kAnsibleMaxRangeExpand and flags capped', () {
      final huge = expandAnsibleRange('web[001:999].example.com');
      expect(huge.invalid, isFalse);
      expect(huge.capped, isTrue);
      expect(huge.hosts, hasLength(kAnsibleMaxRangeExpand));
      expect(huge.hosts.first, 'web001.example.com');
      expect(huge.hosts.last, 'web200.example.com');
    });

    test('flags reversed or zero-step ranges as invalid and preserves IPv6 brackets', () {
      expect(expandAnsibleRange('web[20:01].example.com').invalid, isTrue);
      expect(expandAnsibleRange('web[01:05:0].example.com').invalid, isTrue);
      expect(expandAnsibleRange('web[01:05').invalid, isTrue);

      final ipv6 = expandAnsibleRange('[2001:db8::1]');
      expect(ipv6.invalid, isFalse);
      expect(ipv6.hosts, ['[2001:db8::1]']);
    });
  });

  group('INI inventory parsing', () {
    test('parses hosts, groups, children, all group vars, legacy vars, and precedence', () {
      const ini = '''
# Top-level ungrouped host
bastion.example.com:2200 ansible_user=jumpuser

[web]
web-01 ansible_host=10.50.0.11 ansible_port=2222
web-02 ansible_ssh_host=10.50.0.12 ansible_ssh_port=2202 ansible_ssh_user=legacy

[db]
db-01 ansible_host=10.50.0.21

[prod:children]
web
db

[prod:vars]
ansible_user=produser
ansible_port=2201

[web:vars]
ansible_user=webuser

[all:vars]
ansible_user=alluser
ansible_port=2200
''';
      final file = readAnsibleInventory(ini);
      expect(file.problem, isNull);
      expect(file.secretsSkipped, 0);
      expect(file.rangeCapped, isFalse);
      expect(file.rows, hasLength(4));

      final byName = {for (final r in file.rows) r.name: r};
      expect(byName['bastion.example.com']!.host, 'bastion.example.com');
      expect(byName['bastion.example.com']!.port, 2200);
      expect(byName['bastion.example.com']!.user, 'jumpuser');
      expect(byName['bastion.example.com']!.group, isNull);

      // web-01: host port 2222 overrides prod 2201; web:vars user overrides prod:vars and all:vars.
      expect(byName['web-01']!.host, '10.50.0.11');
      expect(byName['web-01']!.port, 2222);
      expect(byName['web-01']!.user, 'webuser');
      expect(byName['web-01']!.group, 'web');

      // web-02: legacy ansible_ssh_* host vars override group vars.
      expect(byName['web-02']!.host, '10.50.0.12');
      expect(byName['web-02']!.port, 2202);
      expect(byName['web-02']!.user, 'legacy');
      expect(byName['web-02']!.group, 'web');

      // db-01: inherits prod:vars via [prod:children].
      expect(byName['db-01']!.host, '10.50.0.21');
      expect(byName['db-01']!.port, 2201);
      expect(byName['db-01']!.user, 'produser');
      expect(byName['db-01']!.group, 'db');
    });

    test('handles cyclic :children without infinite recursion', () {
      const ini = '''
[a]
host-a.example.com

[a:children]
b

[b:children]
a

[b:vars]
ansible_user=ops
''';
      final file = readAnsibleInventory(ini);
      expect(file.problem, isNull);
      expect(file.rows, hasLength(1));
      expect(file.rows.single.user, 'ops');
    });

    test('expands ranges with unique line keys and flags cap when exceeded', () {
      const ini = '''
[web]
web[01:03].example.com ansible_user=deploy
[many]
app[001:250].example.com
''';
      final file = readAnsibleInventory(ini);
      expect(file.rangeCapped, isTrue);
      expect(file.rows, hasLength(3 + kAnsibleMaxRangeExpand));
      // Every row must have a distinct line identifier for UI widget keys.
      final lineIds = file.rows.map((r) => r.line).toSet();
      expect(lineIds, hasLength(file.rows.length));
      expect(file.rows.first.name, 'web01.example.com');
      expect(file.rows.first.user, 'deploy');
    });

    test('skips passwords and vault values and counts them without keeping values', () {
      const ini = '''
[app]
app-01 ansible_host=10.50.0.31 ansible_user=deploy ansible_password=made-up-secret-1 ansible_become_pass=made-up-secret-2
app-02 ansible_host=10.50.0.32 ansible_ssh_pass='made-up-secret-3'

[app:vars]
ansible_become_password=made-up-secret-4
custom_token=\$ANSIBLE_VAULT;1.1;AES256;deadbeef
''';
      final file = readAnsibleInventory(ini);
      expect(file.problem, isNull);
      expect(file.rows, hasLength(2));
      expect(file.secretsSkipped, 5);
      for (final row in file.rows) {
        final joined = '${row.name}|${row.host}|${row.user}|${row.group}|${row.note}';
        expect(joined, isNot(contains('made-up-secret')));
        expect(joined, isNot(contains('ANSIBLE_VAULT')));
        expect(joined, isNot(contains('deadbeef')));
      }
    });

    test('flags malformed lines and bad ports cleanly', () {
      const ini = '''
[broken
[web]
good.example.com
badport.example.com ansible_port=notaport
unquoted.example.com "unclosed
badtoken.example.com bareword
''';
      final file = readAnsibleInventory(ini);
      expect(file.problem, isNull);
      final good = file.rows.where((r) => r.problem == null).toList();
      final bad = file.rows.where((r) => r.problem != null).toList();
      expect(good.map((r) => r.host), ['good.example.com']);
      expect(bad.any((r) => r.name == 'badport.example.com' && r.problem == CsvRowProblem.badPort), isTrue);
      expect(bad.length, 4);
    });
  });

  group('YAML inventory parsing', () {
    test('parses all group, nested children, vars, legacy vars, flow maps, and ranges', () {
      const yaml = '''
---
all:
  vars:
    ansible_user: alluser
    ansible_port: 2200
  hosts:
    bastion:
      ansible_host: 10.50.0.10
      ansible_user: jump
  children:
    production:
      vars:
        ansible_user: produser
      children:
        webservers:
          vars:
            ansible_port: 2222
          hosts:
            web[01:02].example.com:
            edge-01: {ansible_host: 10.50.0.15, ansible_ssh_port: 2225, ansible_ssh_user: edgeuser}
        databases:
          hosts:
            db-01:
              ansible_ssh_host: 10.50.0.20
''';
      final file = readAnsibleInventory(yaml);
      expect(file.problem, isNull);
      expect(file.secretsSkipped, 0);
      expect(file.rows, hasLength(5));

      final byName = {for (final r in file.rows) r.name: r};
      expect(byName['bastion']!.host, '10.50.0.10');
      expect(byName['bastion']!.port, 2200);
      expect(byName['bastion']!.user, 'jump');
      expect(byName['bastion']!.group, isNull);

      expect(byName['web01.example.com']!.host, 'web01.example.com');
      expect(byName['web01.example.com']!.port, 2222);
      expect(byName['web01.example.com']!.user, 'produser');
      expect(byName['web01.example.com']!.group, 'webservers');

      expect(byName['web02.example.com']!.group, 'webservers');

      expect(byName['edge-01']!.host, '10.50.0.15');
      expect(byName['edge-01']!.port, 2225);
      expect(byName['edge-01']!.user, 'edgeuser');

      expect(byName['db-01']!.host, '10.50.0.20');
      expect(byName['db-01']!.port, 2200);
      expect(byName['db-01']!.user, 'produser');
      expect(byName['db-01']!.group, 'databases');
    });

    test('skips YAML passwords and multiline !vault blocks without leaking content', () {
      const yaml = '''
all:
  vars:
    ansible_become_pass: !vault |
      \$ANSIBLE_VAULT;1.1;AES256
      30313233343536373839
      6162636465666768696a
  children:
    app:
      hosts:
        app-01:
          ansible_host: 10.50.0.41
          ansible_user: deploy
          ansible_password: made-up-yaml-password
        app-02: {ansible_host: 10.50.0.42, ansible_ssh_pass: flow-secret}
''';
      final file = readAnsibleInventory(yaml);
      expect(file.problem, isNull);
      expect(file.rows, hasLength(2));
      expect(file.secretsSkipped, 3);
      for (final row in file.rows) {
        final joined = '${row.name}|${row.host}|${row.user}|${row.group}|${row.note}';
        expect(joined, isNot(contains('made-up-yaml-password')));
        expect(joined, isNot(contains('flow-secret')));
        expect(joined, isNot(contains('303132333435')));
      }
    });

    test('handles malformed YAML entries without crashing', () {
      const yaml = '''
all:
  hosts:
    ok.example.com:
      ansible_port: 2222
    badport.example.com:
      ansible_port: xyz
    badflow.example.com: {ansible_host: 10.50.0.50
''';
      final file = readAnsibleInventory(yaml);
      expect(file.problem, isNull);
      expect(file.rows.where((r) => r.problem == null).map((r) => r.name), ['ok.example.com']);
      expect(file.rows.any((r) => r.name == 'badport.example.com' && r.problem == CsvRowProblem.badPort), isTrue);
      expect(file.rows.any((r) => r.problem == CsvRowProblem.badHost), isTrue);
    });
  });
}
