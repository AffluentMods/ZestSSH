import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/features/orchards/orchard_providers.dart';
import 'package:zestssh/features/orchards/orchard_service.dart';
import 'package:zestssh/features/orchards/spaces.dart' show kOrchardsEnabled;
import 'package:zestssh/features/orchards/sync/crate_server.dart' show MyInvite;
import 'package:zestssh/features/orchards/widgets/space_switcher_sheet.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/connection_providers.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/settings_providers.dart';
import 'package:zestssh/providers/sync_health_provider.dart';
import 'package:zestssh/providers/tree_providers.dart';
import 'package:zestssh/ui/screens/desktop/widgets/space_menu.dart';
import 'package:zestssh/ui/screens/desktop/widgets/tree_selector.dart';
import 'package:zestssh/utils/redactor.dart';

/// Recording mode and the names of spaces: the app's own word for the
/// personal space ("Personal") is not the person's data and is shown as it
/// is in every space selector; a name the person gave (a team's, a renamed
/// personal space) is masked. Runs with `--dart-define=ZEST_ORCHARDS=true`.

const _orchard = '0c2f8a6e-5b1d-4d3a-9f47-2a61c0e9b7d3';
const _team = 'Quillfield Labs';
const _renamed = 'Quill Family Servers';

class _Service implements OrchardService {
  @override
  Future<List<MyInvite>> myInvites() async => const [];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => Redactor.instance.enabled = true);
  tearDown(() => Redactor.instance.enabled = false);

  late WidgetRef hereRef;
  late BuildContext hereContext;

  Future<AppLocalizations> pump(WidgetTester tester, Widget child, {String? renamed}) async {
    SharedPreferences.setMockInitialValues(const {});
    final prefs = await SharedPreferences.getInstance();
    await tester.binding.setSurfaceSize(const Size(1000, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(ProviderScope(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        syncHealthClockProvider.overrideWith((ref) => Stream.value(DateTime(2026, 9, 24))),
        recordingModeProvider.overrideWith((ref) => true),
        recordingRedactLevelProvider.overrideWith((ref) => RedactLevel.layout),
        treeNameOverrideProvider.overrideWith((ref) => renamed),
        connectionsWithDetailsProvider.overrideWith((ref) => Stream.value(const [])),
        orchardServiceProvider.overrideWithValue(_Service()),
        orchardSummariesProvider.overrideWith((ref) async => const [
              OrchardSummary(id: _orchard, name: _team, role: 'owner', defaultCrateId: null, crates: []),
            ]),
      ],
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: Consumer(builder: (context, ref, _) {
              hereRef = ref;
              hereContext = context;
              return child;
            }),
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();
    return AppLocalizations.of(hereContext)!;
  }

  testWidgets('desktop selector and its menu: "Personal" shown, a team and a renamed Personal masked',
      (tester) async {
    final l10n = await pump(tester, const TreeSelector());
    final personal = l10n.treeSelectorPersonal;

    // The pill: no name given, so the app's own word, shown as it is.
    expect(find.text(personal), findsOneWidget);
    await tester.tap(find.text(personal));
    await tester.pumpAndSettle();
    // The menu: the head and the row both read "Personal"; the team is masked.
    expect(find.text(personal), findsWidgets);
    expect(find.text(_team), findsNothing);

    await tester.tapAt(const Offset(990, 790));
    await tester.pumpAndSettle();
    await pump(tester, const TreeSelector(), renamed: _renamed);
    expect(find.text(_renamed), findsNothing);
  }, skip: !kOrchardsEnabled);

  testWidgets('desktop space menu: "Personal" shown, a team and a renamed Personal masked', (tester) async {
    final l10n = await pump(tester, const SizedBox(width: 200, height: 40));
    final personal = l10n.treeSelectorPersonal;
    unawaited(showSpaceMenu(hereContext, hereRef, treeName: personal, hostCount: 0));
    await tester.pumpAndSettle();
    final tree = find.byKey(const ValueKey('space-row-tree'));
    expect(find.descendant(of: tree, matching: find.text(personal)), findsOneWidget);
    expect(find.text(_team), findsNothing);

    await tester.tapAt(const Offset(990, 790));
    await tester.pumpAndSettle();
    unawaited(showSpaceMenu(hereContext, hereRef, treeName: _renamed, hostCount: 0));
    await tester.pumpAndSettle();
    expect(find.text(_renamed), findsNothing);
    expect(find.byKey(const ValueKey('space-row-tree')), findsOneWidget);
  }, skip: !kOrchardsEnabled);

  testWidgets('phone title and switcher: "Personal" shown, a team and a renamed Personal masked',
      (tester) async {
    final l10n = await pump(tester, const MobileSpaceTitle());
    final personal = l10n.treeSelectorPersonal;
    expect(find.text(personal), findsOneWidget);

    await tester.tap(find.byType(MobileSpaceTitle));
    await tester.pumpAndSettle();
    expect(find.text(personal), findsNWidgets(2), reason: 'the title and the sheet\'s first row');
    expect(find.text(_team), findsNothing);

    await pump(tester, const MobileSpaceTitle(), renamed: _renamed);
    expect(find.text(_renamed), findsNothing);
  }, skip: !kOrchardsEnabled);
}
