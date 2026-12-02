import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/services/deep_link_service.dart';
import 'package:zestssh/services/shortcut_service.dart';

/// The app icon's shortcuts on a phone. Android has three fixed ones in its
/// manifest (New host, Import SSH config, Snippets) and an iPhone had none
/// (platform parity audit, November 2026): an iPhone or iPad now has the same
/// three, each opening its link, in the places the recent hosts leave (iOS
/// shows four). A recent host keeps its place.
void main() {
  final en = lookupAppLocalizations(const Locale('en'));
  final now = DateTime.utc(2026, 11, 24);
  Connection host(int i) => Connection(
        id: 'h$i',
        label: 'web-0$i',
        host: '10.0.0.$i',
        port: 22,
        colorIndex: 0,
        protocol: 'ssh',
        zlibCompression: false,
        keepAliveSeconds: 0,
        envVars: '',
        forwardAgent: false,
        compatibilityMode: false,
        sortOrder: 0,
        sizeTier: 1,
        pinned: false,
        monitored: false,
        createdAt: now,
        updatedAt: now,
      );
  List<Connection> hosts(int n) => [for (var i = 0; i < n; i++) host(i)];

  test('an iPhone or iPad: recent hosts first, the other fixed ones where they leave room, New host always last', () {
    List<String> types(int n) =>
        [for (final i in ShortcutService.itemsFor(hosts(n), fixed: true, android: false, l10n: en)) i.type];
    const newHost = 'zestssh://connection/new', import = 'zestssh://import/ssh-config', snippets = 'zestssh://snippets';
    expect(types(0), [import, snippets, newHost]);
    expect(types(1), ['connect_h0', import, snippets, newHost]);
    expect(types(2), ['connect_h0', 'connect_h1', import, newHost]);
    expect(types(3), ['connect_h0', 'connect_h1', 'connect_h2', newHost]);
    expect(types(6), ['connect_h0', 'connect_h1', 'connect_h2', newHost]);
    final fixed = ShortcutService.itemsFor(const [], fixed: true, android: false, l10n: en);
    expect([for (final i in fixed) i.localizedTitle], [en.settingsImportSshConfig, en.snippetsTitle, en.appIconShortcutNewHost]);
    final recent = ShortcutService.itemsFor(hosts(1), fixed: true, android: false, l10n: en).first;
    expect(recent.localizedTitle, 'web-00');
    expect(recent.icon, 'ConnectIcon');
  });

  test("Android's fixed ones come from its manifest: its list has the recent hosts only", () {
    final items = ShortcutService.itemsFor(hosts(1), fixed: false, android: true, l10n: en);
    expect([for (final i in items) i.type], ['connect_h0']);
    expect(items.single.icon, 'ic_shortcut_connect');
    expect(ShortcutService.itemsFor(hosts(9), fixed: false, android: true, l10n: en), hasLength(4));
    expect(ShortcutService.itemsFor(const [], fixed: false, android: true, l10n: en), isEmpty);
  });

  test('a fixed shortcut picked opens its link, which the app routes as any link', () async {
    final got = <Uri>[];
    final sub = DeepLinkService.linkStream.listen(got.add);
    addTearDown(sub.cancel);
    for (final link in ShortcutService.fixedLinks) {
      ShortcutService.picked(link);
    }
    await Future<void>.delayed(Duration.zero);
    expect([for (final u in got) '$u'], ShortcutService.fixedLinks);
    expect([for (final u in got) DeepLinkService.uriToRoute(u)], ['/connection/edit', '/import/ssh-config', '/snippets']);
    // A recent host is still its own.
    ShortcutService.picked('connect_h7');
    expect(ShortcutService.consumePendingConnectionId(), 'h7');
    // Nothing else a shortcut's type says is taken for a link.
    ShortcutService.picked('zestssh://execute?connection=web-00&command=reboot');
    await Future<void>.delayed(Duration.zero);
    expect(got, hasLength(3));
  });
}
