import 'dart:io';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/ui/screens/desktop/desktop_shell.dart';
import 'package:zestssh/utils/platform_utils.dart';
import 'package:zestssh/utils/save_picked_bytes.dart';

import '../../helpers/quick_wins_fixture.dart';

/// A tablet's large screen (the computer's shell at touch size): controls that do nothing there are
/// not offered. Names are made up.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  mockQuickWinsChannels();
  final en = lookupAppLocalizations(const Locale('en'));
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  setUp(() => messenger.setMockMethodCallHandler(const MethodChannel('window_manager'), (call) async => false));
  tearDown(() => messenger.setMockMethodCallHandler(const MethodChannel('window_manager'), null));

  Future<void> pumpShell(WidgetTester tester, {required bool touch}) async {
    debugTouchLayout = touch;
    addTearDown(() => debugTouchLayout = null);
    await pumpQuickWins(tester, const DesktopShell(), const Size(1280, 800));
    await settleQuickWins(tester);
  }

  /// The palette, with [query] typed into it.
  Future<void> palette(WidgetTester tester, String query) async {
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await settleQuickWins(tester);
    await tester.enterText(find.byKey(const ValueKey('palette-query')), query);
    await settleQuickWins(tester);
  }

  // The audit: the palette listed Toggle full screen and Always on top on a tablet, where no window
  // service starts (main.dart) and both did nothing.
  for (final touch in [false, true]) {
    testWidgets("the palette's window rows: on a computer, and not on a tablet's large screen (touch: $touch)",
        (tester) async {
      await pumpShell(tester, touch: touch);
      for (final row in [en.desktopShortcutToggleFullscreen, en.desktopMenuToggleAlwaysOnTop]) {
        await palette(tester, row);
        final rows = find.byWidgetPredicate((w) => w.key is ValueKey && '${(w.key! as ValueKey).value}'.startsWith('palette-row-'));
        expect(find.descendant(of: rows, matching: find.textContaining(row, findRichText: true)),
            touch ? findsNothing : findsWidgets,
            reason: row);
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await settleQuickWins(tester);
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await settleQuickWins(tester);
      }
    });
  }

  // The parity audit (5.3): Copy redacted screenshot on a tablet's large
  // screen fell back to Save (no image clipboard there in a test, as on a
  // device that refuses it) and gave the picker no PNG, which on Android and
  // iOS refuses to open, so nothing was saved.
  testWidgets("a tablet's large screen: the screenshot's Save gives the picker the PNG, written once", (tester) async {
    final picker = _TabletPicker();
    FilePicker.platform = picker;
    debugSavePickedBytesMobile = true;
    addTearDown(() => debugSavePickedBytesMobile = null);
    await pumpShell(tester, touch: true);
    await palette(tester, en.recModeCopyScreenshot);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    for (var i = 0; i < 60 && picker.saved.isEmpty && !picker.refused; i++) {
      await tester.pump(const Duration(milliseconds: 20));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    }
    expect(picker.refused, isFalse, reason: 'the picker was given no bytes');
    expect(picker.saved, hasLength(1));
    final png = picker.saved.single;
    expect(png.sublist(0, 8), [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a], reason: 'a PNG');
    expect(File(picker.answered).existsSync(), isFalse, reason: 'nothing writes it after the picker');
    await tester.pump(const Duration(seconds: 10));
  });
}

/// An Android tablet's or an iPad's save picker: it takes the bytes and
/// writes them itself, and refuses (as file_picker does) without them.
class _TabletPicker extends FilePicker {
  final saved = <Uint8List>[];
  var refused = false;
  final answered = '${Directory.systemTemp.path}${Platform.pathSeparator}zest-picked-screenshot.png';

  @override
  Future<String?> saveFile({
    String? dialogTitle,
    String? fileName,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Uint8List? bytes,
    bool lockParentWindow = false,
  }) async {
    if (bytes == null) {
      refused = true;
      throw ArgumentError('Bytes are required on Android & iOS when saving a file.');
    }
    saved.add(bytes);
    return answered;
  }
}
