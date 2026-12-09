/// Named AI profiles (5.2): each a provider, its address (a compatible service), the model picked for
/// each provider and a name the person gave it, so that more than one model can be kept set up and
/// switched between. Kept in the settings store as the account profile's own, never synced; each
/// profile's keys in this device's keychain.
///
/// Where a profile's key is kept ([aiKeySlotsFor]): before profiles there was one keychain slot for
/// each provider (`ai_key_anthropic`, ...), and the profile made from those settings goes on using
/// them: it "claims" those providers. A profile made later claims the providers no other profile
/// does, and keeps the others in slots of its own (`ai_key_p_<id>_<provider>`). No key is ever
/// moved from one slot to another, so a first start with profiles cannot lose one. Every slot is
/// under the `ai_key_` names the device seals ([SecretSeal]).
library;

import 'dart:convert';
import 'dart:math';

import 'package:zestssh/features/ai/ai_provider.dart';

/// The settings store's keys: the list (no key in it) and the profile in use.
const kAiProfilesKey = 'ai_profiles';
const kAiProfileActiveKey = 'ai_profile_active';

/// At most this many profiles: enough for real use, few enough that the list is never one to page.
const kAiMaxProfiles = 8;

/// The longest name a profile may have.
const kAiProfileNameMax = 40;

/// The keychain names a profile's own slots start with (Clear all data deletes every one).
const kAiOwnSlotPrefix = 'ai_key_p_';

class AiProfile {
  const AiProfile({
    required this.id,
    required this.name,
    required this.kind,
    this.models = const {},
    this.baseUrl = '',
    this.claims = const {},
  });

  /// 16 random bytes in hex; never shown. Names the profile's own keychain slots.
  final String id;

  /// What the person called it; empty for the one made from the settings before profiles, which is
  /// shown by its provider's name until named.
  final String name;
  final AiProviderKind kind;

  /// The model picked for each provider (none: its default).
  final Map<AiProviderKind, String> models;

  /// A compatible service's address, as typed.
  final String baseUrl;

  /// The providers whose key this profile keeps in the provider's own slot (see the library's note).
  final Set<AiProviderKind> claims;

  AiProfile copyWith({String? name, AiProviderKind? kind, Map<AiProviderKind, String>? models, String? baseUrl}) =>
      AiProfile(
        id: id,
        name: name ?? this.name,
        kind: kind ?? this.kind,
        models: models ?? this.models,
        baseUrl: baseUrl ?? this.baseUrl,
        claims: claims,
      );

  Map<String, Object?> toJson() => {
        'id': id,
        'name': name,
        'kind': kind.key,
        'models': {for (final e in models.entries) e.key.key: e.value},
        'base_url': baseUrl,
        'claims': [for (final k in claims) k.key],
      };

  /// A profile read back; null for one that is not whole (it is left out, never guessed at).
  static AiProfile? fromJson(Object? json) {
    if (json is! Map) return null;
    final id = json['id'];
    if (id is! String || !_id.hasMatch(id)) return null;
    final name = json['name'];
    final models = json['models'];
    final claims = json['claims'];
    final base = json['base_url'];
    return AiProfile(
      id: id,
      name: name is String ? aiProfileName(name) : '',
      kind: AiProviderKind.fromKey(json['kind'] is String ? json['kind'] as String : null),
      models: {
        if (models is Map)
          for (final e in models.entries)
            if (e.key is String && e.value is String && (e.value as String).isNotEmpty)
              AiProviderKind.fromKey(e.key as String): e.value as String,
      },
      baseUrl: base is String ? base : '',
      claims: {
        if (claims is List)
          for (final c in claims)
            if (c is String) AiProviderKind.fromKey(c),
      },
    );
  }
}

final _id = RegExp(r'^[0-9a-f]{32}$');

/// A new profile's id: 16 random bytes in hex.
String newAiProfileId([Random? random]) {
  final r = random ?? Random.secure();
  return [for (var i = 0; i < 16; i++) r.nextInt(256).toRadixString(16).padLeft(2, '0')].join();
}

/// [raw] as a profile's name: on one line, no control characters, trimmed, at most
/// [kAiProfileNameMax] characters.
String aiProfileName(String raw) {
  final one = raw.replaceAll(RegExp(r'[\x00-\x1f\x7f]'), ' ').replaceAll(RegExp(r'\s+'), ' ').trim();
  return one.length <= kAiProfileNameMax ? one : one.substring(0, kAiProfileNameMax).trim();
}

/// The list kept under [kAiProfilesKey], or null where none is kept (or it cannot be read): then the
/// settings from before profiles make the first one ([aiProfileFromBefore]).
List<AiProfile>? aiProfilesFromStore(String? raw) {
  if (raw == null || raw.isEmpty) return null;
  try {
    final list = jsonDecode(raw);
    if (list is! List) return null;
    final seen = <String>{};
    final out = <AiProfile>[
      for (final j in list)
        if (AiProfile.fromJson(j) case final p? when seen.add(p.id)) p,
    ];
    if (out.isEmpty) return null;
    // A provider's own slot is one profile's: a list that says otherwise (edited by hand) keeps the
    // first claim only.
    final claimed = <AiProviderKind>{};
    return [
      for (final p in out.take(kAiMaxProfiles))
        AiProfile(
          id: p.id,
          name: p.name,
          kind: p.kind,
          models: p.models,
          baseUrl: p.baseUrl,
          claims: {for (final k in p.claims) if (claimed.add(k)) k},
        ),
    ];
  } catch (_) {
    return null;
  }
}

String aiProfilesToStore(List<AiProfile> profiles) => jsonEncode([for (final p in profiles) p.toJson()]);

/// The first profile, made from the settings before profiles: their provider, address and models,
/// keeping every provider's key where it was (it claims them all).
AiProfile aiProfileFromBefore({
  required String id,
  required AiProviderKind kind,
  required Map<AiProviderKind, String> models,
  required String baseUrl,
}) =>
    AiProfile(id: id, name: '', kind: kind, models: models, baseUrl: baseUrl, claims: AiProviderKind.values.toSet());

/// A new profile among [others]: it claims the providers none of them does.
AiProfile aiNewProfile({required String id, required String name, required AiProviderKind kind, required List<AiProfile> others}) {
  final taken = {for (final p in others) ...p.claims};
  return AiProfile(
    id: id,
    name: aiProfileName(name),
    kind: kind,
    claims: {for (final k in AiProviderKind.values) if (!taken.contains(k)) k},
  );
}

/// Where [profile] keeps its key for [kind], and (a compatible service) the address that key is for.
({String key, String origin}) aiKeySlotsFor(String profileId, Set<AiProviderKind> claims, AiProviderKind kind) {
  if (claims.contains(kind)) {
    return (key: 'ai_key_${kind.key}', origin: kind.typedAddress ? 'ai_key_compatible_origin' : '');
  }
  return (
    key: '$kAiOwnSlotPrefix${profileId}_${kind.key}',
    origin: kind.typedAddress ? '$kAiOwnSlotPrefix${profileId}_origin' : '',
  );
}

/// Every keychain name [profile] may keep something under (removing it deletes them).
List<String> aiKeySlotNamesOf(AiProfile profile) => [
      for (final k in AiProviderKind.values) ...[
        aiKeySlotsFor(profile.id, profile.claims, k).key,
        if (k.typedAddress) aiKeySlotsFor(profile.id, profile.claims, k).origin,
      ],
    ];
