import 'dart:convert';
import 'dart:typed_data';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/providers/sftp_sessions_provider.dart';
import 'package:zestssh/ui/screens/editor/editor_source.dart';
import 'package:zestssh/ui/screens/editor/editor_workspace.dart';

import '../../helpers/phone_sftp_harness.dart';

/// An editor tab of a host's file outlives the files screen it was opened
/// from. That screen closes the file services it opened as it goes, so the
/// tab's own goes with it (reported on 5.2.0: both tabs Disconnected,
/// Save said "SFTP not open", and Reconnect did nothing, as it asked the gone
/// screen's ref). Reconnect and Save now take a file service on the host's
/// live session. Made-up hosts only.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  Future<SftpEditorSource> openNotesThenLeave(WidgetTester tester) async {
    final files = await pumpPhoneSftp(tester);
    await tester.tap(find.byKey(const ValueKey('sftp-phone-row-deploy.sh')));
    await tester.pump(const Duration(milliseconds: 400));
    await settlePhoneSftp(tester);
    final c = files.container;
    final doc = c.read(editorWorkspaceProvider).docs.singleWhere((d) => d.source.path == '/srv/app/deploy.sh');
    final source = doc.source as SftpEditorSource;
    // The files screen goes, and the file service it held is closed and
    // dropped as the screen drops one it opened.
    await tester.pumpWidget(UncontrolledProviderScope(container: c, child: const SizedBox()));
    final held = c.read(sftpSessionsProvider)['s1']!;
    expect(identical(held, source.service), isTrue, reason: "the tab holds the pane's file service");
    await tester.runAsync(() => held.close());
    c.read(sftpSessionsProvider.notifier).unregister('s1', only: held);
    expect(source.isConnected, isFalse);
    return source;
  }

  testWidgets("Reconnect after the files screen went: a live file service on the session's connection, kept for it",
      (tester) async {
    final source = await openNotesThenLeave(tester);
    final ok = await tester.runAsync(source.reconnect);
    expect(ok, isTrue);
    expect(source.isConnected, isTrue);
  });

  testWidgets('Save after the files screen went saves, with no Reconnect pressed first', (tester) async {
    late PhoneSftp files;
    final source = await () async {
      files = await pumpPhoneSftp(tester);
      await tester.tap(find.byKey(const ValueKey('sftp-phone-row-deploy.sh')));
      await tester.pump(const Duration(milliseconds: 400));
      await settlePhoneSftp(tester);
      final c = files.container;
      final s = c.read(editorWorkspaceProvider).docs.singleWhere((d) => d.source.path == '/srv/app/deploy.sh').source
          as SftpEditorSource;
      await tester.pumpWidget(UncontrolledProviderScope(container: c, child: const SizedBox()));
      final held = c.read(sftpSessionsProvider)['s1']!;
      await tester.runAsync(() => held.close());
      c.read(sftpSessionsProvider.notifier).unregister('s1', only: held);
      return s;
    }();
    await tester.runAsync(() => source.write(Uint8List.fromList(utf8.encode('changed on the phone\n'))));
    expect(utf8.decode(files.web.files['/srv/app/deploy.sh']!.bytes), 'changed on the phone\n');
  });

  testWidgets('version() and read() reconnect after the files screen went so server-side edits are detected',
      (tester) async {
    late PhoneSftp files;
    final source = await () async {
      files = await pumpPhoneSftp(tester);
      await tester.tap(find.byKey(const ValueKey('sftp-phone-row-deploy.sh')));
      await tester.pump(const Duration(milliseconds: 400));
      await settlePhoneSftp(tester);
      final c = files.container;
      final s = c.read(editorWorkspaceProvider).docs.singleWhere((d) => d.source.path == '/srv/app/deploy.sh').source
          as SftpEditorSource;
      await tester.pumpWidget(UncontrolledProviderScope(container: c, child: const SizedBox()));
      final held = c.read(sftpSessionsProvider)['s1']!;
      await tester.runAsync(() => held.close());
      c.read(sftpSessionsProvider.notifier).unregister('s1', only: held);
      return s;
    }();
    // Someone else edits the file on the server while the old SFTP handle is closed.
    files.web.files['/srv/app/deploy.sh']!.bytes = Uint8List.fromList(utf8.encode('edited on server\n'));
    final ver = await tester.runAsync(source.version);
    expect(ver, isNotNull, reason: 'version() must reconnect instead of returning null and skipping conflict detection');
    final bytes = await tester.runAsync(source.read);
    expect(utf8.decode(bytes!), 'edited on server\n');
  });

  testWidgets('a file of no known language (notes.txt) opens and is typed in with no error from the highlighter',
      (tester) async {
    final files = await pumpPhoneSftp(tester);
    await tester.tap(find.byKey(const ValueKey('sftp-phone-row-notes.txt')));
    await tester.pump(const Duration(milliseconds: 400));
    await settlePhoneSftp(tester);
    expect(files.container.read(editorWorkspaceProvider).docs.where((d) => d.source.path == '/srv/app/notes.txt'),
        hasLength(1));
    await settlePhoneSftp(tester, rounds: 12);
    expect(tester.takeException(), isNull);
  });
}
