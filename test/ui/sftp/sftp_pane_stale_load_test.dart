import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/l10n/l10n_global.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/ui/screens/sftp/widgets/pane_file_source.dart';
import 'package:zestssh/ui/screens/sftp/widgets/sftp_pane.dart';
import 'package:zestssh/ui/screens/sftp/widgets/sftp_pane_source.dart';

class _DelayedFs extends Fake implements PaneFileSource {
  _DelayedFs(this.sourceId);

  @override
  final String sourceId;

  @override
  Future<String> homeDirectory() async => '/srv';

  @override
  String parentOf(String path) => '/';

  @override
  String join(String parent, String child) =>
      parent.endsWith('/') ? '$parent$child' : '$parent/$child';

  @override
  Future<PaneFreeSpace?> freeSpace(String path) async => null;

  @override
  bool sharesBackendWith(PaneFileSource other) => identical(this, other);

  final Map<String, Completer<List<PaneFileEntry>>> gates = {};
  final Map<String, List<PaneFileEntry>> files = {};

  @override
  Future<List<PaneFileEntry>> list(String path, {bool includeHidden = false}) {
    final gate = gates[path];
    if (gate != null) return gate.future;
    return Future.value(List<PaneFileEntry>.from(files[path] ?? const []));
  }
}

PaneFileEntry _file(String path, String name) => PaneFileEntry(
      name: name,
      path: path,
      isDirectory: false,
      size: 12,
      modifiedAt: DateTime(2026, 10, 1),
    );

void main() {
  final en = lookupAppLocalizations(const Locale('en'));
  setUp(() => L10nGlobal.update(en));
  tearDown(() => L10nGlobal.update(en));

  testWidgets('a slow directory listing that finishes late does not overwrite a newer folder', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final fs = _DelayedFs('remote:host-1');
    final slowGate = Completer<List<PaneFileEntry>>();
    fs.files['/srv'] = [_file('/srv/home.txt', 'home.txt')];
    fs.files['/fast'] = [_file('/fast/fast.txt', 'fast.txt')];
    fs.gates['/slow'] = slowGate;

    final paneKey = GlobalKey<SftpPaneState>();
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(ProviderScope(
      overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('en'),
        home: Scaffold(
          body: SftpPane(
            key: paneKey,
            source: fs,
            sourceDescriptor: const LocalPaneSource(),
            paneSide: 0,
            onInterPaneDrop: (_, _) {},
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.text('home.txt'), findsOneWidget);

    // Navigate to /slow (does not finish yet), then immediately to /fast.
    final slowNav = paneKey.currentState!.navigateTo('/slow');
    await tester.pump();
    await paneKey.currentState!.navigateTo('/fast');
    await tester.pumpAndSettle();
    expect(find.text('fast.txt'), findsOneWidget);

    // Now /slow finishes late: its stale entries must NOT replace /fast.
    slowGate.complete([_file('/slow/stale.txt', 'stale.txt')]);
    await slowNav;
    await tester.pumpAndSettle();

    expect(find.text('fast.txt'), findsOneWidget, reason: 'newer folder entries must stay visible');
    expect(find.text('stale.txt'), findsNothing, reason: 'stale directory listing must be ignored');
  });
}
