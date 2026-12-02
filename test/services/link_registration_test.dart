// zestssh:// links on a Mac, on Linux and from an iPhone's Shortcuts (found
// by the docs check): a Mac had no zestssh:// scheme
// (macos/Runner/Info.plist) and nothing taking a link; Linux's tarball
// registered no handler and every start was a second ZestSSH; and an
// iPhone ran a Shortcut's command on a cold start without the question
// every link gets ("Run this from a link?"), as an automation intent. These
// read the native code for what ties it to the app's Dart side (it cannot
// run here: a Mac, an iPhone, a Linux desktop are needed for that).

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  String read(String path) => File(path).readAsStringSync().replaceAll('\r\n', '\n');
  const channel = 'com.affluentlabs.zestssh/deeplink';

  test('the channel name is the one DeepLinkService listens on', () {
    expect(read('lib/services/deep_link_service.dart'), contains("MethodChannel('$channel')"));
  });

  test('a Mac registers zestssh:// and gives each link to the app, the first as the one it opens with', () {
    final plist = read('macos/Runner/Info.plist');
    expect(plist, contains('<key>CFBundleURLTypes</key>'));
    expect(RegExp(r'<key>CFBundleURLSchemes</key>\s*<array>\s*<string>zestssh</string>').hasMatch(plist), isTrue);
    final window = read('macos/Runner/MainFlutterWindow.swift');
    expect(window, contains('name: "$channel"'));
    expect(window, contains('call.method == "getInitialLink"'));
    expect(window, contains('invokeMethod("onDeepLink", arguments: text)'));
    // Installed as the main window is made, before the launch's own Apple
    // event; only zestssh:// and ssh:// links.
    expect(window, contains('forEventClass: AEEventClass(kInternetEventClass)'));
    expect(window, contains('andEventID: AEEventID(kAEGetURL))'));
    expect(window, contains('MainFlutterWindow.isAppLink(text) else {'));
    expect(window.indexOf('setEventHandler('), lessThan(window.indexOf('super.awakeFromNib()')));
  });

  test("an iPhone's Shortcut goes to the app only as its link, asked about first, never as an intent", () {
    final delegate = read('ios/Runner/AppDelegate.swift');
    expect(delegate, isNot(contains('invokeMethod("onAutomation"')));
    expect(delegate, contains('removeObject(forKey: "pending_automation")'));
    // The link the Shortcut opens, on a cold start and while it runs.
    expect(delegate, contains('case "getInitialLink":'));
    expect(delegate, contains('links.invokeMethod("onDeepLink", arguments: url.absoluteString)'));
    // On the UIScene lifecycle a link comes to the scene: in its connection
    // options on a cold start, to openURLContexts while the app runs.
    expect(delegate, contains('@objc(scene:willConnectToSession:options:)'));
    expect(delegate, contains('@objc(scene:openURLContexts:)'));
    final intents = read('ios/Runner/ZestSSHIntents.swift');
    expect(intents, contains('components.host = "execute"'));
    expect(intents, contains('await UIApplication.shared.open(url)'));
    // And the app asks before a link runs anything.
    expect(read('lib/services/deep_link_service.dart'), contains('if (!await requireConfirmation(\'execute\', command, connectionId)) {'));
  });

  test('Linux runs one ZestSSH a session, hands a second start\'s link to it, and its bundle can register the scheme', () {
    final app = read('linux/runner/my_application.cc');
    expect(app, contains('"flags",\n                                     G_APPLICATION_HANDLES_OPEN, nullptr));'));
    expect(app, isNot(contains('"flags",\n                                     G_APPLICATION_NON_UNIQUE')));
    // A terminal command runs on its own, as lib/main.dart reads it.
    expect(app, contains('strcmp(args[0], "admin") == 0'));
    expect(app, contains('G_APPLICATION_NON_UNIQUE));'));
    expect(app, contains('kDeepLinkChannel[] = "$channel"'));
    expect(app, contains('"getInitialLink"'));
    expect(app, contains('"onDeepLink"'));
    expect(app, contains('G_APPLICATION_CLASS(klass)->open = my_application_open;'));
    expect(app, contains('g_application_get_is_remote(application)'));
    expect(app, contains('gtk_window_present(self->window);'));

    final script = read('linux/packaging/install-desktop-entry.sh');
    expect(script, contains('MimeType=x-scheme-handler/zestssh;'));
    expect(script, contains(r'Exec="$here/zestssh" %u'));
    expect(script, contains('xdg-mime default com.affluentlabs.zestssh.desktop x-scheme-handler/zestssh'));
    expect(read('linux/CMakeLists.txt'), contains('install(PROGRAMS "\${CMAKE_CURRENT_SOURCE_DIR}/packaging/install-desktop-entry.sh"'));
    // The .desktop name is the app's id, which GTK gives its windows.
    expect(read('linux/CMakeLists.txt'), contains('set(APPLICATION_ID "com.affluentlabs.zestssh")'));
  });

  // ssh:// links (5.0): a host named on a wiki or a web page opens Quick
  // connect with it typed in (lib/features/hosts/ssh_link.dart). Every
  // native filter takes them beside zestssh://, the scheme only, in any
  // case; and the app is registered for them without taking them from an
  // app already set for them.
  group('ssh:// links', () {
    test('every native filter takes ssh:// beside zestssh://, the scheme only, in any case', () {
      final linux = read('linux/runner/my_application.cc');
      expect(linux, contains('return text != nullptr && (g_ascii_strncasecmp(text, "zestssh://", 10) == 0 ||\n'
          '                             g_ascii_strncasecmp(text, "ssh://", 6) == 0);'));
      // Where a second start picks its link, and where the running one takes it.
      expect(linux, contains('if (is_app_link(*a)) {'));
      expect(linux, contains('if (is_app_link(uri)) {'));
      expect(linux, isNot(contains('is_zestssh_link')));

      final mac = read('macos/Runner/MainFlutterWindow.swift');
      expect(mac, contains('MainFlutterWindow.isAppLink(text) else {'));
      expect(mac, contains('let lower = text.lowercased()\n    return lower.hasPrefix("zestssh://") || lower.hasPrefix("ssh://")'));

      final ios = read('ios/Runner/AppDelegate.swift');
      expect(ios, contains('let scheme = url.scheme?.lowercased()\n    return scheme == "zestssh" || scheme == "ssh"'));
      // (Windows: test/services/windows_single_instance_test.dart and the
      // harness test/windows_runner builds and runs.)
    });

    test('Android offers the app for ssh:// in a browsable filter of its own, the scheme only', () {
      final manifest = read('android/app/src/main/AndroidManifest.xml');
      final filters = [for (final m in RegExp(r'<intent-filter>(.*?)</intent-filter>', dotAll: true).allMatches(manifest)) m[1]!];
      final ssh = filters.where((f) => f.contains('android:scheme="ssh"')).toList();
      expect(ssh, hasLength(1));
      for (final part in [
        'android.intent.action.VIEW',
        'android.intent.category.DEFAULT',
        'android.intent.category.BROWSABLE',
      ]) {
        expect(ssh.single, contains('"$part"'), reason: part);
      }
      expect(RegExp('<data ').allMatches(ssh.single).length, 1, reason: 'no host or path narrows it');
      final own = filters.singleWhere((f) => f.contains('android:scheme="zestssh"'));
      expect(own, isNot(contains('android:scheme="ssh"')), reason: "zestssh's filter gains no scheme");
    });

    test('an iPhone and a Mac declare ssh in a URL type of its own, as a viewer', () {
      for (final path in ['ios/Runner/Info.plist', 'macos/Runner/Info.plist']) {
        final plist = read(path);
        expect(
          RegExp(r'<dict>\s*<key>CFBundleTypeRole</key>\s*<string>Viewer</string>\s*'
                  r'<key>CFBundleURLName</key>\s*<string>com\.affluentlabs\.zestssh\.ssh</string>\s*'
                  r'<key>CFBundleURLSchemes</key>\s*<array>\s*<string>ssh</string>\s*</array>\s*</dict>')
              .hasMatch(plist),
          isTrue,
          reason: path,
        );
        // The app's own type keeps its one scheme.
        expect(RegExp(r'<string>zestssh</string>\s*</array>').hasMatch(plist), isTrue, reason: path);
      }
    });

    test("Windows' installer offers the app in Default apps, writes the ssh key only where none is, and removes only its own", () {
      final iss = read('installer/zestssh_setup.iss');
      // A capable handler: a ProgID, its capabilities, registered.
      // Root HKA: this account's registry, or the PC's for an install for all
      // accounts (test/installer/windows_setup_script_test.dart).
      expect(iss, contains(r'Root: HKA; Subkey: "Software\Classes\ZestSSH.ssh\shell\open\command"; ValueType: string; ValueName: ""; ValueData: """{app}\{#MyAppExeName}"" ""%1"""; Flags: uninsdeletekey'));
      expect(iss, contains(r'Root: HKA; Subkey: "Software\AffluentLabs\ZestSSH\Capabilities\URLAssociations"; ValueType: string; ValueName: "ssh"; ValueData: "ZestSSH.ssh"; Flags: uninsdeletekey'));
      expect(iss, contains(r'Root: HKA; Subkey: "Software\RegisteredApplications"; ValueType: string; ValueName: "{#MyAppName}"; ValueData: "Software\AffluentLabs\ZestSSH\Capabilities"; Flags: uninsdeletevalue'));
      // Software\Classes\ssh: each entry only where it is free, and none
      // left to Inno's own uninstall log (it would remove another app's).
      final sshKey = iss.split('\n').where((l) => l.contains(r'Subkey: "Software\Classes\ssh')).toList();
      expect(sshKey, hasLength(4));
      for (final entry in sshKey) {
        expect(entry, endsWith('; Check: SshSchemeIsFree'), reason: entry);
        expect(entry, isNot(contains('uninsdelete')), reason: entry);
      }
      expect(sshKey.last, contains(r'Subkey: "Software\Classes\ssh\shell\open\command"; ValueType: string; ValueName: ""; ValueData: """{app}\{#MyAppExeName}"" ""%1"""'));
      // Free: no ssh key for this user or the PC, no app chosen in Default
      // apps; or the key opens ZestSSH already. Decided once, before the
      // first entry writes the key.
      expect(iss, contains("SshSchemeFree := SshSchemeIsOurs() or\n      ((not RegKeyExists(HKEY_CLASSES_ROOT, 'ssh')) and\n"
          r"       (not RegKeyExists(HKEY_CURRENT_USER, 'Software\Microsoft\Windows\Shell\Associations\UrlAssociations\ssh\UserChoice')));"));
      expect(iss, contains('if not SshSchemeDecided then'));
      expect(iss, contains(r"""(Pos(Lowercase('\{#MyAppExeName}" "%1"'), Lowercase(Command)) > 0);"""));
      // Removed on uninstall only while it still opens ZestSSH.
      expect(iss, contains("if SshSchemeIsOurs() then\n    RegDeleteKeyIncludingSubkeys(HKA, 'Software\\Classes\\ssh');"));
      expect(iss, contains('    RemoveFromPath(ExpandConstant(\'{app}\'));\n    RemoveSshSchemeIfOurs();'));
      expect(iss, contains('\nChangesAssociations=yes\n'));
    });

    test('the Store package declares ssh beside zestssh (msix reads a comma-separated list)', () {
      expect(read('pubspec.yaml'), contains('\n  protocol_activation: zestssh, ssh\n'));
    });

    test("Linux: the tarball's entry lists ssh:// and sets it only where no app is set; the packages list it", () {
      final script = read('linux/packaging/install-desktop-entry.sh');
      expect(script, contains('MimeType=x-scheme-handler/zestssh;x-scheme-handler/ssh;'));
      expect(script, contains(r'if [ -z "$(xdg-mime query default x-scheme-handler/ssh 2>/dev/null || true)" ]; then'
          '\n    xdg-mime default com.affluentlabs.zestssh.desktop x-scheme-handler/ssh\n'));
      expect(RegExp('xdg-mime default com.affluentlabs.zestssh.desktop x-scheme-handler/ssh').allMatches(script).length, 1,
          reason: 'never set unasked');
      final packages = read('tool/linux/build_linux_repo.sh');
      expect(packages, contains('MimeType=x-scheme-handler/zestssh;x-scheme-handler/ssh;'));
      expect(packages, isNot(contains('xdg-mime default')), reason: 'a package sets no default');
    });
  });
}
