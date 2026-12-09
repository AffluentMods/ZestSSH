// The local crash reports in the app: the notice at the start (once for what
// is marked new, never again), View with the report as it was written, Copy
// details, Save file and Report it (the saver and the form faked), and
// Settings' list with Delete, Delete all and Windows' minidump switch.

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:zestssh/features/notifications/models/app_notification.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/services/crash_report_file.dart';
import 'package:zestssh/services/crash_reports/crash_report_store.dart';
import 'package:zestssh/ui/widgets/crash_reports_view.dart';

void main() {
  final l10n = lookupAppLocalizations(const Locale('en'));
  late Directory root;
  late CrashReportStore store;
  late List<String> saved;
  late List<String> reported;
  String? copied;

  setUp(() {
    root = Directory.systemTemp.createTempSync('zest_crash_view_');
    store = CrashReportStore(Directory(p.join(root.path, CrashReport.folderName)));
    saved = [];
    reported = [];
    copied = null;
  });

  tearDown(() => root.deleteSync(recursive: true));

  CrashReportActions actions({bool withForm = true}) => CrashReportActions(
        save: (context, report) async => saved.add(report.name),
        report: withForm ? (context, report, text) => reported.add(text) : null,
      );

  void write(String kind, DateTime at, {String source = 'windows-runner'}) => store.write(
        CrashReport(
          fields: {
            'app': '5.0.1+327',
            'os': 'windows 10.0.26300',
            'arch': 'x86_64',
            'source': source,
            'time': '2026-12-02T15:04:05Z',
            'kind': kind,
          },
          frames: ['flutter_windows.dll+0x3a1f2c'],
          modules: ['flutter_windows.dll pdb=flutter_windows.dll.pdb:5E1A3C77B0D84E1B9A0C2D4E6F708192:1'],
        ),
        at: at,
      );

  Future<BuildContext> pumpApp(WidgetTester tester, {List<Override> overrides = const [], Widget? body}) async {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied = (call.arguments as Map)['text'] as String?;
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
    await tester.binding.setSurfaceSize(const Size(1280, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    late BuildContext context;
    await tester.pumpWidget(ProviderScope(
      overrides: overrides,
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('en'),
        home: Scaffold(body: Builder(builder: (c) {
          context = c;
          return body ?? const SizedBox();
        })),
      ),
    ));
    return context;
  }

  group('the notice at the start', () {
    testWidgets('said once for what is new, with View, Report it and Copy details; never again', (tester) async {
      write('EXCEPTION_ACCESS_VIOLATION', DateTime.utc(2026, 12, 2, 15, 4, 5));
      final context = await pumpApp(tester);
      final shown = <AppNotification>[];
      void tell() => tellNewCrashReports(
            store: store,
            l10n: l10n,
            show: shown.add,
            context: () => context,
            actions: actions(),
          );
      tell();
      expect(shown, hasLength(1));
      final notice = shown.single;
      expect(notice.title, l10n.crashReportNoticeTitle);
      expect(notice.body, l10n.crashReportNoticeBody(1));
      expect(notice.actionLabel, l10n.crashReportView);
      expect(notice.secondaryActionLabel, l10n.crashReportReportIt);
      expect(notice.details, store.list().single.text(), reason: 'Copy details: the report as written');
      expect(notice.detailsAsItIs, isTrue);
      expect(store.unseen(), isEmpty, reason: 'its .new is gone');
      expect(store.list(), hasLength(1), reason: 'the report stays');

      tell();
      expect(shown, hasLength(1), reason: 'not again');

      // View: the report as it was written.
      notice.onAction!();
      await tester.pumpAndSettle();
      final text = tester.widget<SelectableText>(find.byKey(const ValueKey('crash-report-text'))).data!;
      expect(text, store.list().single.text());
      expect(text, contains('pdb=flutter_windows.dll.pdb:5E1A3C77B0D84E1B9A0C2D4E6F708192:1'));

      // Copy details: as written, its build ids whole.
      await tester.tap(find.byKey(const ValueKey('crash-report-copy')));
      await tester.pump();
      expect(copied, store.list().single.text());
      await tester.pump(const Duration(seconds: 3));

      // Save file: the saver is given the report.
      await tester.tap(find.byKey(const ValueKey('crash-report-save')));
      await tester.pump();
      expect(saved, [store.list().single.name]);

      // Report it: the form, given the report's text.
      await tester.tap(find.byKey(const ValueKey('crash-report-report-it')));
      await tester.pumpAndSettle();
      expect(reported, [store.list().single.text()]);
      expect(find.byKey(const ValueKey('crash-report-text')), findsNothing, reason: 'the dialog gave way to the form');

      // The notice's own Report it.
      notice.onSecondaryAction!();
      expect(reported, hasLength(2));
    });

    testWidgets('several: one notice that names how many, and View lists them', (tester) async {
      write('EXCEPTION_ACCESS_VIOLATION', DateTime.utc(2026, 12, 1, 9));
      write('SIGSEGV', DateTime.utc(2026, 12, 2, 10));
      write('StateError', DateTime.utc(2026, 12, 2, 11), source: 'dart');
      final context = await pumpApp(tester);
      final shown = <AppNotification>[];
      tellNewCrashReports(store: store, l10n: l10n, show: shown.add, context: () => context, actions: actions());
      expect(shown, hasLength(1));
      expect(shown.single.body, l10n.crashReportNoticeBody(3));
      expect(shown.single.title, l10n.crashReportNoticeTitle, reason: 'a native crash among them');
      shown.single.onAction!();
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('crash-report-text')), findsNothing, reason: 'a list first');
      expect(find.textContaining(l10n.crashReportRowDetail('SIGSEGV', '5.0.1+327')), findsOneWidget);
      expect(find.textContaining(l10n.crashReportRowDetail('StateError', '5.0.1+327')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('crash-report-view-report-20261202T100000Z.txt')));
      await tester.pumpAndSettle();
      expect(tester.widget<SelectableText>(find.byKey(const ValueKey('crash-report-text'))).data, contains('kind: SIGSEGV'));
      await tester.tap(find.byKey(const ValueKey('crash-reports-back')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('crash-report-text')), findsNothing);
    });

    testWidgets('only the app\'s own Dart errors: it says the app ran into an error, not that it closed', (tester) async {
      write('StateError', DateTime.utc(2026, 12, 2, 11), source: 'dart');
      final context = await pumpApp(tester);
      final shown = <AppNotification>[];
      tellNewCrashReports(store: store, l10n: l10n, show: shown.add, context: () => context, actions: actions());
      expect(shown.single.title, l10n.crashReportNoticeErrorTitle);
    });

    testWidgets('a build with no support form has no Report it', (tester) async {
      write('SIGSEGV', DateTime.utc(2026, 12, 2, 10));
      final context = await pumpApp(tester);
      final shown = <AppNotification>[];
      tellNewCrashReports(
          store: store, l10n: l10n, show: shown.add, context: () => context, actions: actions(withForm: false));
      expect(shown.single.secondaryActionLabel, isNull);
      expect(shown.single.onSecondaryAction, isNull);
    });

    test('nothing new, nothing said', () {
      write('SIGSEGV', DateTime.utc(2026, 12, 2, 10));
      store.markSeen(store.unseen());
      final shown = <AppNotification>[];
      tellNewCrashReports(store: store, l10n: l10n, show: shown.add, context: () => null, actions: actions());
      expect(shown, isEmpty);
    });
  });

  group('Settings', () {
    testWidgets('the list: Delete one, then Delete all (asked first)', (tester) async {
      write('EXCEPTION_ACCESS_VIOLATION', DateTime.utc(2026, 12, 1, 9));
      write('SIGSEGV', DateTime.utc(2026, 12, 2, 10));
      write('SIGABRT', DateTime.utc(2026, 12, 2, 11));
      final context = await pumpApp(tester);
      showCrashReportsDialog(context, store: store, actions: actions(), manage: true);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('crash-report-row-report-20261201T090000Z.txt')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('crash-report-delete-report-20261201T090000Z.txt')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('crash-report-row-report-20261201T090000Z.txt')), findsNothing);
      expect(store.list(), hasLength(2));

      await tester.tap(find.byKey(const ValueKey('crash-reports-delete-all')));
      await tester.pumpAndSettle();
      expect(find.text(l10n.crashReportsDeleteAllTitle), findsOneWidget);
      expect(store.list(), hasLength(2), reason: 'not before the answer');
      // The question's own main button (the list's dialog has its own Report it key).
      await tester.tap(find.byKey(const ValueKey('zest-dialog-primary')).last);
      await tester.pumpAndSettle();
      expect(store.list(), isEmpty);
      expect(find.byKey(const ValueKey('crash-reports-none')), findsOneWidget);
    });

    testWidgets('an empty folder says so', (tester) async {
      final context = await pumpApp(tester);
      showCrashReportsDialog(context, store: store, actions: actions(), manage: true);
      await tester.pumpAndSettle();
      expect(find.text(l10n.crashReportsNone), findsOneWidget);
      expect(find.byKey(const ValueKey('crash-reports-delete-all')), findsNothing);
    });

    testWidgets('Windows\' minidump switch makes and removes the keep-dumps file', (tester) async {
      final marker = File(p.join(store.folder.path, CrashReport.keepDumpsFile));
      await pumpApp(
        tester,
        overrides: [crashReportStoreProvider.overrideWithValue(store)],
        body: KeepDumpsSwitch(builder: (value, onChanged) => Switch(value: value, onChanged: onChanged)),
      );
      expect(tester.widget<Switch>(find.byType(Switch)).value, isFalse);
      await tester.tap(find.byType(Switch));
      await tester.pump();
      expect(marker.existsSync(), isTrue);
      expect(tester.widget<Switch>(find.byType(Switch)).value, isTrue);
      await tester.tap(find.byType(Switch));
      await tester.pump();
      expect(marker.existsSync(), isFalse);
      expect(tester.widget<Switch>(find.byType(Switch)).value, isFalse);
    });
  });
}
