// The tray's menu while ZestSSH is locked. The desktop shell pushes the
// monitored hosts to the tray ("Connect to", each with its health); when the
// app locks the shell goes, nothing updated the tray any more, and its menu
// went on naming every monitored host to whoever was at the computer. Now the
// list is left out while the app is locked and is back once it is unlocked.

import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/l10n/l10n_global.dart';
import 'package:zestssh/services/tray_service.dart';
import 'package:zestssh/utils/platform_utils.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const tray = MethodChannel('tray_manager');
  final en = lookupAppLocalizations(const Locale('en'));
  final menus = <String>[];

  setUpAll(() => L10nGlobal.update(en));

  setUp(() {
    menus.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(tray, (call) async {
      if (call.method == 'setContextMenu') menus.add(jsonEncode(call.arguments));
      return null;
    });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(tray, null);
  });

  test('the menu names no monitored host while the app is locked, and names them again once it is unlocked', () async {
    await TrayService.init();
    final service = TrayService.instance!;
    addTearDown(service.dispose);
    Future<void> settled() => Future<void>.delayed(Duration.zero);

    service.updateMonitorState(critical: 1, warning: 0, hosts: const [
      TrayHostEntry(id: 'a', label: 'web-01 (192.168.10.21)'),
      TrayHostEntry(id: 'b', label: 'db-01 (192.168.10.22)'),
    ]);
    await settled();
    expect(menus.last, contains('web-01'));
    expect(menus.last, contains('db-01'));
    expect(menus.last, contains(en.trayConnectTo));

    // Locked: the shell that fills the list is gone, and pushes nothing more.
    service.setLocked(true);
    await settled();
    expect(menus.last, isNot(contains('web-01')));
    expect(menus.last, isNot(contains('db-01')));
    expect(menus.last, isNot(contains('192.168.10.')));
    expect(menus.last, isNot(contains(en.trayConnectTo)));
    // What says nothing of a host stays: show the window, quit, the counts.
    expect(menus.last, contains(en.trayShowWindow));
    expect(menus.last, contains(en.trayQuit));
    expect(menus.last, contains(en.trayCriticalCount(1)));

    // A push while locked (the monitors go on) names nothing either.
    service.updateMonitorState(critical: 0, warning: 0, hosts: const [
      TrayHostEntry(id: 'a', label: 'web-01 (192.168.10.21)'),
    ]);
    await settled();
    expect(menus.last, isNot(contains('web-01')));

    service.setLocked(false);
    await settled();
    expect(menus.last, contains('web-01'));
    expect(menus.last, contains(en.trayConnectTo));
  }, skip: !isDesktopPlatform);

  test('the tray is told of every lock and unlock, where the pop-out windows are', () {
    final main = File('lib/main.dart').readAsStringSync().replaceAll('\r\n', '\n');
    final listener = main.indexOf('_sharedContainer!.listen<bool>(\n        isAppLockedProvider, (_, locked) {');
    expect(listener, greaterThan(0));
    final end = main.indexOf('\n      );', listener);
    expect(main.substring(listener, end), contains('TrayService.instance?.setLocked(locked);'));
  });
}
