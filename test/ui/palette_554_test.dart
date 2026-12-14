import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/l10n/l10n_global.dart';
import 'package:zestssh/features/orchards/spaces.dart' show Space;
import 'package:zestssh/providers/terminal_providers.dart';
import 'package:zestssh/theme/zest_tokens.dart';
import 'package:zestssh/ui/widgets/command_palette.dart';

import '../helpers/monitor_table_fixture.dart';
import '../visual/shots_util.dart' show loadShotFonts;

/// The command palette's 5.5.4 fixes from the 5.5.3 review: its filters as chips (the scripts' `!`
/// one found at last), the row in hand worked out in build and never written there, and what a
/// choice goes on doing after the palette closed reading the app's providers, not the palette's
/// (its `ref` is gone with it).

/// Sessions started here are only noted.
class _Sessions extends ActiveSessionsNotifier {
  _Sessions(super.ref);

  final opened = <String>[];

  @override
  String startSession(Connection connection,
      {bool allowDuplicate = false,
      String? usernameOverride,
      String? initialCommand,
      String? asAccount,
      bool unattended = false,
      Space? space}) {
    opened.add(connection.id);
    final id = 's-${connection.id}';
    state = {...state, id: SessionState(status: SessionStatus.connecting, connectionId: connection.id)};
    return id;
  }
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final en = lookupAppLocalizations(const Locale('en'));
  late _Sessions sessions;

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 12; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 20));
    }
  }

  /// The demo fleet (cache-01 spoken to over Telnet), the palette opened over it with no ways of
  /// the caller's own: the palette's built-in ones open a split and a broadcast.
  Future<AppDatabase> open(WidgetTester tester, {bool pro = true}) async {
    L10nGlobal.update(en);
    await tester.runAsync(loadShotFonts);
    tester.view.physicalSize = const Size(1400, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final fleet = MonitorFleet();
    final db = (await tester.runAsync(() async {
      final db = await fleet.database();
      await (db.update(db.connections)..where((t) => t.id.equals('cache')))
          .write(const ConnectionsCompanion(protocol: Value('telnet')));
      return db;
    }))!;
    final prefs = await fleet.preferences();
    late BuildContext at;
    late WidgetRef refAt;
    await tester.pumpWidget(fleet.app(
      [
        ...fleet.overrides(db, prefs, pro: pro),
        activeSessionsProvider.overrideWith((ref) => sessions = _Sessions(ref)),
      ],
      Consumer(builder: (context, ref, _) {
        at = context;
        refAt = ref;
        return const SizedBox.expand();
      }),
      theme: ThemeData(fontFamily: 'GeistSans'),
    ));
    await settle(tester);
    addTearDown(() async {
      if (at.mounted && find.byKey(const ValueKey('palette-query')).evaluate().isNotEmpty) {
        Navigator.of(at, rootNavigator: true).pop();
        await tester.pump();
      }
    });
    showCommandPalette(at, refAt, actions: const [], onConnect: (_) {}).ignore();
    await settle(tester);
    return db;
  }

  Future<void> done(WidgetTester tester, AppDatabase db) async {
    if (find.byKey(const ValueKey('palette-query')).evaluate().isNotEmpty) {
      await tester.enterText(find.byKey(const ValueKey('palette-query')), '');
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await settle(tester);
    }
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 5));
    await tester.runAsync(db.close);
  }

  String query(WidgetTester tester) =>
      tester.widget<TextField>(find.byKey(const ValueKey('palette-query'))).controller!.text;

  /// The id of the row in hand (drawn in the accent's fill).
  String? inHand(WidgetTester tester) {
    for (final e in find.byWidgetPredicate((w) {
      final key = w.key;
      return w is Container && key is ValueKey<String> && key.value.startsWith('palette-row-');
    }).evaluate()) {
      final box = e.widget as Container;
      if ((box.decoration as BoxDecoration?)?.color == ZestTokens.brandFill) {
        return (box.key! as ValueKey<String>).value.substring('palette-row-'.length);
      }
    }
    return null;
  }

  testWidgets('the filters are chips: one puts its sign in front of what is typed, the lit one takes it off; '
      'scripts have one with Squeezed', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    final db = await open(tester);
    await tester.enterText(find.byKey(const ValueKey('palette-query')), 'web');
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('palette-scope-@')));
    await settle(tester);
    expect(query(tester), '@web');
    expect(find.text(en.zestPaletteActions.toUpperCase()), findsNothing, reason: 'hosts alone');
    expect(find.byKey(const ValueKey('palette-row-host_web1')), findsOneWidget);
    expect(tester.getSemantics(find.byKey(const ValueKey('palette-scope-@'))), isSemantics(isSelected: true));
    // Another chip swaps the sign; the lit one takes it off again.
    await tester.tap(find.byKey(const ValueKey('palette-scope-#')));
    await settle(tester);
    expect(query(tester), '#web');
    await tester.tap(find.byKey(const ValueKey('palette-scope-#')));
    await settle(tester);
    expect(query(tester), 'web');
    await tester.tap(find.byKey(const ValueKey('palette-scope-!')));
    await settle(tester);
    expect(query(tester), '!web');
    debugDefaultTargetPlatformOverride = null;
    await done(tester, db);
  });

  testWidgets('without Squeezed there is no scripts chip (there are no scripts to list)', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    final db = await open(tester, pro: false);
    for (final sign in ['@', '>', '#']) {
      expect(find.byKey(ValueKey('palette-scope-$sign')), findsOneWidget);
    }
    expect(find.byKey(const ValueKey('palette-scope-!')), findsNothing);
    debugDefaultTargetPlatformOverride = null;
    await done(tester, db);
  });

  testWidgets('a list that gets shorter under the row in hand and longer again gives that row back: build never '
      'writes the selection', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    final db = await open(tester);
    await tester.enterText(find.byKey(const ValueKey('palette-query')), '@');
    await settle(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.end);
    await settle(tester);
    expect(inHand(tester), 'host_web2');
    final web2 = (await tester.runAsync(
        () => (db.select(db.connections)..where((t) => t.id.equals('web2'))).getSingle()))!;
    await tester.runAsync(() => (db.delete(db.connections)..where((t) => t.id.equals('web2'))).go());
    await settle(tester);
    expect(inHand(tester), 'host_web1', reason: 'the last row there is');
    await tester.runAsync(() => db.into(db.connections).insert(web2));
    await settle(tester);
    expect(inHand(tester), 'host_web2', reason: 'the row the person went to, not one build wrote down');
    debugDefaultTargetPlatformOverride = null;
    await done(tester, db);
  });

  testWidgets('Ctrl+Enter on a Telnet host: the warning is answered after the palette closed, and the host opens '
      'in a split with no "ref after dispose"', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    final db = await open(tester);
    await tester.enterText(find.byKey(const ValueKey('palette-query')), '@cache');
    await settle(tester);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await settle(tester);
    expect(find.byKey(const ValueKey('palette-query')), findsNothing, reason: 'the palette is gone');
    await tester.tap(find.text(en.desktopShellConnectAnyway));
    await settle(tester);
    expect(tester.takeException(), isNull);
    expect(sessions.opened, ['cache']);
    debugDefaultTargetPlatformOverride = null;
    await done(tester, db);
  });
}
