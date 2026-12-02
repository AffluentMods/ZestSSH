// Button bars and keys that send (5.0): the one action model they share, a
// bar's buttons as they are kept, whose bar a session shows, and which keys
// may send.

import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/features/button_bar/button_bar.dart';
import 'package:zestssh/features/button_bar/key_mappings.dart';
import 'package:zestssh/features/button_bar/zest_action.dart';
import 'package:zestssh/features/shortcuts/shortcut_action.dart';
import 'package:zestssh/features/shortcuts/shortcut_key.dart';
import 'package:zestssh/providers/shortcut_overrides_provider.dart';

void main() {
  group('One action, as a button and a key hold it', () {
    test('each kind goes out and back as it was', () {
      const actions = [
        ZestAction.text('sudo systemctl restart nginx', enter: true),
        ZestAction.text('cd /srv'),
        ZestAction.snippet('snip-1'),
        ZestAction.script('script-1'),
        ZestAction.workflow('wf-1'),
        ZestAction.app(ShortcutAction.findInTerminal),
      ];
      for (final a in actions) {
        expect(ZestAction.fromJson(jsonDecode(jsonEncode(a.toJson()))), a, reason: '${a.kind}');
      }
    });

    test('what came from elsewhere is held to what the app writes', () {
      expect(ZestAction.fromJson({'kind': 'shell', 'text': 'rm -rf /'}), isNull, reason: 'an unknown kind');
      expect(ZestAction.fromJson({'kind': 'text', 'text': ''}), isNull, reason: 'no text');
      expect(ZestAction.fromJson({'kind': 'text', 'text': 'x' * (kZestActionTextMax + 1)}), isNull);
      expect(ZestAction.fromJson({'kind': 'snippet', 'id': ''}), isNull);
      expect(ZestAction.fromJson({'kind': 'snippet', 'id': 'x' * 200}), isNull);
      expect(ZestAction.fromJson({'kind': 'app', 'action': 'screenDisplay1'}), isNull,
          reason: "a remote screen's display is no app action a button offers");
      expect(ZestAction.fromJson({'kind': 'app', 'action': 'nope'}), isNull);
      expect(ZestAction.fromJson('text'), isNull);
      expect(ZestAction.fromJson({'kind': 'text', 'text': 'ls', 'enter': 'yes'})!.enter, isFalse,
          reason: 'only true presses Enter');
    });
  });

  group('A bar as it is kept', () {
    BarButton button(String id, {String label = 'Restart'}) =>
        BarButton(id: id, label: label, action: const ZestAction.text('uptime', enter: true));

    test('its buttons go out and back in their order, with their icons and colours', () {
      final buttons = [
        button('a'),
        const BarButton(id: 'b', label: 'Logs', action: ZestAction.snippet('s1'), icon: 0xe001, color: 3),
      ];
      expect(decodeButtons(encodeButtons(buttons)), buttons);
    });

    test('what is no button is left out, the rest kept', () {
      final raw = jsonEncode({
        'v': 1,
        'buttons': [
          {'id': 'a', 'label': '  Deploy  ', 'action': {'kind': 'text', 'text': 'make deploy'}},
          {'id': 'b', 'label': '', 'action': {'kind': 'text', 'text': 'x'}},
          {'id': 'c', 'label': 'Bad', 'action': {'kind': 'launch'}},
          {'id': 'a', 'label': 'Twice', 'action': {'kind': 'text', 'text': 'y'}},
          {'id': 'd', 'label': 'L' * 100, 'action': {'kind': 'snippet', 'id': 's'}, 'color': -1, 'icon': 'x'},
          'junk',
        ],
      });
      final got = decodeButtons(raw);
      expect([for (final b in got) b.id], ['a', 'd']);
      expect(got.first.label, 'Deploy');
      expect(got.last.label.length, kButtonLabelMax);
      expect(got.last.color, isNull);
      expect(got.last.icon, isNull);
      expect(decodeButtons('not json'), isEmpty);
      expect(decodeButtons(null), isEmpty);
    });

    test('a bar keeps forty buttons at most', () {
      final many = [for (var i = 0; i < 60; i++) button('b$i')];
      expect(decodeButtons(encodeButtons(many)), hasLength(kButtonBarMax));
    });
  });

  group('Whose bar a session shows', () {
    test('its host beats its group, its group beats the default bar', () {
      final bars = {
        'default': <BarButton>[],
        'group:g1': <BarButton>[],
        'host:h1': <BarButton>[],
      };
      expect(barScopeFor(bars, connectionId: 'h1', groupId: 'g1'), const ButtonBarScope.host('h1'));
      expect(barScopeFor(bars, connectionId: 'h2', groupId: 'g1'), const ButtonBarScope.group('g1'));
      expect(barScopeFor(bars, connectionId: 'h2', groupId: 'g2'), ButtonBarScope.defaultBar);
      expect(barScopeFor(bars), ButtonBarScope.defaultBar);
      expect(barScopeFor(const {}, connectionId: 'h1'), isNull);
    });

    test("a bar's id names whose it is, and nothing else is one", () {
      for (final s in [ButtonBarScope.defaultBar, const ButtonBarScope.host('h1'), const ButtonBarScope.group('g1')]) {
        expect(ButtonBarScope.parse(s.id), s);
      }
      for (final id in ['', 'host:', 'tab:t1', 'group:a b', 'hosts:h1', 'default2']) {
        expect(ButtonBarScope.parse(id), isNull, reason: id);
      }
    });
  });

  group('Which keys may send', () {
    final ctrlAltR = ShortcutKey(keyId: LogicalKeyboardKey.keyR.keyId, ctrl: true, alt: true);
    final f5 = ShortcutKey(keyId: LogicalKeyboardKey.f5.keyId);

    test('a key with Ctrl, Alt or Cmd held, or a function key; never a letter or Enter alone', () {
      expect(keyCanSend(ctrlAltR), isTrue);
      expect(keyCanSend(f5), isTrue);
      expect(keyCanSend(ShortcutKey(keyId: LogicalKeyboardKey.keyR.keyId)), isFalse);
      expect(keyCanSend(ShortcutKey(keyId: LogicalKeyboardKey.keyR.keyId, shift: true)), isFalse);
      expect(keyCanSend(ShortcutKey(keyId: LogicalKeyboardKey.enter.keyId)), isFalse);
    });

    test("a key an app shortcut has, another key's, or one the app keeps, is refused, and says which", () {
      final bindings = ShortcutBindings({});
      // Ctrl+Shift+K: the command palette's by default.
      final palette = ShortcutKey(keyId: LogicalKeyboardKey.keyK.keyId, ctrl: true, shift: true);
      final used = keyMappingRefusal(palette, bindings: bindings, mappings: const []);
      expect(used, isA<KeyUsedByShortcut>().having((r) => r.action, 'action', ShortcutAction.commandPalette));
      expect(keyMappingRefusal(ShortcutKey(keyId: LogicalKeyboardKey.keyR.keyId), bindings: bindings, mappings: const []),
          isA<KeyNeedsModifier>());
      for (final kept in [
        ShortcutKey(keyId: LogicalKeyboardKey.keyP.keyId, ctrl: true, shift: true),
        ShortcutKey(keyId: LogicalKeyboardKey.digit3.keyId, ctrl: true),
        ShortcutKey(keyId: LogicalKeyboardKey.arrowLeft.keyId, alt: true),
      ]) {
        expect(keyMappingRefusal(kept, bindings: bindings, mappings: const []), isA<KeyReserved>());
      }
      final mine = [KeyMapping(ctrlAltR, const ZestAction.text('uptime', enter: true))];
      expect(keyMappingRefusal(ctrlAltR, bindings: bindings, mappings: mine), isA<KeyUsedByMapping>());
      expect(keyMappingRefusal(ctrlAltR, bindings: bindings, mappings: mine, replacing: ctrlAltR), isNull,
          reason: 'the key being changed keeps its own key');
      expect(keyMappingRefusal(f5, bindings: bindings, mappings: mine), isNull);
      // A shortcut moved off its default frees the key, and one moved onto a key takes it.
      final moved = ShortcutBindings({ShortcutAction.commandPalette: f5});
      expect(keyMappingRefusal(palette, bindings: moved, mappings: const []), isNull);
      expect(keyMappingRefusal(f5, bindings: moved, mappings: const []), isA<KeyUsedByShortcut>());
    });

    test('kept keys go out and back; what is no key that sends is left out', () {
      final mappings = [
        KeyMapping(ctrlAltR, const ZestAction.text('sudo -i', enter: true)),
        KeyMapping(f5, const ZestAction.snippet('s1')),
      ];
      expect(decodeKeyMappings(encodeKeyMappings(mappings)), mappings);
      final raw = jsonEncode([
        {'key': ctrlAltR.toJson(), 'action': {'kind': 'text', 'text': 'a'}},
        {'key': ctrlAltR.toJson(), 'action': {'kind': 'text', 'text': 'twice'}},
        {'key': {'keyId': LogicalKeyboardKey.keyA.keyId}, 'action': {'kind': 'text', 'text': 'letter'}},
        {'key': f5.toJson(), 'action': {'kind': 'workflow', 'id': 'w'}},
        {'key': f5.toJson(), 'action': {'kind': 'app', 'action': 'paste'}},
      ]);
      final got = decodeKeyMappings(raw);
      expect(got, [KeyMapping(ctrlAltR, const ZestAction.text('a'))]);
      expect(decodeKeyMappings('[oops'), isEmpty);
    });
  });
}
