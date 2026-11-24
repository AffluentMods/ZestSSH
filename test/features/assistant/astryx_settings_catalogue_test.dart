import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/features/tickets/support_setup.dart';
import 'package:zestssh/ui/screens/desktop/widgets/settings_inline_view.dart';

/// The settings catalogue Astryx reads (tool/astryx/settings-catalogue.md,
/// copied to the Astryx machine's knowledge/settings-catalogue.md): every row
/// of Settings by the name it shows, with its own help text, and the names a
/// phone's Settings uses for the settings a Setup line names. An answer may
/// name a setting only as this file does, and the app opens only those
/// (settingRowNameFor, setupComputerLabelFor), so the file must say what
/// Settings says. Written by this test with
/// `--dart-define=ZEST_WRITE_CATALOGUE=true`; otherwise it fails while the
/// file is out of date.
void main() {
  const path = 'tool/astryx/settings-catalogue.md';
  const write = bool.fromEnvironment('ZEST_WRITE_CATALOGUE');

  String catalogue() {
    final b = StringBuffer()
      ..writeln('# The settings of ZestSSH, by the names Settings shows')
      ..writeln()
      ..writeln('Written from the app by test/features/assistant/astryx_settings_catalogue_test.dart: do not edit '
          'by hand. Each line is Page > Name, then what the row of Settings says about it. Pages are as a '
          "computer's Settings names them; then the other settings the setup details name, and the names a phone's "
          'Settings uses instead.')
      ..writeln();
    final rows = settingsCatalogueRows();
    for (final r in rows) {
      b.writeln('- ${r.label}: ${r.about.isEmpty ? 'a row of Settings.' : r.about.replaceAll('\n', ' ')}');
    }
    final phoneOnly = [
      for (final s in kSetupSettings)
        if (!rows.any((r) => r.label == s.computerLabel)) s.phoneLabel ?? s.computerLabel,
    ];
    if (phoneOnly.isNotEmpty) {
      b
        ..writeln()
        ..writeln('## Other settings the setup details name')
        ..writeln();
      for (final label in phoneOnly) {
        b.writeln("- $label: named in the setup details. Mostly a phone's or a tablet's setting (the key row, "
            "haptics); on a computer it is not a row of its own that Settings can open.");
      }
    }
    final phone = [
      for (final s in kSetupSettings)
        if (s.phoneLabel != null && rows.any((r) => r.label == s.computerLabel)) (s.phoneLabel!, s.computerLabel),
    ];
    if (phone.isNotEmpty) {
      b
        ..writeln()
        ..writeln("## Names a phone's Settings uses")
        ..writeln();
      for (final (p, c) in phone) {
        b.writeln("- $p: a phone's name for $c.");
      }
    }
    return b.toString();
  }

  test('every row is named once, with no colon in its name (the colon ends the name)', () {
    final rows = settingsCatalogueRows();
    expect(rows, isNotEmpty);
    expect(rows.map((r) => r.label).toSet(), hasLength(rows.length));
    for (final r in rows) {
      expect(r.label.split(' > ').first, isNot(contains(':')), reason: r.label);
      expect(r.label, contains(' > '), reason: r.label);
    }
    // The settings support asks about most are there by their own names.
    expect(rows.map((r) => r.label), contains('Keyboard and mouse > Right-click paste'));
    expect(rows.map((r) => r.label), contains('Terminal and SSH > Copy on select'));
  });

  test('every setting a Setup line names is in the catalogue, by the name its line uses', () {
    final text = catalogue();
    for (final s in kSetupSettings) {
      expect(text, contains('- ${s.phoneLabel ?? s.computerLabel}:'), reason: s.computerLabel);
      expect(setupSettingFor(s.computerLabel), same(s));
      if (s.phoneLabel != null) expect(setupSettingFor(s.phoneLabel!), same(s));
    }
  });

  test('the file the Astryx machine gets is the one Settings says', () {
    final file = File(path);
    final now = catalogue();
    if (write) {
      file.parent.createSync(recursive: true);
      file.writeAsStringSync(now);
      return;
    }
    expect(file.existsSync(), isTrue, reason: 'run with --dart-define=ZEST_WRITE_CATALOGUE=true to write $path');
    expect(file.readAsStringSync().replaceAll('\r\n', '\n'), now,
        reason: '$path is out of date: run this test with --dart-define=ZEST_WRITE_CATALOGUE=true, '
            'then copy it to the Astryx machine as knowledge/settings-catalogue.md');
  });
}
