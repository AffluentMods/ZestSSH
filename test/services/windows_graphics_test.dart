import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/services/windows_graphics.dart';

void main() {
  test('WindowsGraphicsStore reads, writes, and removes the software-graphics marker', () async {
    final dir = await Directory.systemTemp.createTemp('zest_win_gfx_');
    addTearDown(() => dir.delete(recursive: true));
    final store = WindowsGraphicsStore(dir);
    final marker = File(p.join(dir.path, WindowsGraphicsStore.markerFile));

    expect(store.softwareGraphics, isFalse);
    expect(marker.existsSync(), isFalse);

    expect(store.setSoftwareGraphics(true), isTrue);
    expect(store.softwareGraphics, isTrue);
    expect(marker.existsSync(), isTrue);

    expect(store.setSoftwareGraphics(false), isTrue);
    expect(store.softwareGraphics, isFalse);
    expect(marker.existsSync(), isFalse);

    // Removing when already absent stays true and clean.
    expect(store.setSoftwareGraphics(false), isTrue);
  });

  test('WindowsGraphicsHere.logStartupSummary reads the runner channel line', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    const channel = MethodChannel('zestssh/windows_graphics_test');
    const sample =
        'D3D11: mode=software, devices=1, driver_threads_off=0, warp=1, driver=warp, vendor=0x1414, flags=0x0, adapter=Microsoft Basic Render Driver';

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      channel,
      (call) async {
        expect(call.method, 'summary');
        return <String, Object?>{'mode': 'software', 'line': sample};
      },
    );
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
      WindowsGraphicsHere.lastSummaryLine = null;
    });

    final line = await WindowsGraphicsHere.logStartupSummary(channel: channel);
    expect(line, sample);
    expect(WindowsGraphicsHere.lastSummaryLine, sample);
  });

  testWidgets('SoftwareGraphicsSwitch toggles the marker file and shows restart notice', (tester) async {
    final dir = Directory.systemTemp.createTempSync('zest_win_gfx_widget_');
    addTearDown(() => dir.deleteSync(recursive: true));
    final store = WindowsGraphicsStore(dir);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [windowsGraphicsStoreProvider.overrideWithValue(store)],
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: SoftwareGraphicsSwitch(
              builder: (value, onChanged) => Switch(value: value, onChanged: onChanged),
            ),
          ),
        ),
      ),
    );

    final marker = File(p.join(dir.path, WindowsGraphicsStore.markerFile));
    expect(store.softwareGraphics, isFalse);
    expect(tester.widget<Switch>(find.byType(Switch)).value, isFalse);

    await tester.tap(find.byType(Switch));
    await tester.pump();
    expect(store.softwareGraphics, isTrue);
    expect(marker.existsSync(), isTrue);
    expect(tester.widget<Switch>(find.byType(Switch)).value, isTrue);

    await tester.tap(find.byType(Switch));
    await tester.pump();
    expect(store.softwareGraphics, isFalse);
    expect(marker.existsSync(), isFalse);
    expect(tester.widget<Switch>(find.byType(Switch)).value, isFalse);
    // Drain the 5.35s desktop notification auto-dismiss timer cleanly.
    await tester.pump(const Duration(seconds: 6));
  });
}
