import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:zestssh/features/button_bar/zest_action.dart';

// Button bars (5.0, as SecureCRT has them): a row of buttons, each with a
// label, an optional icon and colour, and one action ([ZestAction]). A person
// keeps a default bar, and a bar of a host or of a group: a session shows its
// host's bar where it has one, else its group's, else the default bar.

/// The most buttons a bar keeps.
const int kButtonBarMax = 40;

/// The longest label of a button.
const int kButtonLabelMax = 64;

/// One button of a bar.
@immutable
class BarButton {
  const BarButton({required this.id, required this.label, required this.action, this.icon, this.color});

  /// Its own id within the bar (what an edit or a delete names).
  final String id;

  final String label;

  /// Its icon, by its code point in the folder icon catalog
  /// (folder_icon_catalog.dart), where it has one.
  final int? icon;

  /// Its colour, as an index of AppColors.labelPalette, where it has one.
  final int? color;

  final ZestAction action;

  BarButton copyWith({String? label, ZestAction? action, int? Function()? icon, int? Function()? color}) => BarButton(
        id: id,
        label: label ?? this.label,
        action: action ?? this.action,
        icon: icon == null ? this.icon : icon(),
        color: color == null ? this.color : color(),
      );

  Map<String, Object> toJson() => {
        'id': id,
        'label': label,
        'icon': ?icon,
        'color': ?color,
        'action': action.toJson(),
      };

  /// [raw] read as a button, held to what the app writes; null where it is
  /// none (no label, no usable action).
  static BarButton? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'];
    final label = raw['label'];
    if (id is! String || id.isEmpty || id.length > 64) return null;
    if (label is! String) return null;
    final trimmed = label.trim();
    if (trimmed.isEmpty) return null;
    final action = ZestAction.fromJson(raw['action']);
    if (action == null || !action.usable) return null;
    final icon = raw['icon'];
    final color = raw['color'];
    return BarButton(
      id: id,
      label: trimmed.length > kButtonLabelMax ? trimmed.substring(0, kButtonLabelMax) : trimmed,
      action: action,
      icon: icon is int && icon > 0 && icon <= 0x10FFFF ? icon : null,
      color: color is int && color >= 0 && color < 64 ? color : null,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is BarButton &&
      other.id == id &&
      other.label == label &&
      other.icon == icon &&
      other.color == color &&
      other.action == action;

  @override
  int get hashCode => Object.hash(id, label, icon, color, action);
}

/// A new button's id.
String newButtonId([Random? random]) {
  final r = random ?? Random.secure();
  return List.generate(12, (_) => r.nextInt(36).toRadixString(36)).join();
}

/// The buttons of a bar as they are kept: `{"v":1,"buttons":[...]}`.
String encodeButtons(List<BarButton> buttons) =>
    jsonEncode({'v': 1, 'buttons': [for (final b in buttons.take(kButtonBarMax)) b.toJson()]});

/// The buttons kept as [raw] ([encodeButtons]); what is not a button is left
/// out, so a bar from a newer version or a file shows what this one knows.
/// None where [raw] is not a bar at all.
List<BarButton> decodeButtons(String? raw) {
  if (raw == null || raw.isEmpty) return const [];
  try {
    final decoded = jsonDecode(raw);
    final list = decoded is Map ? decoded['buttons'] : null;
    if (list is! List) return const [];
    final seen = <String>{};
    final out = <BarButton>[];
    for (final e in list) {
      final b = BarButton.fromJson(e);
      if (b == null || !seen.add(b.id)) continue;
      out.add(b);
      if (out.length >= kButtonBarMax) break;
    }
    return out;
  } catch (_) {
    return const [];
  }
}

/// [raw] held to what the app writes ([decodeButtons], then [encodeButtons]):
/// what a restore keeps of a bar that came from somewhere else.
String sanitizeButtons(Object? raw) => encodeButtons(decodeButtons(raw is String ? raw : null));

/// Whose bar it is.
enum ButtonBarScopeKind { defaultBar, host, group }

/// A bar's owner: the default bar, a host's or a group's. Its [id] is the
/// bar's id in the database, the same on every device.
@immutable
class ButtonBarScope {
  const ButtonBarScope._(this.kind, [this.targetId = '']);

  static const ButtonBarScope defaultBar = ButtonBarScope._(ButtonBarScopeKind.defaultBar);

  const ButtonBarScope.host(String connectionId) : this._(ButtonBarScopeKind.host, connectionId);

  const ButtonBarScope.group(String groupId) : this._(ButtonBarScopeKind.group, groupId);

  final ButtonBarScopeKind kind;

  /// The host's or the group's id.
  final String targetId;

  String get id => switch (kind) {
        ButtonBarScopeKind.defaultBar => 'default',
        ButtonBarScopeKind.host => 'host:$targetId',
        ButtonBarScopeKind.group => 'group:$targetId',
      };

  /// The scope a bar's [id] names; null where it names none (what a restore
  /// skips).
  static ButtonBarScope? parse(String id) {
    if (id == 'default') return defaultBar;
    final colon = id.indexOf(':');
    if (colon < 0) return null;
    final target = id.substring(colon + 1);
    if (target.isEmpty || target.length > kZestActionIdMax || target.contains(RegExp(r'\s'))) return null;
    return switch (id.substring(0, colon)) {
      'host' => ButtonBarScope.host(target),
      'group' => ButtonBarScope.group(target),
      _ => null,
    };
  }

  @override
  bool operator ==(Object other) => other is ButtonBarScope && other.kind == kind && other.targetId == targetId;

  @override
  int get hashCode => Object.hash(kind, targetId);
}

/// The bar a session of the host [connectionId] in the group [groupId] shows,
/// of [bars] (by id): the host's where it has one, else its group's, else the
/// default bar. A bar that is there wins even when it has no buttons: a host
/// can have none where the others have some. Null where there is none.
ButtonBarScope? barScopeFor(Map<String, List<BarButton>> bars, {String? connectionId, String? groupId}) {
  if (connectionId != null && connectionId.isNotEmpty) {
    final host = ButtonBarScope.host(connectionId);
    if (bars.containsKey(host.id)) return host;
  }
  if (groupId != null && groupId.isNotEmpty) {
    final group = ButtonBarScope.group(groupId);
    if (bars.containsKey(group.id)) return group;
  }
  return bars.containsKey(ButtonBarScope.defaultBar.id) ? ButtonBarScope.defaultBar : null;
}
