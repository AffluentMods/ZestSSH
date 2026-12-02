import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/widgets.dart' show Locale;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xterm/xterm.dart' show Terminal;
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/script_recorder/script_recordings.dart';
import 'package:zestssh/features/scripting/saved_scripts.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/l10n/l10n_global.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/security_providers.dart';
import 'package:zestssh/providers/terminal_providers.dart';
import 'package:zestssh/services/ssh_service.dart';

class _Sessions extends ActiveSessionsNotifier {
  _Sessions(super.ref);

  void set(Map<String, SessionState> s) => state = s;
}

class _Lock extends StateNotifier<bool> implements AppLockNotifier {
  _Lock() : super(false);

  void set(bool locked) => state = locked;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Shell extends ShellService {
  _Shell({this.encrypted = true});

  final bool encrypted;

  @override
  Future<void> connect() async {}
  @override
  Future<void> disconnect() async {}
  @override
  Stream<Uint8List> get stdout => const Stream.empty();
  @override
  Stream<Uint8List> get stderr => const Stream.empty();
  @override
  void write(Uint8List data) {}
  @override
  void resize(int width, int height) {}
  @override
  bool get isConnected => true;
  @override
  Stream<bool> get connectionState => const Stream.empty();
  @override
  bool get exitedCleanly => false;
  @override
  bool get isEncryptedSsh => encrypted;
}

/// Record as script (5.0), the recordings of the app's sessions: which sessions may be recorded,
/// what a recording becomes (a draft in Scripts, marked as recorded, never a script), and how it
/// ends: stopped, discarded, its session ended, its caps, ZestSSH locking (a pause), and a change of
/// profile (discarded, never kept in the next person's Scripts).
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late AppDatabase tree;
  late ProviderContainer container;
  late _Lock lock;
  final notices = <ScriptRecordingEnd>[];
  const prompt = r'deploy@web-01:~$ ';

  setUp(() async {
    SharedPreferences.setMockInitialValues(const {});
    final prefs = await SharedPreferences.getInstance();
    L10nGlobal.update(lookupAppLocalizations(const Locale('en')));
    notices.clear();
    lock = _Lock();
    tree = AppDatabase.forTesting(NativeDatabase.memory());
    container = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      activeSessionsProvider.overrideWith(_Sessions.new),
      isAppLockedProvider.overrideWith((ref) => lock),
      scriptRecordingNoticeProvider.overrideWithValue(notices.add),
    ]);
    container.read(databaseSessionProvider.notifier).seed(tree);
    final at = DateTime(2026, 11, 24);
    for (final (id, protocol) in [('h1', 'ssh'), ('h-telnet', 'telnet')]) {
      await tree.into(tree.connections).insert(ConnectionsCompanion.insert(
          id: id, label: id == 'h1' ? 'web-01' : 'switch-01', host: '10.50.0.11', protocol: Value(protocol),
          createdAt: at, updatedAt: at));
    }
  });

  tearDown(() async {
    container.dispose();
    await tree.close();
  });

  ScriptRecordings recordings() => container.read(scriptRecordingsProvider.notifier);

  Terminal session(String id, {String host = 'h1', bool encrypted = true, SessionStatus status = SessionStatus.connected}) {
    final terminal = Terminal()..write(prompt);
    final s = SessionState(
      status: status,
      connectionId: host,
      connectionLabel: 'web-01',
      host: '10.50.0.11',
      port: 22,
      username: 'deploy',
      session: TerminalSession(id: id, connectionId: host, terminal: terminal, shell: _Shell(encrypted: encrypted), startedAt: DateTime(2026, 11, 24, 9)),
    );
    final sessions = container.read(activeSessionsProvider.notifier) as _Sessions;
    sessions.set({...container.read(activeSessionsProvider), id: s});
    return terminal;
  }

  /// [line] typed into [t] key by key, echoed as a shell at its prompt does, then Enter and the next
  /// prompt.
  void typeLine(String id, Terminal t, String line, {bool echo = true}) {
    for (final c in line.split('')) {
      recordings().typed(id, c, () => TerminalRecorderScreen(t));
      if (echo) {
        t.write(c);
        recordings().output(id, c);
      }
    }
    recordings().typed(id, '\r', () => TerminalRecorderScreen(t));
    t.write('\r\n');
    recordings().output(id, '\r\n');
  }

  void showPrompt(String id, Terminal t, [String text = prompt]) {
    t.write(text);
    recordings().output(id, text);
  }

  test('a session to a personal saved SSH host may be recorded; Telnet, a quick connection and one not '
      'connected may not', () async {
    session('s1');
    session('s2', host: 'h-telnet', encrypted: false);
    session('s3', host: 'quick_10.50.0.12');
    session('s4', status: SessionStatus.disconnected);
    expect(await recordings().refusal('s1'), isNull);
    expect(await recordings().refusal('s2'), ScriptRecordingRefusal.notHere);
    expect(await recordings().refusal('s3'), ScriptRecordingRefusal.notHere);
    expect(await recordings().refusal('s4'), ScriptRecordingRefusal.notConnected);
    expect(await recordings().start('s2'), isFalse);
    lock.set(true);
    expect(await recordings().refusal('s1'), ScriptRecordingRefusal.locked);
    expect(await recordings().start('s1'), isFalse, reason: 'not while ZestSSH is locked');
  });

  test('stopped: a draft in Scripts, marked as recorded, with no password in it; never a script', () async {
    final t = session('s1');
    expect(await recordings().start('s1'), isTrue);
    expect(container.read(scriptRecordingsProvider)['s1']?.hostName, 'web-01');
    typeLine('s1', t, 'sudo -k; sudo true');
    showPrompt('s1', t, '[sudo] password for deploy: ');
    typeLine('s1', t, 'hunter2-secret', echo: false);
    showPrompt('s1', t);
    typeLine('s1', t, 'whoami');
    showPrompt('s1', t);
    expect(container.read(scriptRecordingsProvider)['s1']?.lines, 3);
    final end = (await recordings().stop('s1'))!;
    expect(end.reason, ScriptRecordingEndReason.stopped);
    expect(end.secrets, 1);
    expect(end.source, isNot(contains('hunter2')));
    expect(end.source, contains('await s.send(zest.secret("saved password 1"));'));
    final drafts = await tree.scriptsDao.getDrafts();
    expect(drafts.single.id, end.draftId);
    expect(drafts.single.proposedBy, kRecordedDraftBy);
    expect(scriptDraftWasRecorded(drafts.single.proposedBy), isTrue);
    expect(drafts.single.source, isNot(contains('hunter2')));
    expect(await tree.scriptsDao.watchAll().first, isEmpty, reason: 'a draft is never a script until saved');
    expect(container.read(scriptRecordingsProvider), isEmpty);
    expect(recordings().recording('s1'), isFalse);
  });

  test('nothing typed: nothing kept', () async {
    session('s1');
    await recordings().start('s1');
    final end = (await recordings().stop('s1'))!;
    expect(end.source, isNull);
    expect(await tree.scriptsDao.getDrafts(), isEmpty);
  });

  test('discarded: nothing kept', () async {
    final t = session('s1');
    await recordings().start('s1');
    typeLine('s1', t, 'uptime');
    recordings().discard('s1');
    expect(recordings().recording('s1'), isFalse);
    expect(await tree.scriptsDao.getDrafts(), isEmpty);
  });

  test('its session ends: kept as a draft, and the person is told', () async {
    final t = session('s1');
    await recordings().start('s1');
    typeLine('s1', t, 'uptime');
    (container.read(activeSessionsProvider.notifier) as _Sessions).set({});
    await pumpEventQueue();
    expect(notices.single.reason, ScriptRecordingEndReason.sessionEnded);
    expect(notices.single.draftId, isNotNull);
    expect((await tree.scriptsDao.getDrafts()).single.source, contains('await s.send("uptime\\n");'));
  });

  test('ZestSSH locks: the recording pauses (nothing typed is followed); a session that ended meanwhile is kept '
      'once it is open again', () async {
    final t = session('s1');
    await recordings().start('s1');
    typeLine('s1', t, 'uptime');
    lock.set(true);
    expect(container.read(scriptRecordingsProvider)['s1']?.paused, isTrue);
    showPrompt('s1', t);
    typeLine('s1', t, 'ls');
    (container.read(activeSessionsProvider.notifier) as _Sessions).set({});
    await pumpEventQueue();
    expect(notices, isEmpty, reason: 'nothing is kept while ZestSSH is locked');
    lock.set(false);
    await pumpEventQueue();
    expect(notices.single.reason, ScriptRecordingEndReason.sessionEnded);
    final source = notices.single.source!;
    expect(source, contains('uptime'));
    expect(source, isNot(contains('"ls')), reason: 'typed while locked: not followed');
  });

  test('the most lines: it stops by itself, kept, and says so', () async {
    final t = session('s1');
    await recordings().start('s1');
    for (var i = 0; i < kRecordingMaxLines; i++) {
      typeLine('s1', t, 'echo $i');
      showPrompt('s1', t);
    }
    await pumpEventQueue();
    expect(recordings().recording('s1'), isFalse);
    expect(notices.single.reason, ScriptRecordingEndReason.lineCap);
    expect(notices.single.draftId, isNotNull);
  });

  test('Scripts full of drafts: not kept, said, and the text still there to copy', () async {
    final at = DateTime(2026, 11, 24);
    for (var i = 0; i < kScriptDraftsKept; i++) {
      await tree.scriptsDao.insertDraft(ScriptDraftsCompanion.insert(
          id: 'd$i', name: 'Disk $i', source: 'zest.log("x")', proposedBy: 'Claude Code', createdAt: at));
    }
    final t = session('s1');
    await recordings().start('s1');
    typeLine('s1', t, 'uptime');
    final end = (await recordings().stop('s1'))!;
    expect(end.draftId, isNull);
    expect(end.draftsFull, isTrue);
    expect(end.source, contains('uptime'));
    expect(await tree.scriptsDao.countDrafts(), kScriptDraftsKept);
  });

  test('a change of profile discards every recording, before the sessions end', () async {
    final t = session('s1');
    await recordings().start('s1');
    typeLine('s1', t, 'uptime');
    recordings().discardAll();
    (container.read(activeSessionsProvider.notifier) as _Sessions).set({});
    await pumpEventQueue();
    expect(notices, isEmpty);
    expect(await tree.scriptsDao.getDrafts(), isEmpty);
    // The change of profile does so, before it ends the sessions.
    final source = File('lib/providers/profile_providers.dart').readAsStringSync();
    final body = source.substring(source.indexOf('Future<void> _stopWhatRuns()'), source.indexOf('Future<void> _flip('));
    final discard = body.indexOf('scriptRecordingsProvider.notifier).discardAll()');
    expect(discard, greaterThan(0));
    expect(discard, lessThan(body.indexOf('endAllSessions()')));
  });

  test('a saved password typed for the person into a recorded session: its line is a secret', () async {
    final t = session('s1');
    await recordings().start('s1');
    showPrompt('s1', t, 'Password: ');
    recordings().typedSecret('s1', () => TerminalRecorderScreen(t));
    recordings().typed('s1', '\r', () => TerminalRecorderScreen(t));
    final end = (await recordings().stop('s1'))!;
    expect(end.secrets, 1);
  });
}
