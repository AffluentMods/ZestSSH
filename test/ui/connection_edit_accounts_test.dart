import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/hosts/host_sign_ins.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/purchase_providers.dart';
import 'package:zestssh/theme/app_theme.dart';
import 'package:zestssh/ui/screens/connection/connection_edit_screen.dart';
import 'package:zestssh/ui/screens/connection/widgets/sign_in_cards.dart';
import 'package:zestssh/ui/widgets/zest_select.dart';

/// The host editor and a host's sign-ins on a computer (5.4; accounts per
/// host, 3.0): one card per sign-in, each with who it signs in as (User) and
/// with what (With). The first is the default; the others have "Use by
/// default" and Remove. A User left empty signs in as the key's own user; a
/// name typed is used for this host only, and "Use ..." goes back to the
/// key's. The same key may be on a host more than once with different
/// users; two cards that would sign in the same are refused by Save. What
/// the form says is what is saved, for a host that is there and a new one.
class _Pro extends StateNotifier<bool> implements ProStatusNotifier {
  _Pro(super.state);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final en = lookupAppLocalizations(const Locale('en'));

  late AppDatabase db;

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 40)));
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  /// The editor of the host [connectionId] (null: a new host). The host
  /// there signs in with alex key by default, as [username] where given,
  /// and has [others] beside it.
  Future<void> pump(
    WidgetTester tester, {
    String? connectionId,
    String? username,
    List<HostSignIn> others = const [],
  }) async {
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
        const MethodChannel('dev.fluttercommunity.plus/connectivity'), (call) async => ['wifi']);
    messenger.setMockStreamHandler(const EventChannel('dev.fluttercommunity.plus/connectivity_status'),
        MockStreamHandler.inline(onListen: (arguments, events) {}));
    tester.view.physicalSize = const Size(1300, 1800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final now = DateTime(2026, 10, 15);
    await tester.runAsync(() async {
      for (final (id, user, method) in [
        ('alex', 'alex', 'publicKey'),
        ('root', 'root', 'password'),
        ('deploy', 'deploy', 'publicKey'),
      ]) {
        await db.into(db.identities).insert(IdentitiesCompanion.insert(
              id: id,
              label: '$user key',
              username: user,
              authMethod: method,
              createdAt: now,
            ));
      }
      if (connectionId != null) {
        await db.into(db.connections).insert(ConnectionsCompanion.insert(
              id: connectionId,
              label: 'web-01',
              host: '192.168.10.21',
              identityId: const Value('alex'),
              username: Value(username),
              createdAt: now,
              updatedAt: now,
            ));
        await db.hostAccountsDao.setOtherSignIns(connectionId, others);
      }
    });
    final c = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      databaseProvider.overrideWithValue(db),
      treeDatabaseProvider.overrideWithValue(db),
      isProProvider.overrideWith((ref) => _Pro(true)),
    ]);
    addTearDown(c.dispose);
    await tester.pumpWidget(UncontrolledProviderScope(
      container: c,
      child: MaterialApp(
        theme: AppTheme.dark(),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(body: ConnectionEditScreen(connectionId: connectionId, inDialog: true, onClose: () {})),
      ),
    ));
    await settle(tester);
  }

  Finder keyed(String key) => find.byKey(ValueKey(key));

  /// What the User of a card holds: of the default card, or of the other
  /// card numbered [card] (as it was made: 0, 1, ...).
  String userOf(WidgetTester tester, [int? card]) => tester
      .widget<TextFormField>(card == null
          ? find.descendant(of: keyed('host-sign-in-default'), matching: find.byType(TextFormField))
          : keyed('host-sign-in-user-$card'))
      .controller!
      .text;

  /// What the With of a card shows.
  String withOf(WidgetTester tester, [int? card]) {
    final select = card == null
        ? find.descendant(of: keyed('host-sign-in-default'), matching: find.byType(ZestSelect<String?>))
        : keyed('host-sign-in-with-$card');
    final value = card == null
        ? tester.widget<ZestSelect<String?>>(select).value
        : tester.widget<ZestSelect<String>>(select).value;
    return value ?? 'none';
  }

  /// The cards, the default first: "user typed|key".
  List<String> cards(WidgetTester tester) => [
        '${userOf(tester)}|${withOf(tester)}',
        for (final w in tester.widgetList(find.byWidgetPredicate((w) =>
            w is SignInCard &&
            w.key is ValueKey<String> &&
            RegExp(r'^host-sign-in-\d+$').hasMatch((w.key! as ValueKey<String>).value))))
          () {
            final n = int.parse((w.key! as ValueKey<String>).value.substring('host-sign-in-'.length));
            return '${userOf(tester, n)}|${withOf(tester, n)}';
          }(),
      ];

  Future<void> tap(WidgetTester tester, Finder target) async {
    await tester.ensureVisible(target);
    await tester.pump();
    await tester.tap(target);
    await settle(tester);
  }

  Future<void> type(WidgetTester tester, Finder field, String text) async {
    await tester.ensureVisible(field);
    await tester.enterText(field, text);
    await settle(tester);
  }

  Future<void> add(WidgetTester tester) => tap(tester, keyed('host-sign-in-add'));

  /// [label] picked in the With of a card (the default's, or the other
  /// card numbered [card]).
  Future<void> pick(WidgetTester tester, String label, [int? card]) async {
    await tap(
        tester,
        card == null
            ? find.descendant(of: keyed('host-sign-in-default'), matching: find.byType(ZestSelect<String?>))
            : keyed('host-sign-in-with-$card'));
    await tap(tester, find.descendant(of: find.byType(MenuItemButton), matching: find.text(label)).last);
  }

  Future<void> save(WidgetTester tester) => tap(tester, find.text(en.connectionSaveChanges));

  /// The host as it is saved: its key, its own user, and its other
  /// sign-ins as "key" or "key as user".
  Future<List<Object?>> saved(String id) async {
    final host = await (db.select(db.connections)..where((c) => c.id.equals(id))).getSingle();
    return [
      host.identityId,
      host.username,
      [
        for (final s in await db.hostAccountsDao.otherSignInsOf(id))
          s.username.isEmpty ? s.identityId : '${s.identityId} as ${s.username}',
      ],
    ];
  }

  Future<void> finish(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(hours: 1));
  }

  testWidgets('one card per sign-in: the default with its badge, the others with Use by default and Remove, and '
      'what a plain connect does under them', (tester) async {
    await pump(tester, connectionId: 'c1', username: 'ops', others: const [
      HostSignIn('alex', 'postgres'),
      HostSignIn('deploy'),
    ]);
    expect(cards(tester), ['ops|alex', 'postgres|alex', '|deploy']);
    expect(find.text(en.hostSignInSection.toUpperCase()), findsOneWidget);
    expect(find.text(en.hostSignInDefaultBadge), findsOneWidget);
    expect(find.text(en.hostAccountsMakeDefault), findsNWidgets(2));
    expect(find.text(en.commonRemove), findsNWidgets(3));
    expect(find.text(en.hostSignInUser), findsNWidgets(3));
    expect(find.text(en.hostSignInWith), findsNWidgets(3));
    // An empty User says whose it is: the key's.
    expect(find.text(en.hostSignInUserHint('deploy')), findsOneWidget);
    // A typed one says what the key's own is, and offers it.
    expect(find.text(en.hostSignInKeyUser('alex')), findsNWidgets(2));
    expect(find.text(en.hostSignInUseKeyUser('alex')), findsNWidgets(2));
    expect(find.text(en.hostSignInResultOthers('ops@192.168.10.21', 'alex key')), findsOneWidget);
    // The old layout is gone: no Key row, no Username row, no list of other keys.
    expect(find.text(en.zestHostFieldIdentity), findsNothing);
    expect(keyed('host-accounts'), findsNothing);
    await finish(tester);
  });

  testWidgets('a host with one sign-in: one card, no Remove on it, and the line names it alone', (tester) async {
    await pump(tester, connectionId: 'c1');
    expect(cards(tester), ['|alex']);
    expect(find.text(en.commonRemove), findsNothing);
    expect(find.text(en.hostAccountsMakeDefault), findsNothing);
    expect(find.text(en.hostSignInResult('alex@192.168.10.21', 'alex key')), findsOneWidget);
    expect(find.text(en.hostSignInUserHint('alex')), findsOneWidget);
    await finish(tester);
  });

  testWidgets('Add another sign-in makes a card with the default\'s key and the cursor in its User; a user typed '
      'there is saved for it, with the same key a second time', (tester) async {
    await pump(tester, connectionId: 'c1');
    await add(tester);
    expect(cards(tester), ['|alex', '|alex']);
    await tester.pump();
    expect(tester.widget<TextField>(find.descendant(of: keyed('host-sign-in-user-0'), matching: find.byType(TextField)))
        .focusNode!.hasFocus, isTrue);
    await type(tester, keyed('host-sign-in-user-0'), 'postgres');
    await add(tester);
    await type(tester, keyed('host-sign-in-user-1'), 'backup');
    await pick(tester, 'deploy key (deploy)', 1);
    expect(cards(tester), ['|alex', 'postgres|alex', 'backup|deploy']);
    await save(tester);
    expect((await tester.runAsync(() => saved('c1')))!, ['alex', null, ['alex as postgres', 'deploy as backup']]);
    expect((await tester.runAsync(() => db.hostAccountsDao.otherAccountsOf('c1')))!, ['deploy'],
        reason: 'the other keys as versions before 5.4 read them');
    await finish(tester);
  });

  testWidgets('a user typed on the default card is the host\'s own; "Use ..." clears it, on the default and on '
      'another card, and cleared is saved', (tester) async {
    await pump(tester, connectionId: 'c1', username: 'ops', others: const [HostSignIn('deploy', 'release')]);
    expect(find.text(en.hostSignInKeyUser('alex')), findsOneWidget);
    expect(find.text(en.hostSignInKeyUser('deploy')), findsOneWidget);
    await tap(tester, keyed('host-sign-in-use-key-user-default'));
    expect(userOf(tester), '');
    expect(find.text(en.hostSignInKeyUser('alex')), findsNothing);
    expect(find.text(en.hostSignInResultOthers('alex@192.168.10.21', 'alex key')), findsOneWidget);
    await tap(tester, keyed('host-sign-in-use-key-user-0'));
    expect(userOf(tester, 0), '');
    expect(find.text(en.hostSignInKeyUser('deploy')), findsNothing);
    await save(tester);
    expect((await tester.runAsync(() => saved('c1')))!, ['alex', '', ['deploy']],
        reason: 'the host\'s own user is taken away, the other sign-in is its key\'s user again');

    // And typed again: stored and loaded.
    await type(tester,
        find.descendant(of: keyed('host-sign-in-default'), matching: find.byType(TextFormField)), 'www');
    await type(tester, keyed('host-sign-in-user-0'), 'nightly');
    await save(tester);
    expect((await tester.runAsync(() => saved('c1')))!, ['alex', 'www', ['deploy as nightly']]);
    await finish(tester);
  });

  testWidgets('Use by default changes the places of the two sign-ins, user and key both, and back again',
      (tester) async {
    await pump(tester, connectionId: 'c1', username: 'ops', others: const [
      HostSignIn('alex', 'postgres'),
      HostSignIn('deploy'),
    ]);
    // Another key as its own user by default: key and user both change.
    await tap(tester, keyed('host-sign-in-make-default-1'));
    expect(cards(tester), ['|deploy', 'postgres|alex', 'ops|alex']);
    expect(find.text(en.hostSignInResultOthers('deploy@192.168.10.21', 'deploy key')), findsOneWidget);
    // And back, before anything is saved: as it began.
    await tap(tester, keyed('host-sign-in-make-default-1'));
    expect(cards(tester), ['ops|alex', 'postgres|alex', '|deploy']);
    await tap(tester, keyed('host-sign-in-make-default-1'));
    await save(tester);
    expect((await tester.runAsync(() => saved('c1')))!, ['deploy', '', ['alex as postgres', 'alex as ops']]);
    await finish(tester);

    // The same key as another user by default: only the user changes.
    await pump(tester, connectionId: 'c1', username: 'ops', others: const [
      HostSignIn('alex', 'postgres'),
      HostSignIn('deploy'),
    ]);
    await tap(tester, keyed('host-sign-in-make-default-0'));
    expect(cards(tester), ['postgres|alex', 'ops|alex', '|deploy']);
    await save(tester);
    expect((await tester.runAsync(() => saved('c1')))!, ['alex', 'postgres', ['alex as ops', 'deploy']]);
    await finish(tester);

    // And the other way, from what that saved: ops by default again, postgres beside it.
    await pump(tester, connectionId: 'c1', username: 'postgres', others: const [
      HostSignIn('alex', 'ops'),
      HostSignIn('deploy'),
    ]);
    await tap(tester, keyed('host-sign-in-make-default-0'));
    expect(cards(tester), ['ops|alex', 'postgres|alex', '|deploy']);
    await save(tester);
    expect((await tester.runAsync(() => saved('c1')))!, ['alex', 'ops', ['alex as postgres', 'deploy']]);
    await finish(tester);
  });

  testWidgets('Remove takes a card away; removing the default makes the next one the default, user and key',
      (tester) async {
    await pump(tester, connectionId: 'c1', username: 'ops', others: const [
      HostSignIn('deploy', 'release'),
      HostSignIn('alex', 'postgres'),
    ]);
    await tap(tester, keyed('host-sign-in-remove-1'));
    expect(cards(tester), ['ops|alex', 'release|deploy']);
    await tap(tester, keyed('host-sign-in-remove-default'));
    expect(cards(tester), ['release|deploy']);
    expect(find.text(en.commonRemove), findsNothing, reason: 'the only sign-in has no Remove');
    await save(tester);
    expect((await tester.runAsync(() => saved('c1')))!, ['deploy', 'release', <String>[]]);
    await finish(tester);
  });

  testWidgets('two cards that would sign in the same are refused by Save with what to do, and nothing is saved; '
      'made different, they are saved', (tester) async {
    await pump(tester, connectionId: 'c1', others: const [HostSignIn('deploy')]);
    // A card just added: the default's key and no user, which is the default over again.
    await add(tester);
    expect(find.text(en.hostSignInDuplicate('alex', 'alex key')), findsNothing, reason: 'not before Save');
    await save(tester);
    expect(find.text(en.hostSignInDuplicate('alex', 'alex key')), findsOneWidget);
    expect(keyed('host-sign-in-same-1'), findsOneWidget);
    expect((await tester.runAsync(() => saved('c1')))!, ['alex', null, ['deploy']], reason: 'nothing was saved');

    // The key's own user typed out is the same sign-in still; so is another card's pair.
    await type(tester, keyed('host-sign-in-user-1'), 'alex');
    expect(find.text(en.hostSignInDuplicate('alex', 'alex key')), findsOneWidget);
    await pick(tester, 'deploy key (deploy)', 1);
    await type(tester, keyed('host-sign-in-user-1'), 'deploy');
    expect(find.text(en.hostSignInDuplicate('deploy', 'deploy key')), findsOneWidget,
        reason: 'the card above signs in as deploy with deploy key already');
    await save(tester);
    expect((await tester.runAsync(() => saved('c1')))!, ['alex', null, ['deploy']]);

    // Another user: the message goes as the form stands, and Save takes it.
    await type(tester, keyed('host-sign-in-user-1'), 'release');
    expect(keyed('host-sign-in-same-1'), findsNothing);
    await save(tester);
    expect((await tester.runAsync(() => saved('c1')))!, ['alex', null, ['deploy', 'deploy as release']]);
    await finish(tester);
  });

  testWidgets('the default\'s key chosen from the list: a card that is then the default over again goes, one with '
      'another user stays; none chosen, the first other sign-in takes its place', (tester) async {
    await pump(tester, connectionId: 'c1', others: const [
      HostSignIn('root'),
      HostSignIn('root', 'admin'),
      HostSignIn('deploy', 'release'),
    ]);
    await pick(tester, 'root key (root)');
    expect(cards(tester), ['|root', 'admin|root', 'release|deploy']);
    await pick(tester, en.none);
    expect(cards(tester), ['admin|root', 'release|deploy'], reason: 'root as admin is the default now');
    await save(tester);
    expect((await tester.runAsync(() => saved('c1')))!, ['root', 'admin', ['deploy as release']]);
    await finish(tester);
  });

  testWidgets('a host that signs in with a password: the same card, its User the name a sign-in is made for, its '
      'With None; a key chosen keeps the user typed', (tester) async {
    await pump(tester, connectionId: 'c1');
    await pick(tester, en.none);
    expect(withOf(tester), 'none');
    expect(find.text(en.none), findsWidgets);
    expect(keyed('host-form-username'), findsOneWidget);
    expect(keyed('host-sign-in-add'), findsNothing, reason: 'another sign-in stands beside one with a key');
    expect(find.text(en.hostFormSignsInAsDefault('root')), findsOneWidget);
    await type(tester, keyed('host-form-username'), 'maria');
    expect(find.text(en.hostFormSignsInAsTyped('maria')), findsOneWidget);
    // A key after all: maria with it.
    await pick(tester, 'deploy key (deploy)');
    expect(cards(tester), ['maria|deploy']);
    expect(find.text(en.hostSignInResult('maria@192.168.10.21', 'deploy key')), findsOneWidget);
    // And none again: the card still says maria, and Save makes the sign-in that holds the name.
    await pick(tester, en.none);
    expect(userOf(tester), 'maria');
    await save(tester);
    final [key, user, others] = (await tester.runAsync(() => saved('c1')))!;
    final made = (await tester.runAsync(() => db.identitiesDao.getById(key! as String)))!;
    expect((made.username, made.authMethod, made.label), ('maria', 'password', 'maria@192.168.10.21'));
    expect(user, isNull);
    expect(others, isEmpty);
    await finish(tester);
  });

  testWidgets('a new host is saved with its sign-ins', (tester) async {
    await pump(tester);
    await tester.enterText(find.widgetWithText(TextField, en.connectionNicknameHint), 'web-03');
    await tester.enterText(find.widgetWithText(TextField, en.phoneUiFormAddressHint), '192.168.10.23');
    await settle(tester);
    expect(keyed('host-sign-in-add'), findsNothing);
    await pick(tester, 'alex key (alex)');
    await add(tester);
    await type(tester, keyed('host-sign-in-user-0'), 'postgres');
    await add(tester);
    await pick(tester, 'root key (root)', 1);
    await tap(tester, find.text(en.connectionSaveConnection));
    final id = (await tester.runAsync(
        () async => (await (db.select(db.connections)..where((c) => c.label.equals('web-03'))).getSingle()).id))!;
    expect((await tester.runAsync(() => saved(id)))!, ['alex', null, ['alex as postgres', 'root']]);
    await finish(tester);
  });

  testWidgets('every control of a card says what it is and what it does', (tester) async {
    final handle = tester.ensureSemantics();
    await pump(tester, connectionId: 'c1', username: 'ops', others: const [HostSignIn('deploy')]);
    expect(find.bySemanticsLabel(RegExp('^${RegExp.escape(en.hostSignInCardLabel(1, 2))}')), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp('^${RegExp.escape(en.hostSignInCardLabel(2, 2))}')), findsOneWidget);
    expect(find.byTooltip(en.hostSignInMakeDefaultTip), findsOneWidget);
    expect(find.byTooltip(en.hostSignInRemoveTip), findsNWidgets(2));
    expect(find.byTooltip(en.hostSignInAddTip), findsOneWidget);
    // In reading order: a card's actions, its User, its With; then the next card.
    double top(Finder f) => tester.getTopLeft(f).dy;
    expect(top(keyed('host-sign-in-remove-default')), lessThan(top(keyed('host-form-host-username'))));
    expect(top(keyed('host-form-host-username')), lessThan(top(keyed('host-sign-in-use-key-user-default'))));
    expect(top(keyed('host-sign-in-use-key-user-default')), lessThan(top(keyed('host-sign-in-make-default-0'))));
    expect(top(keyed('host-sign-in-user-0')), lessThan(top(keyed('host-sign-in-with-0'))));
    expect(top(keyed('host-sign-in-with-0')), lessThan(top(keyed('host-sign-in-add'))));
    handle.dispose();
    await finish(tester);
  });
}
