import 'dart:async';

import 'package:cryptography/cryptography.dart';

import 'package:zestssh/config/official_identity.dart';
import 'package:zestssh/features/screens/view/screen_texture.dart' show EngineScreenTexture;
import 'package:zestssh/features/terminal/send_to_server.dart' show readPastedImage;
import 'package:zestssh/services/own_network_http.dart' show ownNetworkLookup;
import 'package:zestssh/theme/ui_density.dart' show PointerInputTracker;

import 'helpers/test_cryptography.dart';

/// Runs around every test file under test/ (the test runner looks for a file
/// of this name).
///
/// Key derivation is stood in for: see [TestCryptography] for why. A test
/// about the derivation itself asks for the real one with
/// `useRealKeyDerivation()`.
///
/// The app's root hears no pointer's kind ([PointerInputTracker]): a test's
/// taps are a finger's, and would make a computer's pages touch sized under
/// it. A test of the density turns it on.
///
/// The build under test is ZestSSH, the release: a test command names no
/// build setting, and without ZEST_OFFICIAL a build is a community build
/// with no sign-in, Cloud, updater or website (lib/config/official_identity.dart).
/// A test of the community build asks for it with `debugZestOfficial = false`
/// and puts it back.
///
/// No test asks the network where a name leads (lib/services/own_network_http.dart):
/// here every name resolves to nothing, which the rule passes. A test of the
/// rule gives it a resolver of its own.
///
/// No paste finds an image on the clipboard (lib/features/terminal/send_to_server.dart):
/// a test of a pasted image gives one, and puts this back.
///
/// No remote screen's view asks the runner for a texture
/// (lib/features/screens/view/screen_texture.dart): a test's default platform is Android, whose
/// texture is asked for on a channel no test answers, and the picture is the tiles' images. A
/// test of the texture gives one (ScreenController's texture), or turns this off and answers.
Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  Cryptography.instance = TestCryptography();
  PointerInputTracker.enabled = false;
  debugZestOfficial = true;
  ownNetworkLookup = (host) async => const [];
  readPastedImage = () async => null;
  EngineScreenTexture.debugOff = true;
  await testMain();
}
