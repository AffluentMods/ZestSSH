// Long names on every page of a computer's window: none is cut short on a
// line that has room to spare, and no row ends before its edge.

import 'package:drift/drift.dart' show Variable, driftRuntimeOptions;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/providers/desktop_providers.dart';
import 'package:zestssh/providers/terminal_providers.dart';
import 'package:zestssh/ui/screens/desktop/desktop_shell.dart';

import '../helpers/cut_text.dart';
import '../helpers/quick_wins_fixture.dart';
import '../visual/shots_util.dart';

const _names = {
  'c0': 'Ubuntu homelab server',
  'c1': 'King Kong (Proxmox)',
  'c3': 'hypervisor-b.example.com',
  'c5': 'King Kong monitoring',
  'c6': 'Production database primary',
};

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUp(mockQuickWinsChannels);

  Future<void> check(WidgetTester tester, NavSection page, Size size) async {
    for (final channel in ['window_manager', 'plugins.flutter.io/url_launcher']) {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          MethodChannel(channel), (call) async => call.method.startsWith('is') ? false : null);
    }
    await tester.runAsync(loadShotFonts);
    final s = await pumpQuickWins(tester, const DesktopShell(), size,
        extra: [activeForwardIdsProvider.overrideWith((ref) => {'pf-graf', 'pf-plain'})]);
    var seeded = false;
    // Not awaited: the page's own queries wait on the same database.
    () async {
      Future<void> put(String sql, List<Object> values) =>
          s.db.customInsert(sql, variables: [for (final v in values) Variable(v)], updates: s.db.allTables.toSet());
      for (final MapEntry(key: id, value: name) in _names.entries) {
        await put('UPDATE connections SET label = ? WHERE id = ?', [name, id]);
      }
      await put('UPDATE port_forward_rules SET remote_host = ? WHERE id = ?', ['grafana.internal.example.com', 'pf-db']);
      final at = DateTime(2026, 9, 24);
      for (final (i, name) in ['Nightly backup of the database', 'Restart web'].indexed) {
        await put('INSERT INTO workflows (id, name, description, steps_json, enabled, created_at) VALUES (?, ?, ?, ?, 1, ?)',
            ['w$i', name, 'Dumps it and copies the file off the server', '[]', at]);
      }
      for (final (i, name) in ['Out of memory', 'Login from an address nobody used before'].indexed) {
        await put('INSERT INTO terminal_triggers (id, name, pattern, created_at) VALUES (?, ?, ?, ?)',
            ['t$i', name, 'Accepted publickey for .* from', at]);
      }
      for (final (i, command) in ['sudo systemctl restart nginx && journalctl -u nginx -f', 'df -h'].indexed) {
        await put(
            'INSERT INTO command_history (id, command, connection_id, host_label, created_at, updated_at, exit_code) '
            'VALUES (?, ?, ?, ?, ?, ?, 0)',
            ['h$i', command, 'c6', _names['c6']!, at, at]);
      }
      seeded = true;
    }();
    for (var i = 0; i < 12 && !seeded; i++) {
      await settleQuickWins(tester);
    }
    expect(seeded, isTrue);
    s.container.read(activeSidebarNavProvider.notifier).state = page;
    await settleQuickWins(tester);
    expect(wastedRoom(tester), isEmpty);
    await unpumpQuickWins(tester);
  }

  for (final page in NavSection.values) {
    if (page == NavSection.team || page == NavSection.settings) continue;
    for (final size in const [Size(1280, 800), Size(1680, 945)]) {
      testWidgets('${page.name} at ${size.width.round()}', (tester) => check(tester, page, size),
          variant: TargetPlatformVariant.only(TargetPlatform.windows));
    }
  }
}
