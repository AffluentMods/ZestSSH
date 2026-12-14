import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/providers/auth_providers.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/theme/app_colors.dart';
import 'package:zestssh/ui/widgets/profile_avatar.dart';

// The avatar's letter: the name's first, else the email's. A password account
// signed in on a computer has a name that is empty, not missing, and showed
// a '?'.
void main() {
  Future<void> pumpFor(WidgetTester tester, UserProfile? user) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    await tester.pumpWidget(ProviderScope(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        currentUserProvider.overrideWith((_) => user),
      ],
      child: const MaterialApp(home: Scaffold(body: Center(child: ProfileAvatar(size: 40)))),
    ));
    await tester.pump();
  }

  testWidgets('an empty name falls back to the email', (tester) async {
    await pumpFor(tester, const UserProfile(uid: 'u1', email: 'alex@example.com', displayName: ''));
    expect(find.text('A'), findsOneWidget);
    expect(find.text('?'), findsNothing);
  });

  testWidgets('a name of spaces falls back to the email too', (tester) async {
    await pumpFor(tester, const UserProfile(uid: 'u1', email: 'robin@example.com', displayName: '   '));
    expect(find.text('R'), findsOneWidget);
  });

  testWidgets('a name wins over the email', (tester) async {
    await pumpFor(tester, const UserProfile(uid: 'u1', email: 'alex@example.com', displayName: 'Jordan Lee'));
    expect(find.text('J'), findsOneWidget);
  });

  // Signed out: a person glyph, not a '?' (5.5.4 review: the orange '?'
  // read as a second Help mark beside the real one).
  testWidgets('nobody signed in shows a person glyph, not a ?', (tester) async {
    await pumpFor(tester, null);
    expect(find.text('?'), findsNothing);
    expect(find.byKey(const ValueKey('profile-avatar-guest')), findsOneWidget);
  });

  // The letter on the brand orange is the dark onBrand ink (it was white,
  // 2.61:1, under the 4.5:1 text minimum).
  testWidgets('the initial is readable on the brand fill', (tester) async {
    await pumpFor(tester, const UserProfile(uid: 'u1', email: 'alex@example.com', displayName: 'Alex'));
    final ink = tester.widget<Text>(find.text('A')).style!.color!;
    expect(ink, isNot(Colors.white));
    expect(AppColors.contrastRatio(ink, AppColors.v3AccentPrimary), greaterThanOrEqualTo(4.5));
  });

  testWidgets('the guest glyph is readable on the brand fill', (tester) async {
    await pumpFor(tester, null);
    final ink = tester.widget<Icon>(find.byKey(const ValueKey('profile-avatar-guest'))).color!;
    expect(AppColors.contrastRatio(ink, AppColors.v3AccentPrimary), greaterThanOrEqualTo(3));
  });
}
