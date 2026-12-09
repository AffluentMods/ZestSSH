import 'package:flutter/widgets.dart';

/// The app's root: a tap that nothing under it claims takes the keyboard
/// away from whatever holds it (a text field's on-screen keyboard goes).
///
/// A widget that takes the keyboard on a press without a gesture of its own
/// (a raw [Listener]) loses it again here on the release, unless it claims
/// the tap (a remote screen's picture does: screen_view.dart).
class TapAwayUnfocus extends StatelessWidget {
  const TapAwayUnfocus({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: () => FocusManager.instance.primaryFocus?.unfocus(),
      child: child,
    );
  }
}
