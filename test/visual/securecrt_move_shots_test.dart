import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/features/cloud_import/securecrt_import.dart';
import 'package:zestssh/features/cloud_import/securecrt_import_review.dart';
import 'package:zestssh/features/scripting/vbscript_converter_service.dart';
import 'package:zestssh/features/scripting/widgets/vbscript_converter_dialog.dart';
import 'package:zestssh/features/serial/local_serial_service.dart';
import 'package:zestssh/features/serial/serial_connect_sheet.dart';
import 'package:zestssh/features/serial/serial_config.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/theme/app_colors.dart';
import 'package:zestssh/theme/themes/all_themes.dart';
import 'package:zestssh/ui/widgets/zest_modal.dart';

import 'shots_util.dart';

/// What a move from SecureCRT goes through: the review of its export, the
/// VBScript converter, and the console of a serial port. Made-up sessions.
///
///   `flutter test --dart-define=ZEST_SHOTS=true test/visual/securecrt_move_shots_test.dart`

String _session(String name, Map<String, String> strings, [Map<String, int> numbers = const {}]) => '<key name="$name">'
    '${[for (final e in strings.entries) '<string name="${e.key}">${e.value}</string>'].join()}'
    '${[for (final e in numbers.entries) '<dword name="${e.key}">${e.value}</dword>'].join()}</key>';

final _export = '<?xml version="1.0" encoding="UTF-8"?><VanDyke version="3.0"><key name="Sessions">'
    '${_session('core-sw-01', {'Protocol Name': 'SSH2', 'Hostname': 'core-sw-01.example.com', 'Username': 'netops', 'Identity Filename V2': r'C:\Keys\netops.ppk'}, {'[SSH2] Port': 22})}'
    '${_session('edge-fw', {'Protocol Name': 'SSH2', 'Hostname': 'edge-fw.example.com', 'Username': 'admin', 'Script Filename V2': r'C:\Scripts\login.vbs'}, {'[SSH2] Port': 22})}'
    '${_session('rack console', {'Protocol Name': 'Serial', 'Com Port': 'COM5'}, {'Baud Rate': 9600, 'Data Bits': 8, 'Parity': 0, 'Stop Bits': 0})}'
    '${_session('old-files', {'Protocol Name': 'FTP', 'Hostname': 'files.example.com'}, {'[FTP] Port': 21})}'
    '</key></VanDyke>';

const _script = '''
#\$language = "VBScript"
#\$interface = "1.0"
' Save the running config
Sub Main
  crt.Screen.Synchronous = True
  Dim host
  host = crt.Dialog.Prompt("Which switch?", "Backup", "core-sw-01")
  If host = "" Then Exit Sub
  crt.Screen.Send "show running-config" & vbCr
  crt.Screen.WaitForString "end", 30
  MsgBox "Saved " & host
End Sub
''';

void main() {
  Future<void> shot(WidgetTester tester, String name, String themeId, Size size, TargetPlatform platform,
      ZestModalSize modal, Widget Function(BuildContext) child, {Future<void> Function()? then, double text = 1}) async {
    realShadows();
    await tester.runAsync(loadShotFonts);
    debugDefaultTargetPlatformOverride = platform;
    try {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final key = GlobalKey();
      final theme = BuiltInThemes.getById(themeId);
      AppColors.applyTheme(theme.colorScheme);
      await tester.pumpWidget(RepaintBoundary(
        key: key,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: theme.toThemeData(),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          builder: (c, w) => MediaQuery(data: MediaQuery.of(c).copyWith(textScaler: TextScaler.linear(text)), child: w!),
          home: Builder(
            builder: (c) => Scaffold(
              body: Center(
                child: TextButton(
                  onPressed: () => showZestModal<void>(context: c, size: modal, child: Builder(builder: child)),
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      ));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      if (then != null) {
        await then();
      }
      await saveShot(tester, key, 'move/$name');
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    } finally {
      debugDefaultTargetPlatformOverride = null;
      plainShadows();
    }
  }

  const wide = Size(1280, 820);
  const phone = Size(390, 844);
  for (final (tag, theme) in [('dark', 'graphite'), ('light', 'default_light')]) {
    for (final (form, size, platform) in [
      ('pc', wide, TargetPlatform.windows),
      ('phone', phone, TargetPlatform.android),
    ]) {
      testWidgets('the review of a SecureCRT export, $form $tag', (tester) async {
        await shot(tester, 'review_${form}_$tag', theme, size, platform, ZestModalSize.standard,
            (_) => SecureCrtImportReviewSheet(plan: parseSecureCrtExport(_export), onConfirm: (_) {}));
      }, skip: !shotsEnabled);
      testWidgets('the console of a serial port, $form $tag', (tester) async {
        await shot(
            tester,
            'serial_${form}_$tag',
            theme,
            size,
            platform,
            ZestModalSize.standard,
            (_) => SerialConnectSheet(
                  transport: LoopbackSerialTransport(ports: const [
                    SerialPortInfo(portName: 'COM3', description: 'USB Serial Port (COM3)'),
                    SerialPortInfo(portName: 'COM7', description: 'Console cable (COM7)'),
                  ]),
                  onConnect: (_) {},
                ));
      }, skip: !shotsEnabled);
    }
    testWidgets('the review with large text, $tag', (tester) async {
      await shot(tester, 'review_big_$tag', theme, phone, TargetPlatform.android, ZestModalSize.standard,
          (_) => SecureCrtImportReviewSheet(plan: parseSecureCrtExport(_export), onConfirm: (_) {}), text: 1.5);
    }, skip: !shotsEnabled);
    testWidgets('the VBScript converter, $tag', (tester) async {
      await shot(tester, 'vbs_$tag', theme, wide, TargetPlatform.windows, ZestModalSize.large,
          (_) => VbScriptConverterDialog(converter: VbScriptConverterService(), initialSource: _script, onUseConverted: (_, _) {}),
          then: () async {
        // (The converter reads its program from a file, which takes real time.)
        for (var i = 0; i < 20; i++) {
          await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
          await tester.pump(const Duration(milliseconds: 100));
        }
      });
    }, skip: !shotsEnabled);
  }
}
