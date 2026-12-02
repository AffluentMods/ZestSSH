// The iPhone and iPad app on the UIScene lifecycle. An app built with Xcode 27
// that has no scene does not start, and one built before the iOS 27.1 SDK runs
// in a box on an iPhone Duo's inner screen. The native code cannot run here,
// so this reads it for what the scene setup needs (it was run in the iPhone
// and iPad simulators: a link on a cold start, while running and from the
// background, and another app's link left to the plugins).

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  String read(String path) => File(path).readAsStringSync().replaceAll('\r\n', '\n');

  test("Info.plist gives the app's window to a scene that Flutter's scene delegate holds", () {
    final plist = read('ios/Runner/Info.plist');
    expect(plist, contains('<key>UIApplicationSceneManifest</key>'));
    expect(plist, contains('<key>UIWindowSceneSessionRoleApplication</key>'));
    expect(plist, contains('<key>UISceneDelegateClassName</key>\n\t\t\t\t\t<string>FlutterSceneDelegate</string>'));
    // The storyboard that makes the FlutterViewController, and so the engine.
    expect(plist, contains('<key>UISceneStoryboardFile</key>\n\t\t\t\t\t<string>Main</string>'));
    // One window: an iPad's second window is not offered.
    expect(plist, contains('<key>UIApplicationSupportsMultipleScenes</key>\n\t\t<false/>'));
  });

  test('the plugins and channels are set up once the engine is there, never from the window at launch', () {
    final delegate = read('ios/Runner/AppDelegate.swift');
    expect(delegate, contains('class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate'));
    expect(delegate, contains('func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge)'));
    expect(delegate, contains('GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)'));
    expect(delegate, isNot(contains('GeneratedPluginRegistrant.register(with: self)')));
    // There is no window at launch on a scene: what read it set nothing up.
    expect(delegate, isNot(contains('window?.rootViewController')));
    expect(delegate, isNot(contains('launchOptions?[.url]')));
    // Every channel the Dart side calls is still answered.
    for (final name in ['com.affluentlabs.zestssh/deeplink', 'com.affluentlabs.zestssh/background', 'com.affluentlabs.zestssh/widget']) {
      expect(delegate, contains('name: "$name"'), reason: name);
    }
    expect(delegate, contains('fido = FidoChannel(messenger: messenger)'));
    // The links' handler is a scene delegate of the engine, held strongly
    // (Flutter keeps its scene delegates weakly).
    expect(delegate, contains('registrar.addSceneDelegate(self)'));
    expect(delegate, contains('private var channels: AppChannels?'));
  });

  test('app icon shortcuts arrive on a scene: quick_actions_ios is 1.2.4 or later', () {
    // Before 1.2.4 the plugin read a shortcut only from the app delegate, which a
    // scene never calls: no app icon shortcut reached the app, at a cold start or
    // while it ran.
    final lock = read('pubspec.lock');
    final m = RegExp(r'\n  quick_actions_ios:\n(?:    .*\n)*?    version: "(\d+)\.(\d+)\.(\d+)"').firstMatch(lock);
    expect(m, isNotNull);
    final v = [for (var i = 1; i <= 3; i++) int.parse(m!.group(i)!)];
    expect(v[0] > 1 || (v[0] == 1 && (v[1] > 2 || (v[1] == 2 && v[2] >= 4))), isTrue, reason: v.join('.'));
  });

  test("a link of another app's scheme is left to the plugins, and older plugins find the window", () {
    final delegate = read('ios/Runner/AppDelegate.swift');
    // Only zestssh:// and ssh:// (5.0) are taken, the scheme in any case;
    // false hands a sign-in's return to the plugins.
    expect(delegate, contains('let scheme = url.scheme?.lowercased()\n    return scheme == "zestssh" || scheme == "ssh"'));
    expect(delegate, contains('connectionOptions?.urlContexts.map(\\.url).first(where: AppChannels.isAppLink)'));
    expect(delegate, contains('URLContexts.map(\\.url).filter(AppChannels.isAppLink)'));
    expect(delegate, contains('guard !appLinks.isEmpty else { return false }'));
    // local_auth's alert and printing look for the app delegate's window.
    expect(delegate, contains('app.window = window'));
  });
}
