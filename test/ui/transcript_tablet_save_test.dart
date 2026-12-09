import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xterm/xterm.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/services/session_transcript_service.dart';
import 'package:zestssh/ui/screens/desktop/widgets/transcript_actions.dart';

/// A tablet's save picker: it takes the file's bytes and writes them itself
/// (file_picker refuses to open on Android and iOS without them). Answers
/// with [path], or null for a cancel; writes nothing itself here.
class _TabletPicker extends FilePicker {
  _TabletPicker(this.path);

  final String? path;
  final calls = <({String? fileName, Uint8List? bytes, String? initialDirectory})>[];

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
      // What the real picker does on a phone or a tablet.
      throw ArgumentError('Bytes are required on Android & iOS when saving a file.');
    }
    calls.add((fileName: fileName, bytes: bytes, initialDirectory: initialDirectory));
    return path;
  }
}

/// Save transcript and Stop recording on an Android tablet or an iPad in the
/// computer's shell (5.3): the picker is given the file's bytes, plain or
/// encrypted, and nothing is written to the path it answers with afterwards.
/// Before, the picker was given no bytes and threw, so nothing could be
/// saved and stopping a recording never stopped it.
void main() {
  final en = lookupAppLocalizations(const Locale('en'));
  late Directory tmp;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('zest_tablet_tx_');
    FlutterSecureStorage.setMockInitialValues({});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => tmp.path,
    );
    TranscriptActions.debugMobile = true;
  });

  tearDown(() {
    TranscriptActions.debugMobile = null;
    SessionTranscriptService.forgetAll();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('plugins.flutter.io/path_provider'), null);
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  Future<void> pumpButton(WidgetTester tester, Future<void> Function(BuildContext, WidgetRef) onPressed) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    await tester.pumpWidget(ProviderScope(
      overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: Consumer(
            builder: (context, ref, _) => TextButton(onPressed: () => onPressed(context, ref), child: const Text('go')),
          ),
        ),
      ),
    ));
  }

  Future<void> choose(WidgetTester tester, {required bool encrypt}) async {
    await tester.tap(find.text('go'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(ValueKey(encrypt ? 'transcript-encrypt' : 'transcript-plain-text')));
    await tester.pump();
    for (var i = 0; i < 40; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 25)));
      await tester.pump();
    }
  }

  testWidgets('plain text: the picker is given the transcript itself', (tester) async {
    final target = '${tmp.path}${Platform.pathSeparator}picked.txt';
    final picker = _TabletPicker(target);
    FilePicker.platform = picker;
    final terminal = Terminal()..write('uptime\r\n 10:42 up 3 days\r\n');
    await pumpButton(tester, (context, ref) =>
        TranscriptActions.saveBufferSoFar(context, ref, connectionLabel: 'web-01', terminal: terminal));
    await choose(tester, encrypt: false);
    expect(picker.calls, hasLength(1));
    final text = utf8.decode(picker.calls.single.bytes!);
    expect(text, contains('10:42 up 3 days'));
    expect(text, contains('Connection: web-01'));
    expect(picker.calls.single.fileName, endsWith('.txt'));
    expect(picker.calls.single.initialDirectory, isNull, reason: "a tablet's picker has no folder to start in");
    expect(File(target).existsSync(), isFalse, reason: 'the picker writes the file, nothing writes it again');
    expect(find.text(en.desktopTerminalAreaSaveDialogError), findsNothing);
    await tester.pump(const Duration(seconds: 15));
  });

  testWidgets('encrypted: the bytes are the encrypted file, which opens back to the transcript', (tester) async {
    final picker = _TabletPicker('${tmp.path}${Platform.pathSeparator}picked.zesttx');
    FilePicker.platform = picker;
    final terminal = Terminal()..write('df -h\r\n/dev/sda1 40G\r\n');
    await pumpButton(tester, (context, ref) =>
        TranscriptActions.saveBufferSoFar(context, ref, connectionLabel: 'db-01', terminal: terminal));
    await choose(tester, encrypt: true);
    expect(picker.calls, hasLength(1));
    final bytes = picker.calls.single.bytes!;
    expect(utf8.decode(bytes, allowMalformed: true), isNot(contains('/dev/sda1')), reason: 'not plain text');
    final copy = File('${tmp.path}${Platform.pathSeparator}copy.zesttx');
    await tester.runAsync(() => copy.writeAsBytes(bytes));
    final opened = await tester.runAsync(() => SessionTranscriptService.readFromFile(copy.path));
    expect(opened, contains('/dev/sda1 40G'));
    await tester.pump(const Duration(seconds: 15));
  });

  testWidgets('Stop recording: a cancelled picker keeps recording; a save stops it', (tester) async {
    const id = 'tablet-session';
    SessionTranscriptService.startRecording(id, 'web-01');
    SessionTranscriptService.appendOutput(id, 'tail -f app.log\r\nready\r\n');

    final cancel = _TabletPicker(null);
    FilePicker.platform = cancel;
    await pumpButton(tester, (context, ref) => TranscriptActions.stopAndSaveRecording(context, ref, id));
    await choose(tester, encrypt: false);
    expect(cancel.calls, hasLength(1), reason: 'the picker opened');
    expect(SessionTranscriptService.isRecording(id), isTrue, reason: 'cancelled: still recording');
    await tester.pump(const Duration(seconds: 15));

    final save = _TabletPicker('${tmp.path}${Platform.pathSeparator}rec.txt');
    FilePicker.platform = save;
    await choose(tester, encrypt: false);
    expect(utf8.decode(save.calls.single.bytes!), contains('ready'));
    expect(SessionTranscriptService.isRecording(id), isFalse, reason: 'saved: stopped');
    await tester.pump(const Duration(seconds: 15));
  });
}
