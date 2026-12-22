import 'dart:async';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/core/theme/group_color.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/hosts/data/host_network_overrides_repository.dart';
import 'package:zestssh/features/hosts/models/host_network_override.dart';
import 'package:zestssh/features/hosts/proxy_setting.dart';
import 'package:zestssh/features/hosts/widgets/host_network_overrides_section.dart';
import 'package:zestssh/features/networks/data/network_repository.dart';
import 'package:zestssh/features/networks/models/network.dart';
import 'package:zestssh/features/networks/models/network_trigger.dart';
import 'package:zestssh/features/session_logs/host_log_setting.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/purchase_providers.dart';
import 'package:zestssh/theme/app_colors.dart';
import 'package:zestssh/theme/app_theme.dart';
import 'package:zestssh/ui/screens/connection/connection_edit_screen.dart';
import 'package:zestssh/ui/widgets/top_snackbar.dart';
import 'package:zestssh/ui/widgets/zest_color_picker.dart';
import 'package:zestssh/ui/widgets/zest_pane_footer.dart';
import 'package:zestssh/ui/widgets/zest_pressable.dart';
import 'package:zestssh/ui/widgets/zest_section_header.dart';
import 'package:zestssh/ui/widgets/zest_select.dart';

class _Pro extends StateNotifier<bool> implements ProStatusNotifier {
  _Pro(super.state);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// One row of the guard at the foot: a thing Save writes, changed alone.
class _Alone {
  const _Alone(this.what, this.change, {this.host = 'h-web', this.undo});

  /// What is changed, as the test's name says it.
  final String what;

  /// The saved host whose form is opened.
  final String host;
  final Future<void> Function(WidgetTester tester) change;

  /// Puts it back as it was; null where the form has no plain way back.
  final Future<void> Function(WidgetTester tester)? undo;
}

/// Save changes, the "unsaved" marker and the question about unsaved changes
/// are on only while what the form would save is another than what it was
/// opened with (as reported: Save changes turned on once anything changed
/// and stayed on, with the question about unsaved changes, after the changes
/// were put back). Made-up hosts.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final en = lookupAppLocalizations(const Locale('en'));
  late AppDatabase db;
  late bool closed;
  GoRouter? router;

  setUp(() async {
    debugTopSnackBarOnPhone = true;
    closed = false;
    router = null;
    db = AppDatabase.forTesting(NativeDatabase.memory());
    final at = DateTime(2026, 12, 8);
    for (final (id, label, user, method) in [
      ('k-deploy', 'deploy key', 'deploy', 'publicKey'),
      ('k-admin', 'admin key', 'admin', 'publicKey'),
    ]) {
      await db.into(db.identities).insert(
          IdentitiesCompanion.insert(id: id, label: label, username: user, authMethod: method, createdAt: at));
    }
    await db.into(db.connectionGroups).insert(
        ConnectionGroupsCompanion.insert(id: 'g-web', name: 'Web', createdAt: at, updatedAt: Value(at)));
    await db.into(db.snippets).insert(
        SnippetsCompanion.insert(id: 's-up', label: 'Uptime', command: 'uptime', createdAt: at, updatedAt: at));
    await NetworkRepository(db.networksDao).create(const Network(
      id: 'n-office',
      name: 'Office',
      color: GroupColor.blue,
      icon: LucideIcons.globe,
      triggers: [AlwaysTrigger()],
      isFallback: false,
    ));
    Future<void> host(String id, String label, String address, int port,
            {String protocol = 'ssh', String? key, String? via, String? group}) =>
        db.into(db.connections).insert(ConnectionsCompanion.insert(
              id: id,
              label: label,
              host: address,
              port: Value(port),
              protocol: Value(protocol),
              identityId: Value(key),
              connectViaId: Value(via),
              groupId: Value(group),
              createdAt: at,
              updatedAt: at,
            ));
    await host('h-jump', 'bastion', 'bastion.example.com', 2201);
    await host('h-web', 'web-01', 'web-01.example.com', 2222, key: 'k-deploy');
    await host('h-plain', 'db-01', 'db-01.example.com', 2203);
    await host('h-grouped', 'app-01', 'app-01.example.com', 2204, group: 'g-web');
    await host('h-vnc', 'desk-01', 'localhost', 5901, protocol: 'vnc', via: 'h-jump');
    await host('h-local', 'this computer', 'localhost', 22, protocol: 'localShell');
    // A rule with another address: its row opens with its fields.
    await HostNetworkOverridesRepository(db.networksDao).create(const HostNetworkOverride(
      id: 'o-web',
      hostId: 'h-web',
      networkId: 'n-office',
      address: '10.50.0.7',
    ));
  });

  tearDown(() async {
    debugHostFormOnComputer = null;
    debugHostFormLocalShell = null;
    debugScreenMoreOpen = null;
    debugTopSnackBarOnPhone = null;
    router?.dispose();
    await db.close();
  });

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 40)));
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  /// The form for [id] (null: a new host): a computer's, as the pane beside
  /// the hosts, or a phone's, a page opened over the hosts.
  Future<void> pump(WidgetTester tester, {required bool computer, String? id = 'h-web', bool advanced = true}) async {
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
        const MethodChannel('dev.fluttercommunity.plus/connectivity'), (call) async => ['wifi']);
    messenger.setMockStreamHandler(const EventChannel('dev.fluttercommunity.plus/connectivity_status'),
        MockStreamHandler.inline(onListen: (arguments, events) {}));
    tester.view.physicalSize = computer ? const Size(1300, 1000) : const Size(420, 2600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final c = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      databaseProvider.overrideWithValue(db),
      treeDatabaseProvider.overrideWithValue(db),
      isProProvider.overrideWith((ref) => _Pro(true)),
    ]);
    addTearDown(c.dispose);
    debugHostFormOnComputer = computer;
    debugHostFormLocalShell = true;
    // A remote screen's further options, unfolded.
    debugScreenMoreOpen = true;
    if (computer) {
      await tester.pumpWidget(UncontrolledProviderScope(
        container: c,
        child: MaterialApp(
          theme: AppTheme.dark(),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          locale: const Locale('en'),
          home: Scaffold(
            body: ConnectionEditScreen(connectionId: id, inDialog: true, onClose: () => closed = true),
          ),
        ),
      ));
      await settle(tester);
      return;
    }
    final r = router = GoRouter(routes: [
      GoRoute(path: '/', builder: (_, _) => const Scaffold(body: Text('hosts'))),
      GoRoute(path: '/edit', builder: (_, _) => ConnectionEditScreen(connectionId: id)),
    ]);
    await tester.pumpWidget(UncontrolledProviderScope(
      container: c,
      child: MaterialApp.router(
        theme: AppTheme.dark(),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('en'),
        routerConfig: r,
      ),
    ));
    r.push('/edit');
    await settle(tester);
    if (!advanced) return;
    // A phone's form keeps the rules and the rest under its advanced options.
    final more = find.byKey(const ValueKey('host-form-advanced'), skipOffstage: false);
    await tester.ensureVisible(more);
    await tester.pump();
    await tester.tap(more);
    await settle(tester);
  }

  Future<void> finish(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(hours: 1));
  }

  /// Whether Save changes can be pressed: a computer's form has it in its
  /// pane footer, a phone's in its bar of buttons.
  bool saveOn(WidgetTester tester) {
    final footer = find.byType(ZestPaneFooter, skipOffstage: false);
    if (footer.evaluate().isNotEmpty) {
      return tester.widget<ZestPaneFooter>(footer).saveEnabled;
    }
    final save = find.byKey(const ValueKey('host-form-save'), skipOffstage: false);
    expect(save, findsOneWidget);
    return tester.widget<ButtonStyleButton>(save).onPressed != null;
  }

  /// Whether the form is still open with nothing asked: after its close (a
  /// computer) or the system's back (a phone).
  Future<void> closeIt(WidgetTester tester) async {
    if (router == null) {
      await tester.tap(find.byKey(const ValueKey('host-edit-close')));
    } else {
      await tester.binding.handlePopRoute();
    }
    await settle(tester);
  }

  bool isClosed() => router == null ? closed : find.byType(ConnectionEditScreen).evaluate().isEmpty;

  Finder keyed(String key) => find.byKey(ValueKey(key), skipOffstage: false);

  /// The box that holds [text].
  Finder words(String text) =>
      find.byWidgetPredicate((w) => w is EditableText && w.controller.text == text, skipOffstage: false);

  /// The box whose hint is [hint].
  Finder hinted(String hint) => find.descendant(
      of: find.byWidgetPredicate((w) => w is TextField && w.decoration?.hintText == hint, skipOffstage: false),
      matching: find.byType(EditableText, skipOffstage: false),
      skipOffstage: false);

  /// The Note's box (the one box that takes 280 characters).
  Finder note() => find.descendant(
      of: find.byWidgetPredicate((w) => w is TextField && w.maxLength == 280, skipOffstage: false),
      matching: find.byType(EditableText, skipOffstage: false),
      skipOffstage: false);

  Finder inRules(Finder what) => find.descendant(
      of: find.byType(HostNetworkOverridesSection, skipOffstage: false), matching: what, skipOffstage: false);

  /// Brings [target] in front: scrolled to, on a computer on whichever of
  /// the form's tabs has it.
  Future<void> reveal(WidgetTester tester, Finder target) async {
    final tabs = router != null
        ? const <String?>[null]
        : [
            null,
            en.connectionEditRailBasic,
            en.connectionEditRailAuth,
            en.connectionEditRailNetwork,
            en.connectionEditRailTerminal,
            en.connectionEditRailAdvanced,
          ];
    if (router != null && target.evaluate().isEmpty) {
      // A phone's form is a list that builds what is near: from its top down.
      final list = find.byType(Scrollable).first;
      await tester.drag(list, const Offset(0, 6000));
      await tester.pump();
      await tester.scrollUntilVisible(target.first, 200, scrollable: list);
    }
    expect(target, findsWidgets);
    for (final tab in tabs) {
      if (tab != null) {
        await tester.tap(find.text(tab).first);
        await settle(tester);
      }
      await tester.ensureVisible(target.first);
      await tester.pump();
      if (router != null || target.first.hitTestable().evaluate().isNotEmpty) return;
    }
    fail('not reached on any tab: $target');
  }

  Future<void> type(WidgetTester tester, Finder box, String text) async {
    await reveal(tester, box);
    await tester.enterText(box.first, text);
    await tester.pump();
  }

  /// [was] typed over with [now], in the box that holds it.
  Future<void> retype(WidgetTester tester, String was, String now) => type(tester, words(was), now);

  Future<void> tapIt(WidgetTester tester, Finder target) async {
    await reveal(tester, target);
    await tester.tap(target.first);
    await settle(tester);
  }

  /// The form's own list (not one of a network's rule) that [which] says.
  ZestSelect<T> select<T>(WidgetTester tester, bool Function(ZestSelect<T> s) which) {
    final hits = find
        .byWidgetPredicate((w) => w is ZestSelect<T> && which(w), skipOffstage: false)
        .evaluate()
        .where((e) => e.findAncestorWidgetOfExactType<HostNetworkOverridesSection>() == null)
        .toList();
    expect(hits, isNotEmpty, reason: 'the list is on the form');
    return hits.first.widget as ZestSelect<T>;
  }

  /// [value] chosen in that list, as a tap on its row does.
  Future<void> choose<T>(WidgetTester tester, bool Function(ZestSelect<T> s) which, T value) async {
    select<T>(tester, which).onChanged!(value);
    await tester.pump();
  }

  bool Function(ZestSelect<T> s) offers<T>(T value) => (s) => s.items.any((i) => i.value == value);

  /// The switch named [label], flipped as a tap on its row does.
  Future<void> flip(WidgetTester tester, String label) async {
    final rows = find.byWidgetPredicate((w) => w is ZestPressable && w.semanticLabel == label && w.onTap != null,
        skipOffstage: false);
    expect(rows, findsWidgets, reason: label);
    tester.widget<ZestPressable>(rows.first).onTap!();
    await tester.pump();
  }

  /// The action at the end of the section headed [label] ("Add ...").
  Future<void> headerAction(WidgetTester tester, String label) async {
    final header = find.byWidgetPredicate((w) => w is ZestSectionHeader && w.label == label && w.onAction != null,
        skipOffstage: false);
    expect(header, findsWidgets, reason: label);
    tester.widget<ZestSectionHeader>(header.first).onAction!();
    await tester.pump();
  }

  Future<void> expectOpensClean(WidgetTester tester) async {
    await settle(tester);
    expect(saveOn(tester), isFalse, reason: 'opened, with nothing changed');
  }

  for (final computer in [true, false]) {
    final where = computer ? 'on a computer' : 'on a phone';

    testWidgets('the name, the address and the port, each typed over and typed back: Save changes off again, $where',
        (tester) async {
      await pump(tester, computer: computer);
      await expectOpensClean(tester);
      for (final (was, now) in [
        ('web-01', 'web-02'),
        ('web-01.example.com', 'web-02.example.com'),
        ('2222', '2200'),
      ]) {
        await retype(tester, was, now);
        expect(saveOn(tester), isTrue, reason: '$was is now $now');
        await retype(tester, now, was);
        expect(saveOn(tester), isFalse, reason: '$was again: nothing to save');
      }
      // As Save writes them: the name with blanks around it is the same name.
      await retype(tester, 'web-01', '  web-01 ');
      expect(saveOn(tester), isFalse, reason: 'saved trimmed, so the same name');
      await finish(tester);
    });

    testWidgets('a switch flipped and flipped back, a list changed and set back: off again, $where', (tester) async {
      await pump(tester, computer: computer);
      await expectOpensClean(tester);
      await flip(tester, en.connectionEditForwardAgent);
      expect(saveOn(tester), isTrue, reason: 'agent forwarding turned on');
      await flip(tester, en.connectionEditForwardAgent);
      expect(saveOn(tester), isFalse, reason: 'and off again');

      await choose<int>(tester, offers(30), 30);
      expect(saveOn(tester), isTrue, reason: 'another keepalive');
      await choose<int>(tester, offers(30), 0);
      expect(saveOn(tester), isFalse, reason: 'the keepalive it had');
      await finish(tester);
    });

    testWidgets("a network rule's address changed and put back, Only chosen networks and back to Any network: "
        'off again, $where', (tester) async {
      await pump(tester, computer: computer);
      await expectOpensClean(tester);
      await type(tester, inRules(words('10.50.0.7')), '10.50.0.99');
      expect(saveOn(tester), isTrue, reason: "the rule's address changed");
      await type(tester, inRules(words('10.50.0.99')), '10.50.0.7');
      expect(saveOn(tester), isFalse, reason: 'the address the rule had');

      await tapIt(tester, inRules(keyed('host-networks-allow-chosen')));
      expect(saveOn(tester), isTrue, reason: 'only chosen networks');
      await tapIt(tester, inRules(keyed('host-networks-allow-any')));
      expect(saveOn(tester), isFalse, reason: 'any network, as it was');
      await finish(tester);
    });

    testWidgets('two changes: one put back leaves Save changes on, both put back turn it off, $where', (tester) async {
      await pump(tester, computer: computer);
      await expectOpensClean(tester);
      await retype(tester, 'web-01', 'web-02');
      await retype(tester, '2222', '2200');
      expect(saveOn(tester), isTrue);
      await retype(tester, 'web-02', 'web-01');
      expect(saveOn(tester), isTrue, reason: 'the port is still another');
      await retype(tester, '2200', '2222');
      expect(saveOn(tester), isFalse, reason: 'both as they were');
      await finish(tester);
    });

    testWidgets('everything put back, then closed: closes with no question about unsaved changes, $where',
        (tester) async {
      await pump(tester, computer: computer);
      await retype(tester, 'web-01', 'web-02');
      await flip(tester, en.connectionEditForwardAgent);
      await retype(tester, 'web-02', 'web-01');
      await flip(tester, en.connectionEditForwardAgent);
      await closeIt(tester);
      expect(find.text(en.zestDiscardTitle), findsNothing, reason: 'nothing to save or discard');
      expect(isClosed(), isTrue);
      await finish(tester);
    });

    testWidgets('a change left in, then closed: the question is asked (a real change is still one), $where',
        (tester) async {
      await pump(tester, computer: computer);
      await retype(tester, 'web-01', 'web-02');
      expect(saveOn(tester), isTrue);
      await closeIt(tester);
      expect(find.text(en.zestDiscardTitle), findsOneWidget);
      expect(isClosed(), isFalse);
      await finish(tester);
    });

    testWidgets('a new host: the empty form has nothing to save; a name and an address typed and cleared, '
        'nothing again, and it closes with no question, $where', (tester) async {
      await pump(tester, computer: computer, id: null, advanced: false);
      await expectOpensClean(tester);
      final address = hinted(en.phoneUiFormAddressHint);
      await type(tester, address, 'web-01.example.com');
      expect(saveOn(tester), isTrue, reason: 'an address typed: a host to save');
      await type(tester, address, '');
      expect(saveOn(tester), isFalse, reason: 'the empty form again');
      await closeIt(tester);
      expect(find.text(en.zestDiscardTitle), findsNothing, reason: 'nothing typed is left');
      expect(isClosed(), isTrue);
      await finish(tester);
    });
  }

  // The rules per network are edited in a section of their own, which holds
  // the edits: folding the options it is under, or scrolling them away,
  // must not drop them.
  for (final (where, size) in const [
    ("on a phone's form", Size(420, 2600)),
    ("on a tablet's form", Size(900, 2600)),
  ]) {
    testWidgets('a rule changed, then the advanced options folded: the change is kept and saved, $where',
        (tester) async {
      await pump(tester, computer: false, advanced: false);
      tester.view.physicalSize = size;
      await settle(tester);
      final advanced = keyed('host-form-advanced');
      Future<void> fold() async {
        await tester.ensureVisible(advanced);
        await tester.pump();
        await tester.tap(advanced);
        await settle(tester);
      }

      await fold();
      await retype(tester, '10.50.0.7', '10.50.0.99');
      await fold();
      expect(find.byType(HostNetworkOverridesSection), findsNothing, reason: 'folded: not on screen');
      expect(saveOn(tester), isTrue, reason: 'the change is still one');
      await fold();
      expect(words('10.50.0.99'), findsOneWidget, reason: 'opened again: as it was typed');
      await fold();
      final save = keyed('host-form-save').evaluate().isNotEmpty
          ? keyed('host-form-save')
          : find.text(en.connectionSaveChanges, skipOffstage: false).last;
      await tester.ensureVisible(save);
      await tester.pump();
      await tester.tap(save);
      await settle(tester);
      final rules = await tester.runAsync(() => db.select(db.hostNetworkOverrides).get());
      expect([for (final r in rules!) r.address], ['10.50.0.99']);
      await finish(tester);
    });
  }

  testWidgets('a rule changed, then the form scrolled back to its top on a short phone: the change is kept',
      (tester) async {
    await pump(tester, computer: false);
    await retype(tester, '10.50.0.7', '10.50.0.99');
    FocusManager.instance.primaryFocus?.unfocus();
    tester.view.physicalSize = const Size(420, 300);
    await settle(tester);
    final list = find.descendant(of: keyed('host-form-phone'), matching: find.byType(Scrollable)).first;
    tester.state<ScrollableState>(list).position.jumpTo(0);
    await settle(tester);
    tester.view.physicalSize = const Size(420, 2600);
    await settle(tester);
    expect(words('10.50.0.99'), findsOneWidget, reason: 'as it was typed');
    expect(saveOn(tester), isTrue, reason: 'the change is still one');
    await finish(tester);
  });

  testWidgets("Save in the question about unsaved changes, asked for another host's details: the editor says it closed",
      (tester) async {
    await pump(tester, computer: true, id: 'h-plain');
    await retype(tester, 'db-01', 'db-02');
    bool? gave;
    unawaited(ConnectionEditScreen.closeDocked().then((v) => gave = v));
    await settle(tester);
    await tester.tap(find.text(en.zestDiscardSave));
    await settle(tester);
    expect((await db.connectionsDao.getById('h-plain'))!.label, 'db-02');
    expect(closed, isTrue);
    expect(gave, isTrue, reason: 'closed: the host clicked is shown');
    await finish(tester);
  });

  testWidgets('Cancel in that question keeps the editor open, and says so', (tester) async {
    await pump(tester, computer: true, id: 'h-plain');
    await retype(tester, 'db-01', 'db-02');
    bool? gave;
    unawaited(ConnectionEditScreen.closeDocked().then((v) => gave = v));
    await settle(tester);
    await tester.tap(find.text(en.zestDiscardCancel));
    await settle(tester);
    expect(closed, isFalse);
    expect(gave, isFalse);
    await finish(tester);
  });

  testWidgets('a tag added and taken away again: Save changes off again', (tester) async {
    await pump(tester, computer: true);
    await expectOpensClean(tester);
    final tag = hinted(en.zestHostAddTag);
    // A comma ends a tag.
    await type(tester, tag, 'prod,');
    await tester.pump();
    expect(find.text('prod', skipOffstage: false), findsWidgets);
    expect(saveOn(tester), isTrue, reason: 'a tag added');
    // Backspace in the empty box takes the last tag away.
    await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
    await tester.pump();
    expect(saveOn(tester), isFalse, reason: 'no tag, as it was');
    await finish(tester);
  });

  testWidgets('after Save the form has nothing to save; the name it was opened with is a change now, and the '
      'saved one is none', (tester) async {
    await pump(tester, computer: true, id: 'h-plain');
    await expectOpensClean(tester);
    await retype(tester, 'db-01', 'db-02');
    expect(saveOn(tester), isTrue);
    await tester.tap(find.text(en.connectionSaveChanges));
    await settle(tester);
    expect((await db.connectionsDao.getById('h-plain'))!.label, 'db-02');
    expect(saveOn(tester), isFalse, reason: 'saved: nothing to save');
    await retype(tester, 'db-02', 'db-01');
    expect(saveOn(tester), isTrue, reason: 'another name than the one saved');
    await retype(tester, 'db-01', 'db-02');
    expect(saveOn(tester), isFalse, reason: 'the saved name again');
    await finish(tester);
  });

  // The guard: each thing Save writes, changed alone on a computer's form,
  // turns Save changes on (a field the comparison forgot would leave it off),
  // and put back turns it off again where the form has a plain way back.
  final alone = <_Alone>[
    _Alone('the name', (t) => retype(t, 'web-01', 'web-02'), undo: (t) => retype(t, 'web-02', 'web-01')),
    _Alone('the address', (t) => retype(t, 'web-01.example.com', '10.50.0.21'),
        undo: (t) => retype(t, '10.50.0.21', 'web-01.example.com')),
    _Alone('the port', (t) => retype(t, '2222', '2200'), undo: (t) => retype(t, '2200', '2222')),
    _Alone('the protocol (SSH to SFTP only)', (t) => tapIt(t, find.text(en.connectionEditProtocolSftpShort, skipOffstage: false)),
        undo: (t) => tapIt(t, find.text('SSH', skipOffstage: false))),
    _Alone(
        'the key it signs in with',
        (t) async {
          final list = find.descendant(
              of: keyed('host-sign-in-default'), matching: find.byType(ZestSelect<String?>, skipOffstage: false),
              skipOffstage: false);
          t.widget<ZestSelect<String?>>(list.first).onChanged!('k-admin');
          await t.pump();
        },
        undo: (t) async {
          final list = find.descendant(
              of: keyed('host-sign-in-default'), matching: find.byType(ZestSelect<String?>, skipOffstage: false),
              skipOffstage: false);
          t.widget<ZestSelect<String?>>(list.first).onChanged!('k-deploy');
          await t.pump();
        }),
    _Alone("the host's own user name", (t) => type(t, keyed('host-form-host-username'), 'svc'),
        undo: (t) => type(t, keyed('host-form-host-username'), '')),
    _Alone('the user typed with no key chosen', (t) => type(t, keyed('host-form-username'), 'alex'),
        host: 'h-plain', undo: (t) => type(t, keyed('host-form-username'), '')),
    _Alone('another sign-in', (t) => tapIt(t, keyed('host-sign-in-add'))),
    _Alone('the group', (t) => choose<String?>(t, offers('g-web'), 'g-web'),
        undo: (t) => choose<String?>(t, offers('g-web'), null)),
    _Alone(
        'the colour label',
        (t) async {
          t.widget<ZestColorPicker>(find.byType(ZestColorPicker, skipOffstage: false).first)
              .onChanged(AppColors.labelPalette[1]);
          await t.pump();
        },
        undo: (t) async {
          t.widget<ZestColorPicker>(find.byType(ZestColorPicker, skipOffstage: false).first).onNoneSelected!();
          await t.pump();
        }),
    _Alone(
        "the icon's colour",
        (t) async {
          await tapIt(t, find.text('Change', skipOffstage: false));
          await t.tap(find.descendant(of: find.byKey(const ValueKey('host-icon-color')), matching: find.text('Group color')));
          await t.pump(const Duration(milliseconds: 200));
          await t.tap(find.text('Apply'));
          await t.pump(const Duration(milliseconds: 400));
        },
        host: 'h-grouped'),
    _Alone(
        'a tag',
        (t) async {
          await type(t, hinted(en.zestHostAddTag), 'prod,');
          await t.pump();
        },
        undo: (t) async {
          await t.sendKeyEvent(LogicalKeyboardKey.backspace);
          await t.pump();
        }),
    _Alone('the note', (t) => type(t, note(), 'Behind the office VPN.'), undo: (t) => type(t, note(), '')),
    _Alone('the jump host (Connect via)', (t) => choose<String?>(t, offers('h-jump'), 'h-jump'),
        undo: (t) => choose<String?>(t, offers('h-jump'), null)),
    _Alone(
        'the proxy',
        (t) async {
          t.widget<ZestSelect<ProxyKind>>(keyed('host-edit-proxy-kind')).onChanged!(ProxyKind.http);
          await t.pump();
          await type(t, keyed('host-edit-proxy-host'), 'proxy.example.com');
        },
        undo: (t) async {
          t.widget<ZestSelect<ProxyKind>>(keyed('host-edit-proxy-kind')).onChanged!(ProxyKind.none);
          await t.pump();
        }),
    _Alone("a network rule's address", (t) => type(t, inRules(words('10.50.0.7')), '10.50.0.99'),
        undo: (t) => type(t, inRules(words('10.50.0.99')), '10.50.0.7')),
    _Alone('Only chosen networks', (t) => tapIt(t, inRules(keyed('host-networks-allow-chosen'))),
        undo: (t) => tapIt(t, inRules(keyed('host-networks-allow-any')))),
    _Alone('agent forwarding', (t) => flip(t, en.connectionEditForwardAgent),
        undo: (t) => flip(t, en.connectionEditForwardAgent)),
    _Alone('Compatibility mode', (t) => flip(t, en.connectionEditCompatibilityModeLabel),
        undo: (t) => flip(t, en.connectionEditCompatibilityModeLabel)),
    _Alone('the keepalive', (t) => choose<int>(t, offers(30), 30), undo: (t) => choose<int>(t, offers(30), 0)),
    _Alone(
        'the terminal theme',
        (t) async {
          await tapIt(t, find.text(en.connectionEditOverrideDefaults, skipOffstage: false));
          final themes = select<String?>(t, (s) => s.hint == en.connectionEditThemeDefault);
          themes.onChanged!(themes.items.firstWhere((i) => i.value != null && i.enabled).value);
          await t.pump();
        },
        undo: (t) => choose<String?>(t, (s) => s.hint == en.connectionEditThemeDefault, null)),
    _Alone('the startup command', (t) => type(t, hinted(en.connectionStartupCommandHint), 'tmux attach'),
        undo: (t) => type(t, hinted(en.connectionStartupCommandHint), '')),
    _Alone('the snippet run on connect', (t) => choose<String?>(t, offers('s-up'), 's-up'),
        undo: (t) => choose<String?>(t, offers('s-up'), null)),
    _Alone(
        'an environment variable',
        (t) async {
          await headerAction(t, en.connectionEditEnvironment);
          await type(t, hinted('MY_VAR'), 'APP_ENV');
        },
        // A variable with no name is not saved.
        undo: (t) => type(t, hinted('MY_VAR'), '')),
    _Alone(
        'a logon action',
        (t) async {
          await headerAction(t, en.logonActionsTitle);
          await type(t, keyed('logon-step-text-0'), 'login:');
        }),
    _Alone(
        'its session log',
        (t) async {
          t.widget<ZestSelect<HostLogMode>>(keyed('session-log-mode')).onChanged!(HostLogMode.on);
          await t.pump();
        },
        undo: (t) async {
          t.widget<ZestSelect<HostLogMode>>(keyed('session-log-mode')).onChanged!(HostLogMode.inherit);
          await t.pump();
        }),
    _Alone('the Wake on LAN address', (t) => type(t, hinted(en.connectionMacAddressHint), 'AA:BB:CC:DD:EE:FF'),
        undo: (t) => type(t, hinted(en.connectionMacAddressHint), '')),
    _Alone('the Wake on LAN broadcast address', (t) => retype(t, '255.255.255.255', '10.50.0.255'),
        undo: (t) => retype(t, '10.50.0.255', '255.255.255.255')),
    _Alone(
        "a remote screen's option (view only)",
        (t) => flip(t, en.connectionEditScreenViewOnly),
        host: 'h-vnc',
        undo: (t) => flip(t, en.connectionEditScreenViewOnly)),
    _Alone("a local host's program", (t) => type(t, keyed('host-edit-local-program-name'), 'pwsh'),
        host: 'h-local', undo: (t) => type(t, keyed('host-edit-local-program-name'), '')),
  ];

  for (final one in alone) {
    testWidgets(
        'changed alone, ${one.what} turns Save changes on${one.undo == null ? '' : ', and put back turns it off'}',
        (tester) async {
      await pump(tester, computer: true, id: one.host);
      await expectOpensClean(tester);
      await one.change(tester);
      expect(saveOn(tester), isTrue, reason: '${one.what}: a change to save');
      if (one.undo != null) {
        await one.undo!(tester);
        expect(saveOn(tester), isFalse, reason: '${one.what}: as it was');
      }
      await finish(tester);
    });
  }
}
