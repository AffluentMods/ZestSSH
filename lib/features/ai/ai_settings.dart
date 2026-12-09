/// What the person chose for the in-app AI (5.0): the provider, its model and (a compatible service)
/// its address, kept in the settings store; and the provider's key, kept in this device's keychain
/// only (secure storage): never synced, never in a backup, never shown again but for its last four
/// characters, never in a log or Copy details. Clear all data deletes it.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:zestssh/database/database.dart' show AppDatabase;
import 'package:zestssh/features/ai/ai_anthropic.dart';
import 'package:zestssh/features/ai/ai_openai.dart';
import 'package:zestssh/features/ai/ai_profiles.dart';
import 'package:zestssh/providers/purchase_providers.dart' show isProProvider;
import 'package:zestssh/features/ai/ai_provider.dart';
import 'package:zestssh/features/scripting/host_scope.dart';
import 'package:zestssh/providers/core_providers.dart' show secureStorageProvider, sharedPreferencesProvider;
import 'package:zestssh/services/secret_seal.dart';

/// The settings store's keys.
const kAiProviderKey = 'ai_provider';
const kAiBaseUrlKey = 'ai_base_url';

/// The address last used with each of the two cards of a compatible service (5.2), so that moving
/// from one to the other and back gives the person's own address back, not a preset.
const kAiLocalBaseUrlKey = 'ai_base_url_local';
const kAiCustomBaseUrlKey = 'ai_base_url_custom';

/// The addresses the cards offer (5.2): Ollama's and LM Studio's on this computer, and OpenRouter's.
const kAiOllamaBase = 'http://localhost:11434/v1';
const kAiLmStudioBase = 'http://localhost:1234/v1';
const kAiOpenRouterBase = 'https://openrouter.ai/api/v1';

/// The cards Settings > AI offers (5.2). Local and Custom are both a compatible service underneath
/// ([AiProviderKind.compatible]): Local is one on this computer or a private network, Custom any
/// other (an https one: the address rule is the same for both, [aiAddressProblem]).
enum AiProviderCard { anthropic, openai, local, custom }

/// Whether [baseUrl] is a server on this computer or a private network.
bool aiAddressIsLocal(String baseUrl) {
  final uri = Uri.tryParse(baseUrl.trim());
  return uri != null && uri.host.isNotEmpty && aiHostIsLocal(uri.host);
}

/// The card [settings] stands for.
AiProviderCard aiProviderCardOf(AiSettings settings) => switch (settings.kind) {
      AiProviderKind.anthropic => AiProviderCard.anthropic,
      AiProviderKind.openai => AiProviderCard.openai,
      AiProviderKind.compatible => aiAddressIsLocal(settings.baseUrl) ? AiProviderCard.local : AiProviderCard.custom,
    };
const kAiModelKeyPrefix = 'ai_model_';

/// The keychain's names for each provider's key.
String aiSecretName(AiProviderKind kind) => 'ai_key_${kind.key}';

/// The keychain's name for the address a compatible service's key belongs to ([aiAddressOrigin]).
const kAiCompatibleKeyOriginName = 'ai_key_compatible_origin';

/// Every keychain name the in-app AI keeps a key under, and what it keeps beside one (Clear all data
/// deletes them).
List<String> get kAiSecretNames => [for (final k in AiProviderKind.values) aiSecretName(k), kAiCompatibleKeyOriginName];

/// Where the address [baseUrl] sends: its scheme, host and port (`https://openrouter.ai:443`), which
/// is what a compatible service's key is kept for. Empty for no address.
String aiAddressOrigin(String baseUrl) {
  final uri = Uri.tryParse(baseUrl.trim());
  if (uri == null || !uri.hasScheme || uri.host.isEmpty) return '';
  return '${uri.scheme.toLowerCase()}://${uri.host.toLowerCase()}:${uri.port}';
}

/// The profile in use (5.2: [AiProfile]), as everything that asks the AI reads it.
class AiSettings {
  const AiSettings({
    required this.kind,
    required this.models,
    this.baseUrl = '',
    this.profileId = '',
    this.profileName = '',
    this.claims = _allKinds,
  });

  static const _allKinds = {AiProviderKind.anthropic, AiProviderKind.openai, AiProviderKind.compatible};

  /// The profile's id and name (5.2); the providers whose key it keeps in the provider's own slot.
  final String profileId;
  final String profileName;
  final Set<AiProviderKind> claims;

  /// What the profile is called: its name, else its provider's.
  String get shownName => profileName.isNotEmpty ? profileName : providerName;

  /// Where this profile keeps its key for [kind] ([aiKeySlotsFor]).
  ({String key, String origin}) slotsFor(AiProviderKind kind) => aiKeySlotsFor(profileId, claims, kind);

  final AiProviderKind kind;

  /// The model picked for each provider (none picked: its default).
  final Map<AiProviderKind, String> models;

  /// A compatible service's address, as typed.
  final String baseUrl;

  String get model {
    final picked = models[kind];
    return picked == null || picked.isEmpty ? kind.defaultModel : picked;
  }

  /// The provider's name for the person: its company's, or a compatible service's host.
  String get providerName {
    if (kind.brand.isNotEmpty) return kind.brand;
    final host = Uri.tryParse(baseUrl.trim())?.host ?? '';
    return host.isEmpty ? 'the AI service' : host;
  }

  AiSettings copyWith({AiProviderKind? kind, Map<AiProviderKind, String>? models, String? baseUrl}) => AiSettings(
        kind: kind ?? this.kind,
        models: models ?? this.models,
        baseUrl: baseUrl ?? this.baseUrl,
        profileId: profileId,
        profileName: profileName,
        claims: claims,
      );

  static AiSettings of(AiProfile p) => AiSettings(
        kind: p.kind,
        models: p.models,
        baseUrl: p.baseUrl,
        profileId: p.id,
        profileName: p.name,
        claims: p.claims,
      );
}

final aiSettingsProvider = NotifierProvider<AiSettingsNotifier, AiSettings>(AiSettingsNotifier.new);

/// Every AI profile (5.2), in the order made: read again whenever the one in use, a name or the list
/// changes (each of those sets the settings).
final aiProfilesProvider = Provider<List<AiProfile>>((ref) {
  ref.watch(aiSettingsProvider);
  return ref.read(aiSettingsProvider.notifier).profiles;
});

class AiSettingsNotifier extends Notifier<AiSettings> {
  List<AiProfile> _profiles = const [];

  /// Every profile, in the order made (5.2).
  List<AiProfile> get profiles => _profiles;

  @override
  AiSettings build() {
    final prefs = ref.read(sharedPreferencesProvider);
    final kept = aiProfilesFromStore(prefs.getString(kAiProfilesKey));
    if (kept != null) {
      _profiles = kept;
    } else {
      // The first start with profiles: the settings from before make the first, which keeps every
      // provider's key where it is. Kept at once, so its id stays the same.
      _profiles = [
        aiProfileFromBefore(
          id: newAiProfileId(),
          kind: AiProviderKind.fromKey(prefs.getString(kAiProviderKey)),
          models: {
            for (final k in AiProviderKind.values)
              if ((prefs.getString('$kAiModelKeyPrefix${k.key}') ?? '').isNotEmpty)
                k: prefs.getString('$kAiModelKeyPrefix${k.key}')!,
          },
          baseUrl: prefs.getString(kAiBaseUrlKey) ?? '',
        ),
      ];
      prefs.setString(kAiProfilesKey, aiProfilesToStore(_profiles)).ignore();
    }
    final activeId = prefs.getString(kAiProfileActiveKey);
    final active = _profiles.firstWhere((p) => p.id == activeId, orElse: () => _profiles.first);
    return AiSettings.of(active);
  }

  AiProfile get _active => _profiles.firstWhere((p) => p.id == state.profileId, orElse: () => _profiles.first);

  /// Keeps the list and the profile in use, and the settings from before profiles as the profile in
  /// use has them (an older ZestSSH opened on this device finds the model last used).
  Future<void> _keep(List<AiProfile> profiles, AiProfile active) async {
    _profiles = profiles;
    state = AiSettings.of(active);
    final prefs = ref.read(sharedPreferencesProvider);
    await prefs.setString(kAiProfilesKey, aiProfilesToStore(profiles));
    await prefs.setString(kAiProfileActiveKey, active.id);
    await prefs.setString(kAiProviderKey, active.kind.key);
    await prefs.setString(kAiBaseUrlKey, active.baseUrl);
    for (final e in active.models.entries) {
      await prefs.setString('$kAiModelKeyPrefix${e.key.key}', e.value);
    }
  }

  Future<void> _edit(AiProfile Function(AiProfile p) change) async {
    final next = change(_active);
    await _keep([for (final p in _profiles) p.id == next.id ? next : p], next);
  }

  Future<void> setKind(AiProviderKind kind) => _edit((p) => p.copyWith(kind: kind));

  Future<void> setModel(String model) => _edit((p) => p.copyWith(models: {...p.models, p.kind: model}));

  /// The profile [id] in use from now on. Saved AI profiles are Squeezed's (5.2): on the free plan
  /// the profile in use stays in use.
  Future<void> use(String id) async {
    if (!ref.read(isProProvider)) return;
    final p = _profiles.where((p) => p.id == id).firstOrNull;
    if (p != null) await _keep(_profiles, p);
  }

  /// A new profile named [name] for [kind], in use from now on; null where [kAiMaxProfiles] are kept
  /// already, the name is empty, or on the free plan (saved AI profiles are Squeezed's, 5.2: one AI
  /// set up is free).
  Future<AiProfile?> create(String name, AiProviderKind kind) async {
    if (!ref.read(isProProvider)) return null;
    if (_profiles.length >= kAiMaxProfiles || aiProfileName(name).isEmpty) return null;
    final p = aiNewProfile(id: newAiProfileId(), name: name, kind: kind, others: _profiles);
    await _keep([..._profiles, p], p);
    return p;
  }

  Future<void> rename(String id, String name) async {
    final n = aiProfileName(name);
    if (n.isEmpty) return;
    final list = [for (final p in _profiles) p.id == id ? p.copyWith(name: n) : p];
    await _keep(list, list.firstWhere((p) => p.id == state.profileId, orElse: () => list.first));
  }

  /// Removes the profile [id] with every key it keeps (its slots deleted from the keychain); the last
  /// one is not removed. Removing the one in use puts the first left in use.
  Future<bool> remove(String id) async {
    if (_profiles.length <= 1) return false;
    final gone = _profiles.where((p) => p.id == id).firstOrNull;
    if (gone == null) return false;
    await ref.read(aiKeyStoreProvider).deleteNames(aiKeySlotNamesOf(gone));
    final list = [for (final p in _profiles) if (p.id != id) p];
    // (The key hints follow the profile in use: they are read again where it changed.)
    await _keep(list, state.profileId == id ? list.first : list.firstWhere((p) => p.id == state.profileId));
    return true;
  }

  Future<void> setBaseUrl(String url) async {
    final u = url.trim();
    await _edit((p) => p.copyWith(baseUrl: u));
    final prefs = ref.read(sharedPreferencesProvider);
    // Kept as its card's own, for coming back to it.
    if (u.isEmpty) return;
    if (aiAddressIsLocal(u)) {
      await prefs.setString(kAiLocalBaseUrlKey, u);
    } else {
      await prefs.setString(kAiCustomBaseUrlKey, u);
    }
  }

  /// The person chose [card]: its provider, and for Local or Custom the address last used with that
  /// card, or its first preset (Ollama's, OpenRouter's) where there is none. The card already chosen
  /// keeps its address.
  Future<void> chooseCard(AiProviderCard card) async {
    if (aiProviderCardOf(state) == card) return;
    switch (card) {
      case AiProviderCard.anthropic:
        await setKind(AiProviderKind.anthropic);
      case AiProviderCard.openai:
        await setKind(AiProviderKind.openai);
      case AiProviderCard.local || AiProviderCard.custom:
        final prefs = ref.read(sharedPreferencesProvider);
        final local = card == AiProviderCard.local;
        bool ofCard(String url) => url.isNotEmpty && aiAddressIsLocal(url) == local;
        final kept = (local ? prefs.getString(kAiLocalBaseUrlKey) : prefs.getString(kAiCustomBaseUrlKey)) ?? '';
        // (Else the address kept from before 5.2, where it is this card's kind; else the first preset.)
        final now = state.baseUrl;
        final url = ofCard(kept) ? kept : (ofCard(now) ? now : (local ? kAiOllamaBase : kAiOpenRouterBase));
        await setKind(AiProviderKind.compatible);
        await setBaseUrl(url);
    }
  }
}

/// What is wrong with a pasted key, or null: no spaces or control characters inside, printable
/// ASCII, 8 to 1024 characters.
AiKeyProblem? aiKeyProblem(String key) {
  final k = key.trim();
  if (k.isEmpty) return AiKeyProblem.empty;
  if (k.length < 8 || k.length > 1024) return AiKeyProblem.notAKey;
  if (k.runes.any((r) => r <= 0x20 || r >= 0x7f)) return AiKeyProblem.notAKey;
  return null;
}

enum AiKeyProblem { empty, notAKey }

/// The keys, in this device's keychain: sealed with the Tree database's seal while the encrypting
/// lock is on (SecretSeal), so the keychain alone does not give them; none reads while the app is
/// locked.
class AiKeyStore {
  AiKeyStore(this._storage, {AppDatabase? Function()? tree}) : _tree = tree ?? (() => SecretSeal.openTree);

  final FlutterSecureStorage _storage;
  final AppDatabase? Function() _tree;

  /// The key kept for [kind]. A compatible service's key is the key of one address (its scheme,
  /// host and port): with the address [baseUrl] changed to another, there is none, so that a key
  /// pasted for one service never goes to the next address typed (a paid service's key to a machine
  /// on the network over plain http, or to another service). Changed back, it is there again. Kept
  /// sealed where the device seals its secrets.
  Future<String?> read(AiProviderKind kind, {String baseUrl = '', ({String key, String origin})? slots}) async {
    final s = slots ?? _slots(kind);
    final slot = s.key;
    final v = await openKept(_tree(), slot, await _storage.read(key: slot));
    if (v == null || v.isEmpty) return null;
    if (kind.typedAddress) {
      final keptFor = await _keptFor(s.origin);
      if (keptFor.isNotEmpty && keptFor != aiAddressOrigin(baseUrl)) return null;
    }
    return v;
  }

  /// Keeps [key] for [kind], sealed where the device seals its secrets; a compatible service's for
  /// the address [baseUrl] (where there is none yet, for the first address it is used with:
  /// [usedWith]).
  Future<void> write(AiProviderKind kind, String key, {String baseUrl = '', ({String key, String origin})? slots}) async {
    final s = slots ?? _slots(kind);
    await _storage.write(key: s.key, value: await keepSealed(_tree(), s.key, key.trim()));
    if (kind.typedAddress) await _keepFor(s.origin, aiAddressOrigin(baseUrl));
  }

  /// The slots from before profiles: each provider's own ([aiKeySlotsFor] of a profile that claims it).
  static ({String key, String origin}) _slots(AiProviderKind kind) =>
      (key: aiSecretName(kind), origin: kind.typedAddress ? kAiCompatibleKeyOriginName : '');

  /// A compatible service's key is being sent to [baseUrl]: one kept for no address yet (pasted
  /// before the address was typed) is that address's from now on.
  Future<void> usedWith(AiProviderKind kind, String baseUrl, {({String key, String origin})? slots}) async {
    if (!kind.typedAddress) return;
    final s = slots ?? _slots(kind);
    final keptFor = await _keptFor(s.origin);
    final origin = aiAddressOrigin(baseUrl);
    if (keptFor.isEmpty && origin.isNotEmpty) await _keepFor(s.origin, origin);
  }

  /// The address a compatible service's key was kept for. Its slot's name falls under the sealed
  /// names (ai_key_), so on a device that seals its secrets an unlock seals it as well: it is read
  /// as the key is, sealed or not. (Read as it was stored, a sealed address matched no address, and
  /// the key read as none.)
  Future<String> _keptFor(String slot) async => await openKept(_tree(), slot, await _storage.read(key: slot)) ?? '';

  /// Keeps [origin] as the address a compatible service's key is for, sealed as the key is: every
  /// slot under the sealed names (ai_key_) is sealed where the device seals its secrets.
  Future<void> _keepFor(String slot, String origin) async =>
      _storage.write(key: slot, value: await keepSealed(_tree(), slot, origin));

  Future<void> delete(AiProviderKind kind, {({String key, String origin})? slots}) async {
    final s = slots ?? _slots(kind);
    await _storage.delete(key: s.key);
    if (kind.typedAddress) await _storage.delete(key: s.origin);
  }

  /// Deletes every slot named in [names] (a profile removed, 5.2).
  Future<void> deleteNames(Iterable<String> names) async {
    for (final n in names) {
      await _storage.delete(key: n);
    }
  }
}

final aiKeyStoreProvider = Provider<AiKeyStore>((ref) => AiKeyStore(ref.read(secureStorageProvider)));

/// The last four characters of [key]: all that is ever shown of a key again.
String aiKeyHint(String key) => key.length <= 4 ? key : key.substring(key.length - 4);

/// For each provider whose key is kept, the key's last four characters ([aiKeyHint]); keeping and
/// forgetting a key.
final aiKeyHintsProvider = AsyncNotifierProvider<AiKeyHintsNotifier, Map<AiProviderKind, String>>(AiKeyHintsNotifier.new);

class AiKeyHintsNotifier extends AsyncNotifier<Map<AiProviderKind, String>> {
  @override
  Future<Map<AiProviderKind, String>> build() async {
    final store = ref.read(aiKeyStoreProvider);
    // (Read again as the address or the profile in use changes: a compatible service's key is one
    // address's, and each profile has its own keys.)
    ref.watch(aiSettingsProvider.select((s) => (s.baseUrl, s.profileId)));
    final settings = ref.read(aiSettingsProvider);
    return {
      for (final k in AiProviderKind.values)
        if (await store.read(k, baseUrl: settings.baseUrl, slots: settings.slotsFor(k)) case final key?) k: aiKeyHint(key),
    };
  }

  Future<void> save(AiProviderKind kind, String key) async {
    final settings = ref.read(aiSettingsProvider);
    final baseUrl = settings.baseUrl;
    await ref
        .read(aiKeyStoreProvider)
        .write(kind, key, baseUrl: aiAddressProblem(baseUrl) == null ? baseUrl : '', slots: settings.slotsFor(kind));
    state = AsyncData({...?state.valueOrNull, kind: aiKeyHint(key.trim())});
  }

  Future<void> forget(AiProviderKind kind) async {
    await ref.read(aiKeyStoreProvider).delete(kind, slots: ref.read(aiSettingsProvider).slotsFor(kind));
    state = AsyncData({...?state.valueOrNull}..remove(kind));
  }
}

/// Makes each provider's client; tests put a fake in its place.
final aiClientFactoryProvider = Provider<AiClientFactory>((ref) => makeAiClient);

AiClient makeAiClient(AiProviderKind kind, {required String key, String? baseUrl}) => switch (kind) {
      AiProviderKind.anthropic => AnthropicClient(key: key),
      AiProviderKind.openai => OpenAiClient(key: key),
      AiProviderKind.compatible => OpenAiClient(key: key, base: baseUrl ?? '', kind: AiProviderKind.compatible),
    };

/// Whether the person set the provider up: a key kept (a compatible service: its address, a key
/// where it takes one).
Future<bool> aiIsSetUp(AiSettings settings, AiKeyStore keys) async {
  if (settings.kind.typedAddress) return aiAddressProblem(settings.baseUrl) == null && settings.model.isNotEmpty;
  return settings.model.isNotEmpty && await keys.read(settings.kind, slots: settings.slotsFor(settings.kind)) != null;
}

/// The client for [settings], with its key. Throws [AiFailure] where it is not set up (no key, an
/// address ZestSSH does not send to).
Future<AiClient> aiClientFor(AiSettings settings, AiKeyStore keys, AiClientFactory factory) async {
  final slots = settings.slotsFor(settings.kind);
  final key = await keys.read(settings.kind, baseUrl: settings.baseUrl, slots: slots) ?? '';
  if (settings.kind.typedAddress) {
    if (aiAddressProblem(settings.baseUrl) != null) throw const AiFailure(AiFailureKind.addressRefused);
    if (key.isNotEmpty) await keys.usedWith(settings.kind, settings.baseUrl, slots: slots);
  } else if (key.isEmpty) {
    throw const AiFailure(AiFailureKind.keyRefused, cause: 'no key kept');
  }
  return factory(settings.kind, key: key, baseUrl: settings.kind.typedAddress ? settings.baseUrl : null);
}

// ── The connection (5.2) ─────────────────────────────────────────────

/// Which provider and address a model list is for: a compatible service's list is one address's.
typedef AiConnectionKey = ({String profile, AiProviderKind kind, String baseUrl});

AiConnectionKey aiConnectionKeyOf(AiSettings settings) => (
      profile: settings.profileId,
      kind: settings.kind,
      baseUrl: settings.kind.typedAddress ? settings.baseUrl.trim() : '',
    );

/// What reaching the provider gave: its models (for OpenAI the chat models only), or why it could not
/// be reached.
class AiConnection {
  const AiConnection.reached(List<AiModelInfo> this.models) : failure = null;
  const AiConnection.failed(AiFailure this.failure) : models = null;

  final List<AiModelInfo>? models;
  final AiFailure? failure;
}

/// OpenAI's list holds every model of the account (speech, pictures, embeddings): only those that
/// chat are offered. Where none would be left (names of a kind not known here), all are.
List<AiModelInfo> aiChatModels(AiProviderKind kind, List<AiModelInfo> all) {
  if (kind != AiProviderKind.openai) return all;
  final chat = [for (final m in all) if (_openAiChat(m.id)) m];
  return chat.isEmpty ? all : chat;
}

final _openAiChatName = RegExp(r'^(gpt-|chatgpt-|o\d)');
const _openAiNotChat = ['audio', 'realtime', 'transcribe', 'tts', 'image', 'search', 'instruct', 'embedding', 'moderation'];

bool _openAiChat(String id) {
  final i = id.toLowerCase();
  return _openAiChatName.hasMatch(i) && !_openAiNotChat.any(i.contains);
}

/// The last connection for each provider and address, while the app runs (5.2): saving a key, choosing
/// a local server or Check again makes one; the model list is read from here.
final aiConnectionsProvider =
    NotifierProvider<AiConnectionsNotifier, Map<AiConnectionKey, AiConnection>>(AiConnectionsNotifier.new);

/// The provider and address being reached now.
final aiConnectingProvider = StateProvider<Set<AiConnectionKey>>((ref) => const {});

class AiConnectionsNotifier extends Notifier<Map<AiConnectionKey, AiConnection>> {
  @override
  Map<AiConnectionKey, AiConnection> build() => const {};

  /// Reaches the provider set up now with its key and lists its models: only the model list is asked
  /// for, nothing of the person's is sent. Kept for that provider and address, and given back.
  Future<AiConnection> connect() async {
    final settings = ref.read(aiSettingsProvider);
    final key = aiConnectionKeyOf(settings);
    final connecting = ref.read(aiConnectingProvider.notifier);
    connecting.state = {...connecting.state, key};
    AiConnection result;
    try {
      final client = await aiClientFor(settings, ref.read(aiKeyStoreProvider), ref.read(aiClientFactoryProvider));
      result = AiConnection.reached(aiChatModels(settings.kind, await client.models()));
    } on AiFailure catch (f) {
      result = AiConnection.failed(f);
    } finally {
      connecting.state = {...connecting.state}..remove(key);
    }
    state = {...state, key: result};
    return result;
  }
}

/// The in-app AI's hosts ([scope], its "ZestSSH AI" scope) with the host [hostId] let in, as the host
/// menu's "Let the AI use this host" does: none becomes that host; chosen hosts gain it; chosen groups
/// that leave it out become the hosts they hold now ([groupOf]: each of the person's hosts and its
/// group), with it; a scope that lets it in already is kept.
HostScope aiScopeWithHost(HostScope scope, String hostId, String? groupId, Map<String, String?> groupOf) {
  if (scope.allows(hostId, groupId)) return scope;
  return switch (scope.kind) {
    HostScopeKind.none || HostScopeKind.all => HostScope.hosts([hostId]),
    HostScopeKind.hosts => HostScope.hosts({...scope.ids, hostId}),
    HostScopeKind.groups => HostScope.hosts({
        for (final e in groupOf.entries)
          if (e.value != null && scope.ids.contains(e.value)) e.key,
        hostId,
      }),
  };
}

/// [scope] without the host [hostId], where it was chosen by itself (the host menu offers taking it
/// out only then: all hosts, or a group, are changed in Settings > AI).
HostScope aiScopeWithoutHost(HostScope scope, String hostId) =>
    scope.kind == HostScopeKind.hosts ? HostScope.hosts({...scope.ids}..remove(hostId)) : scope;
