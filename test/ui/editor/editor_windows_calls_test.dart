import 'dart:convert';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/l10n/l10n_global.dart';
import 'package:zestssh/ui/screens/editor/editor_document.dart';
import 'package:zestssh/ui/screens/editor/editor_reply.dart';
import 'package:zestssh/ui/screens/editor/editor_windows.dart';

import '../../helpers/fake_editor_source.dart';

/// The windows' plugin as the main window sees it: the windows opened and what each was handed.
class _Backend implements EditorWindowBackend {
  final open = <int>[];
  final editKeys = <int, String>{};
  int _next = 7;

  @override
  Future<int> createWindow(String payload) async {
    final id = _next++;
    editKeys[id] = (jsonDecode(payload) as Map)['editKey'] as String;
    open.add(id);
    return id;
  }

  @override
  Future<void> place(int id, Rect frame, String title) async {}
  @override
  Future<void> focus(int id) async {}
  @override
  Future<Object?> invoke(int id, String method, [Object? arguments]) async => 'ok';
  @override
  Future<List<int>> windowIds() async => List.of(open);
  @override
  Future<void> close(int id) async => open.remove(id);
}

/// What the main window answers the editor's windows of their own: only a window it opened, about a tab
/// only the window that has it, and while the app is locked nothing is saved, read, kept or moved for
/// one. Any window of the app's can call the main window by its number, so the number a call comes from
/// is the only thing that says which window asks. Files and hosts are made up.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Backend backend;
  final windows = EditorWindows.instance;

  setUp(() {
    L10nGlobal.update(lookupAppLocalizations(const Locale('en')));
    backend = _Backend();
    windows
      ..reset()
      ..backend = backend
      ..profile = () => null;
  });
  tearDown(() {
    windows
      ..reset()
      ..backend = const PluginEditorWindowBackend()
      ..locked = () => false;
  });

  /// [source] popped out to a window of its own: its window's id and its tab's key.
  Future<(int, String)> popOut(FakeEditorSource source) async {
    final doc = EditorDocument.fromBytes(source, source.bytes);
    addTearDown(doc.dispose);
    expect(await windows.send(doc), EditorMoveResult.moved);
    final id = backend.open.last;
    return (id, backend.editKeys[id]!);
  }

  String save(String key, String text) => jsonEncode({'editKey': key, 'content': text});
  String move(FakeEditorSource source, String key) {
    final doc = EditorDocument.fromBytes(source, source.bytes);
    addTearDown(doc.dispose);
    return jsonEncode({'tab': EditorTabSnapshot.of(doc, editKey: key).toJson(), 'to': -1});
  }

  test('a tab is answered about only to the window that has it; a window it did not open is answered nothing',
      () async {
    final a = FakeEditorSource('/etc/app/a.conf', text: 'db_host=10.50.0.21\n');
    final b = FakeEditorSource('/etc/app/b.conf', text: 'b\n');
    final (idA, keyA) = await popOut(a);
    final (idB, _) = await popOut(b);
    const stranger = 99;

    // Its first tab, with its text: to its own window only.
    expect(await windows.handle('editorInit', keyA, stranger), '');
    expect(await windows.handle('editorInit', keyA, idB), '');
    expect(await windows.handle('editorInit', keyA, idA), contains('db_host=10.50.0.21'));

    // Saved, read again, closed or moved by another window: nothing happens to it.
    for (final from in [idB, stranger]) {
      final answer = await windows.handle('editorSave', save(keyA, 'planted\n'), from);
      expect(() => EditorReply.readSave(answer), throwsA(isA<EditorFailure>()));
    }
    expect(a.writes, isEmpty, reason: 'nothing written through another window');
    final reread = await windows.handle('editorReload', keyA, idB);
    expect(() => EditorReply.readReload(reread), throwsA(isA<EditorFailure>()));
    expect(reread, isNot(contains('db_host')));
    expect(await windows.handle('editorMove', move(a, keyA), idB), EditorMoveResult.failed.name);
    expect(await windows.handle('editorDraggedOut', move(a, keyA), idB), EditorMoveResult.failed.name);
    expect(await windows.handle('editorDraggedOut', move(a, keyA), stranger), '');
    expect(backend.open, [idA, idB], reason: 'no window opened for it');
    expect(await windows.handle('editorClosed', keyA, idB), '');
    expect(windows.bridge(keyA), isNotNull, reason: 'not forgotten for another window');
    expect(await windows.handle('editorTargets', null, stranger), '');

    // Its own window: saved.
    EditorReply.readSave(await windows.handle('editorSave', save(keyA, 'db_host=10.50.0.22\n'), idA));
    expect(utf8.decode(a.writes.single), 'db_host=10.50.0.22\n');
    // A call that is not a string is no call, never a crash.
    expect(await windows.handle('editorReload', 42, idA), isNot(contains('content')));
    expect(await windows.handle('editorSave', 42, idA), contains('EW-BAD-SAVE'));
  });

  test('while the app is locked nothing is saved, read, kept or moved for a window; its first tab and a tab it '
      'closes are still answered', () async {
    final a = FakeEditorSource('/etc/app/a.conf', text: 'db_host=10.50.0.21\n');
    final (idA, keyA) = await popOut(a);
    windows.locked = () => true;

    final saved = await windows.handle('editorSave', save(keyA, 'typed under the cover\n'), idA);
    expect(() => EditorReply.readSave(saved), throwsA(isA<EditorFailure>().having((e) => e.said, 'said', 'ZestSSH is locked')));
    expect(a.writes, isEmpty);
    expect(await windows.handle('editorReload', keyA, idA), contains('EW-LOCKED'));
    expect(await windows.handle('editorVersion', keyA, idA), '');
    expect(await windows.handle('editorMove', move(a, keyA), idA), EditorMoveResult.refused.name);
    expect(await windows.handle('editorDraggedOut', move(a, keyA), idA), EditorMoveResult.refused.name);
    expect(await windows.handle('editorTargets', null, idA), '[]');
    expect(backend.open, [idA]);
    expect(await windows.handle('editorDraft', jsonEncode({'op': 'read', 'identity': a.identity}), idA), '');

    // Opened just before the lock: its first tab, under its cover.
    expect(await windows.handle('editorInit', keyA, idA), contains('db_host'));
    expect(await windows.handle('editorRecordingState', null, idA), isNotEmpty);

    windows.locked = () => false;
    EditorReply.readSave(await windows.handle('editorSave', save(keyA, 'after the unlock\n'), idA));
    expect(a.writes, hasLength(1));
    windows.locked = () => true;
    expect(await windows.handle('editorClosed', keyA, idA), '');
    expect(windows.bridge(keyA), isNull, reason: 'a tab closed is forgotten, locked or not');
  });
}
