import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/ui/screens/editor/editor_codec.dart';
import 'package:zestssh/ui/screens/editor/editor_document.dart';
import 'package:zestssh/ui/screens/editor/editor_source.dart';
import 'package:zestssh/ui/screens/editor/editor_workspace.dart';
import 'package:zestssh/ui/screens/editor/text_editor_screen.dart';

import '../../helpers/code_editor_text.dart';
import '../../helpers/fake_editor_source.dart';

/// A file whose upload is slow: [wrote] completes once its bytes are on the
/// host, and the write returns only once [release] completes, so the tests
/// can act between the two (a later write, once released, is not held).
class SlowFile extends FakeEditorSource {
  SlowFile() : super('/work.txt', text: 'initial\n');
  final wrote = Completer<void>();
  final release = Completer<void>();

  @override
  Future<void> write(Uint8List data) async {
    await super.write(data);
    if (!wrote.isCompleted) wrote.complete();
    await release.future;
  }
}

/// A file whose host is slow to say what it holds: the look before each save
/// waits for [answer] while it is set.
class SlowLook extends FakeEditorSource {
  SlowLook() : super('/srv/app/deploy.yml', text: 'replicas: 2\n');
  Completer<void>? answer;
  var looks = 0;

  @override
  Future<FileVersion?> version() async {
    looks++;
    await answer?.future;
    return super.version();
  }
}

class PendingVersionFile extends FakeEditorSource {
  PendingVersionFile() : super('/checked.txt', text: 'initial');
  final checks = <Completer<void>>[];
  final firstWrite = Completer<void>();
  final finishFirst = Completer<void>();
  bool holdChecks = true;

  @override
  Future<FileVersion?> version() async {
    final snapshot = await super.version();
    if (holdChecks) {
      final gate = Completer<void>();
      checks.add(gate);
      await gate.future;
    }
    return snapshot;
  }

  @override
  Future<void> write(Uint8List data) async {
    if (!firstWrite.isCompleted) {
      firstWrite.complete();
      await finishFirst.future;
    }
    await super.write(data);
  }
}

class DelayedReload extends FakeEditorSource {
  DelayedReload() : super('/reload.txt', text: 'on disk');
  bool holdRead = false;
  var reading = Completer<void>();
  var finish = Completer<void>();
  @override
  Future<Uint8List> read() async {
    if (holdRead) {
      reading.complete();
      await finish.future;
    }
    return super.read();
  }
}

/// What happens while a save is under way: another writer on the host, a
/// change of line endings, an edit typed meanwhile.
void main() {
  testWidgets('review: Save all rechecks a previously saved tab before closing', (tester) async {
    final earlier = FakeEditorSource('/first.txt');
    final later = SlowFile();
    await openEditorPage(tester, [earlier, later]);
    await openFile(tester, earlier);
    editorCode(tester).text = 'first version\n';
    await openFile(tester, later);
    editorCode(tester).text = 'other file\n';
    await tester.pump(const Duration(milliseconds: 150));
    await tester.tap(find.byKey(const ValueKey('editor-close')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('editor-save-and-close')));
    for (var i = 0; i < 12 && !later.wrote.isCompleted; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(later.wrote.isCompleted, isTrue);
    expect(utf8.decode(earlier.writes.single), 'first version\n');
    await tester.tap(find.byKey(ValueKey('editor-tab-${earlier.identity}')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    editorCode(tester).text = 'newer version\n';
    await tester.pump(const Duration(milliseconds: 150));
    later.release.complete();
    await tester.pumpAndSettle();
    expect(utf8.decode(earlier.writes.single), 'first version\n');
    expect(find.byType(TextEditorScreen), findsOneWidget, reason: 'the first tab still has an unsaved edit');
    // The "Saved" notices go after two seconds.
    await tester.pump(const Duration(seconds: 3));
  });

  testWidgets('review: a second Save cannot overtake a pending conflict check', (tester) async {
    final source = PendingVersionFile()..holdChecks = false;
    await openEditorPage(tester, [source]);
    await openFile(tester, source);
    source.holdChecks = true;
    editorCode(tester).text = 'older edit';
    await tester.pump(const Duration(milliseconds: 150));
    await tester.tap(find.byKey(const ValueKey('editor-save')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('editor-save')));
    await tester.pump();
    // If concurrent clicks are serialized, only the first read is pending.
    final count = source.checks.length;
    source.holdChecks = false;
    source.checks.first.complete();
    await tester.pump();
    expect(source.firstWrite.isCompleted, isTrue);
    editorCode(tester).text = 'newer edit';
    if (count > 1) {
      source.checks[1].complete();
      await tester.pump();
    }
    source.finishFirst.complete();
    await tester.pumpAndSettle();
    if (count == 1) {
      await tester.tap(find.byKey(const ValueKey('editor-save')));
      await tester.pumpAndSettle();
    }
    expect(utf8.decode(source.bytes), 'newer edit', reason: 'an older save finished last and replaced the newer write');
    // The "Saved" notices go after two seconds.
    await tester.pump(const Duration(seconds: 3));
  });

  testWidgets('Save asked for again while a save runs saves once more after it, with the newest text, never at the same time',
      (tester) async {
    final source = PendingVersionFile()..holdChecks = false;
    await openEditorPage(tester, [source]);
    await openFile(tester, source);
    source.holdChecks = true;
    editorCode(tester).text = 'older edit';
    await tester.pump(const Duration(milliseconds: 150));
    await tester.tap(find.byKey(const ValueKey('editor-save')));
    await tester.pump();
    for (var i = 0; i < 3; i++) {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.keyS);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.keyS);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();
    }
    expect(source.checks, hasLength(1), reason: 'no second look at the host while the first save runs');
    source.holdChecks = false;
    source.checks.single.complete();
    await tester.pump();
    expect(source.firstWrite.isCompleted, isTrue);
    editorCode(tester).text = 'newer edit';
    await tester.pump(const Duration(milliseconds: 150));
    source.finishFirst.complete();
    await tester.pumpAndSettle();
    expect([for (final w in source.writes) utf8.decode(w)], ['older edit', 'newer edit'],
        reason: 'the save asked for meanwhile ran once, after the first, with the text as it was then');
    await tester.pump(const Duration(seconds: 3));
  });

  testWidgets('typed during Reload: Cancel keeps it, Don\'t save takes the file as read', (tester) async {
    final source = DelayedReload();
    await openEditorPage(tester, [source]);
    await openFile(tester, source);
    final en = lookupAppLocalizations(const Locale('en'));
    Future<void> reloadTyping(String typed) async {
      source
        ..holdRead = true
        ..reading = Completer<void>()
        ..finish = Completer<void>();
      await tester.tap(find.byKey(const ValueKey('editor-more')));
      await tester.pumpAndSettle();
      await tester.tap(find.text(en.textEditorReload));
      await tester.pumpAndSettle();
      editorCode(tester).text = typed;
      await tester.pump(const Duration(milliseconds: 150));
      source.finish.complete();
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('editor-dont-save')), findsOneWidget, reason: 'asked before what was typed is replaced');
    }

    await reloadTyping('typed first');
    await tester.tap(find.text(en.cancel));
    await tester.pumpAndSettle();
    expect(editorCode(tester).text, 'typed first');

    source.changedElsewhere('on disk again');
    await reloadTyping('typed second');
    await tester.tap(find.byKey(const ValueKey('editor-dont-save')));
    await tester.pumpAndSettle();
    expect(editorCode(tester).text, 'on disk again');
    expect(source.writes, isEmpty);
    await tester.pump(const Duration(seconds: 3));
  });

  testWidgets('review: typing during Reload survives a slow read', (tester) async {
    final source = DelayedReload();
    await openEditorPage(tester, [source]);
    await openFile(tester, source);
    source.holdRead = true;
    await tester.tap(find.byKey(const ValueKey('editor-more')));
    await tester.pumpAndSettle();
    final en = lookupAppLocalizations(const Locale('en'));
    await tester.tap(find.text(en.textEditorReload));
    await tester.pumpAndSettle();
    expect(source.reading.isCompleted, isTrue);
    editorCode(tester).text = 'typed while loading';
    await tester.pump(const Duration(milliseconds: 150));
    source.finish.complete();
    await tester.pumpAndSettle();
    expect(editorCode(tester).text, 'typed while loading');
  });


  // Saving was marked only once the write began, after the look at the host
  // (a stat and a hash, a few hundred milliseconds away): a held Ctrl+S, or
  // Ctrl+S pressed again meanwhile, ran a whole save of the same text each
  // time.
  testWidgets('Ctrl+S held, or pressed again while the host is looked at, saves once', (tester) async {
    final source = SlowLook();
    await openEditorPage(tester, [source]);
    await openFile(tester, source);
    editorCode(tester).text = 'replicas: 3\n';
    await tester.pump(const Duration(milliseconds: 150));
    source.answer = Completer<void>();

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.keyS);
    for (var i = 0; i < 3; i++) {
      await tester.sendKeyRepeatEvent(LogicalKeyboardKey.keyS);
    }
    await tester.sendKeyUpEvent(LogicalKeyboardKey.keyS);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.keyS);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.keyS);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();

    source.answer!.complete();
    source.answer = null;
    await tester.pumpAndSettle();
    expect(source.writes, hasLength(1), reason: 'one save of the text, not one per key event');
    expect(utf8.decode(source.writes.single), 'replicas: 3\n');

    // Once it is done, the next Ctrl+S saves again.
    editorCode(tester).text = 'replicas: 4\n';
    await tester.pump(const Duration(milliseconds: 150));
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.keyS);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.keyS);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(source.writes, hasLength(2));
    expect(utf8.decode(source.writes.last), 'replicas: 4\n');
    await tester.pump(const Duration(seconds: 3));
  });

  test('a second writer changing the file between the upload and the look after it still raises the next conflict',
      () async {
    final source = SlowFile();
    final doc = EditorDocument.fromBytes(source, source.bytes);
    addTearDown(doc.dispose);
    doc.controller.text = 'mine\n';
    final saving = doc.save();
    await source.wrote.future;
    source.changedElsewhere('theirs\n');
    source.release.complete();
    await saving;
    expect(doc.baseline?.sha256, sha256Of(utf8.encode('mine\n')),
        reason: 'the baseline is the bytes written here, not what the host holds now');
    expect(doc.hostChangedAfterSave, isTrue);
    expect(await doc.changedOnHost(), isTrue,
        reason: "the look after the write took the other writer's change as this save's baseline");
  });

  test('line endings changed while the upload is under way stay unsaved, and are written by the next save', () async {
    final source = SlowFile();
    final doc = EditorDocument.fromBytes(source, source.bytes);
    addTearDown(doc.dispose);
    doc.controller.text = 'mine\n';
    final saving = doc.save();
    await source.wrote.future;
    doc.setLineBreak(EditorLineBreak.crlf);
    source.release.complete();
    await saving;
    expect(utf8.decode(source.writes.single), 'mine\n');
    expect(doc.modified, isTrue, reason: 'the file on the host is LF but the open tab marked CRLF as saved');
    expect(doc.encodingChanged, isTrue);
    expect(doc.lineBreak, EditorLineBreak.crlf);
    await doc.save();
    expect(utf8.decode(source.writes.last), 'mine\r\n');
    expect(doc.modified, isFalse);
  });

  test('an encoding picked while the upload is under way stays unsaved', () async {
    final source = SlowFile();
    final doc = EditorDocument.fromBytes(source, source.bytes);
    addTearDown(doc.dispose);
    doc.controller.text = 'mine\n';
    final saving = doc.save();
    await source.wrote.future;
    doc.saveWith(EditorEncoding.utf16le);
    source.release.complete();
    await saving;
    expect(doc.modified, isTrue);
    // Don't save puts back what was written: UTF-8.
    doc.discardChanges();
    expect(doc.encoding, EditorEncoding.utf8);
    expect(doc.modified, isFalse);
  });

  testWidgets('Save and close keeps the tab open where an edit was typed while the save was under way', (tester) async {
    final source = SlowFile();
    await openEditorPage(tester, [source]);
    await openFile(tester, source);
    editorCode(tester).text = 'first edit\n';
    await tester.pump(const Duration(milliseconds: 150));
    await tester.tap(find.byKey(ValueKey('editor-tab-close-${source.identity}')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('editor-save-and-close')));
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump();
    expect(source.wrote.isCompleted, isTrue);
    editorCode(tester).text = 'later edit\n';
    await tester.pump(const Duration(milliseconds: 150));
    source.release.complete();
    await tester.pumpAndSettle();
    expect(utf8.decode(source.writes.single), 'first edit\n');
    expect(find.byType(TextEditorScreen), findsOneWidget, reason: 'the editor closed with the later edit still unwritten');
    expect(editorCode(tester).text, 'later edit\n');
    // Closed again with nothing typed during the save: it goes.
    await tester.tap(find.byKey(ValueKey('editor-tab-close-${source.identity}')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('editor-save-and-close')));
    await tester.pumpAndSettle();
    expect(utf8.decode(source.writes.last), 'later edit\n');
    expect(find.byType(TextEditorScreen), findsNothing);
    await tester.pump(const Duration(seconds: 3));
  });

  testWidgets('closing every tab with Save keeps the editor open where an edit was typed during a save', (tester) async {
    final source = SlowFile();
    final other = FakeEditorSource('/other.txt', text: 'other\n');
    await openEditorPage(tester, [source, other]);
    await openFile(tester, other);
    editorCode(tester).text = 'other edit\n';
    await openFile(tester, source);
    editorCode(tester).text = 'first edit\n';
    await tester.pump(const Duration(milliseconds: 150));
    await tester.tap(find.byKey(const ValueKey('editor-close')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('editor-save-and-close')));
    for (var i = 0; i < 10 && !source.wrote.isCompleted; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(utf8.decode(other.writes.single), 'other edit\n');
    expect(source.wrote.isCompleted, isTrue);
    await tester.pump();
    editorCode(tester).text = 'later edit\n';
    await tester.pump(const Duration(milliseconds: 150));
    source.release.complete();
    await tester.pumpAndSettle();
    expect(utf8.decode(source.writes.single), 'first edit\n');
    expect(find.byType(TextEditorScreen), findsOneWidget, reason: 'the editor closed with the later edit still unwritten');
    expect(editorCode(tester).text, 'later edit\n');
    await tester.pump(const Duration(seconds: 3));
  });

  testWidgets('a tab closed with Save for a 13th file is saved as every save is: a change on its host asks first',
      (tester) async {
    final files = [for (var i = 1; i <= 13; i++) FakeEditorSource('/srv/f$i.conf', text: 'file $i\n')];
    await openEditorPage(tester, files);
    for (final f in files.take(12)) {
      await openFile(tester, f);
      if (f == files[4]) {
        editorCode(tester).text = 'mine\n';
        await tester.pump(const Duration(milliseconds: 150));
      }
    }
    files[4].changedElsewhere('theirs\n');
    Future<void> closeFiveFor13th() async {
      await openFile(tester, files.last);
      await tester.tap(find.byKey(ValueKey('editor-close-pick-${files[4].identity}')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('editor-close-and-open')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('editor-save-and-close')));
      await tester.pumpAndSettle();
    }

    await closeFiveFor13th();
    expect(find.byKey(const ValueKey('editor-conflict-save')), findsOneWidget,
        reason: "the colleague's change was overwritten without the question every other save asks");
    expect(files[4].writes, isEmpty);
    // Cancel: nothing written, the tab stays, the 13th file does not open.
    await tester.tap(find.text(lookupAppLocalizations(const Locale('en')).cancel).last);
    await tester.pumpAndSettle();
    expect(files[4].writes, isEmpty);
    expect(files[4].bytes, utf8.encode('theirs\n'));
    final ws = ProviderScope.containerOf(tester.element(find.byType(TextEditorScreen))).read(editorWorkspaceProvider);
    List<String> open() => [for (final d in ws.docs) d.source.path];
    expect(open(), contains('/srv/f5.conf'));
    expect(open(), isNot(contains('/srv/f13.conf')));
    // Save anyway: written, closed, and the 13th file opens in its place.
    await closeFiveFor13th();
    await tester.tap(find.byKey(const ValueKey('editor-conflict-save')));
    await tester.pumpAndSettle();
    expect(utf8.decode(files[4].writes.single), 'mine\n');
    expect(open(), isNot(contains('/srv/f5.conf')));
    expect(editorCode(tester).text, 'file 13\n');
    await tester.pump(const Duration(seconds: 3));
  });

  // A save that met a change on the host, answered Reload, with something
  // typed while the file was read and Save chosen for it: the typed text was
  // written at once, over whatever the host held by then, unchecked.
  testWidgets('typed during the Reload a save conflict asked for, then saved: a change on the host after that read asks again',
      (tester) async {
    final source = DelayedReload();
    await openEditorPage(tester, [source]);
    await openFile(tester, source);
    editorCode(tester).text = 'mine';
    await tester.pump(const Duration(milliseconds: 150));
    source
      ..changedElsewhere('theirs')
      ..holdRead = true;
    await tester.tap(find.byKey(const ValueKey('editor-save')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('editor-conflict-reload')));
    await tester.pumpAndSettle();
    expect(source.reading.isCompleted, isTrue);
    editorCode(tester).text = 'mine, and more';
    await tester.pump(const Duration(milliseconds: 150));
    source.finish.complete();
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('editor-save-and-close')), findsOneWidget,
        reason: 'asked whether to save what was typed while the file was read');
    // Someone else changes the file again once it was read.
    source.changedElsewhere('theirs, newer');
    await tester.tap(find.byKey(const ValueKey('editor-save-and-close')));
    await tester.pumpAndSettle();
    expect(source.writes, isEmpty, reason: 'a change made on the host after the Reload read it was written over unseen');
    expect(find.byKey(const ValueKey('editor-conflict-save')), findsOneWidget);
    // Save anyway now: what was typed is written.
    await tester.tap(find.byKey(const ValueKey('editor-conflict-save')));
    await tester.pumpAndSettle();
    expect(utf8.decode(source.writes.single), 'mine, and more');
    await tester.pump(const Duration(seconds: 3));
  });

  testWidgets('typed during the Reload a save conflict asked for, then saved: with no change after that read it is written',
      (tester) async {
    final source = DelayedReload();
    await openEditorPage(tester, [source]);
    await openFile(tester, source);
    editorCode(tester).text = 'mine';
    await tester.pump(const Duration(milliseconds: 150));
    source
      ..changedElsewhere('theirs')
      ..holdRead = true;
    await tester.tap(find.byKey(const ValueKey('editor-save')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('editor-conflict-reload')));
    await tester.pumpAndSettle();
    editorCode(tester).text = 'mine, and more';
    await tester.pump(const Duration(milliseconds: 150));
    source.finish.complete();
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('editor-save-and-close')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('editor-conflict-save')), findsNothing,
        reason: 'the change the person was told about is not asked about twice');
    expect(utf8.decode(source.writes.single), 'mine, and more');
    // The next save is checked against what was written.
    source.holdRead = false;
    editorCode(tester).text = 'mine, once more';
    await tester.pump(const Duration(milliseconds: 150));
    await tester.tap(find.byKey(const ValueKey('editor-save')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('editor-conflict-save')), findsNothing);
    expect(utf8.decode(source.writes.last), 'mine, once more');
    await tester.pump(const Duration(seconds: 3));
  });

  // A tab closed while its Reload read the file: the read ended on a tab let
  // go, asked "Save changes?" about a file no longer open, and could write it.
  testWidgets('a tab closed while its Reload reads is not asked about, read into or written afterwards', (tester) async {
    final source = DelayedReload();
    final other = FakeEditorSource('/other.txt', text: 'other\n');
    await openEditorPage(tester, [source, other]);
    await openFile(tester, other);
    await openFile(tester, source);
    final en = lookupAppLocalizations(const Locale('en'));
    source.holdRead = true;
    await tester.tap(find.byKey(const ValueKey('editor-more')));
    await tester.pumpAndSettle();
    await tester.tap(find.text(en.textEditorReload));
    await tester.pumpAndSettle();
    editorCode(tester).text = 'typed while reading';
    await tester.pump(const Duration(milliseconds: 150));
    await tester.tap(find.byKey(ValueKey('editor-tab-close-${source.identity}')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('editor-dont-save')));
    await tester.pumpAndSettle();
    final ws = ProviderScope.containerOf(tester.element(find.byType(TextEditorScreen))).read(editorWorkspaceProvider);
    expect([for (final d in ws.docs) d.source.path], ['/other.txt']);
    source.finish.complete();
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.byKey(const ValueKey('editor-dont-save')), findsNothing,
        reason: 'asked "Save changes?" about a tab that was closed');
    expect(source.writes, isEmpty);
    expect(editorCode(tester).text, 'other\n');
    await tester.pump(const Duration(seconds: 3));
  });

  test('a save or a look at who may write it that ends after the tab was let go touches nothing', () async {
    final source = SlowFile();
    final doc = EditorDocument.fromBytes(source, source.bytes);
    var told = 0;
    doc.addListener(() => told++);
    doc.controller.text = 'mine\n';
    final saving = doc.save();
    await source.wrote.future;
    told = 0;
    doc.dispose();
    source.release.complete();
    await saving;
    await doc.loadAccess();
    doc.takeReload((text: 'theirs\n', decoded: null, baseline: null));
    expect(told, 0);
  });

  test('a save with no other writer leaves nothing to ask about at the next one', () async {
    final source = SlowFile();
    final doc = EditorDocument.fromBytes(source, source.bytes);
    addTearDown(doc.dispose);
    doc.controller.text = 'mine\n';
    source.release.complete();
    await doc.save();
    expect(doc.hostChangedAfterSave, isFalse);
    expect(await doc.changedOnHost(), isFalse);
    // A host that cannot hash the file: told apart by its size and time.
    source.hashes = false;
    expect(await doc.changedOnHost(), isFalse);
    source.changedElsewhere('theirs, longer\n');
    expect(await doc.changedOnHost(), isTrue);
  });

  testWidgets('a queued second save does not crash when the editor unmounts while save 1 is in flight', (tester) async {
    final source = SlowFile();
    await openEditorPage(tester, [source]);
    await openFile(tester, source);
    editorCode(tester).text = 'first\n';
    await tester.pump(const Duration(milliseconds: 150));

    // Start save 1 (blocks on source.release).
    await tester.tap(find.byKey(const ValueKey('editor-save')));
    for (var i = 0; i < 12 && !source.wrote.isCompleted; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(source.wrote.isCompleted, isTrue);

    // Type a newer edit and queue save 2 via Ctrl+S while save 1 is in flight.
    editorCode(tester).text = 'second\n';
    await tester.pump(const Duration(milliseconds: 150));
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.keyS);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.keyS);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();

    // Minimize the editor while keeping the workspace (and doc) alive.
    await tester.tap(find.byKey(const ValueKey('editor-minimize')));
    await tester.pumpAndSettle();
    expect(find.byType(TextEditorScreen), findsNothing);

    source.release.complete();
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
  });
}
