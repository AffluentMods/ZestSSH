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
import 'package:zestssh/features/ai/ai_provider.dart';
import 'package:zestssh/features/scripting/host_scope.dart';
import 'package:zestssh/providers/core_providers.dart' show secureStorageProvider, sharedPreferencesProvider;
import 'package:zestssh/services/secret_seal.dart';

/// The settings store's keys.
const kAiProviderKey = 'ai_provider';
const kAiBaseUrlKey = 'ai_base_url';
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

class AiSettings {
  const AiSettings({required this.kind, required this.models, this.baseUrl = ''});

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

  AiSettings copyWith({AiProviderKind? kind, Map<AiProviderKind, String>? models, String? baseUrl}) =>
      AiSettings(kind: kind ?? this.kind, models: models ?? this.models, baseUrl: baseUrl ?? this.baseUrl);
}

final aiSettingsProvider = NotifierProvider<AiSettingsNotifier, AiSettings>(AiSettingsNotifier.new);

class AiSettingsNotifier extends Notifier<AiSettings> {
  @override
  AiSettings build() {
    final prefs = ref.read(sharedPreferencesProvider);
    return AiSettings(
      kind: AiProviderKind.fromKey(prefs.getString(kAiProviderKey)),
      models: {
        for (final k in AiProviderKind.values)
          if ((prefs.getString('$kAiModelKeyPrefix${k.key}') ?? '').isNotEmpty) k: prefs.getString('$kAiModelKeyPrefix${k.key}')!,
      },
      baseUrl: prefs.getString(kAiBaseUrlKey) ?? '',
    );
  }

  Future<void> setKind(AiProviderKind kind) async {
    state = state.copyWith(kind: kind);
    await ref.read(sharedPreferencesProvider).setString(kAiProviderKey, kind.key);
  }

  Future<void> setModel(String model) async {
    state = state.copyWith(models: {...state.models, state.kind: model});
    await ref.read(sharedPreferencesProvider).setString('$kAiModelKeyPrefix${state.kind.key}', model);
  }

  Future<void> setBaseUrl(String url) async {
    state = state.copyWith(baseUrl: url.trim());
    await ref.read(sharedPreferencesProvider).setString(kAiBaseUrlKey, url.trim());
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
  Future<String?> read(AiProviderKind kind, {String baseUrl = ''}) async {
    final slot = aiSecretName(kind);
    final v = await openKept(_tree(), slot, await _storage.read(key: slot));
    if (v == null || v.isEmpty) return null;
    if (kind.typedAddress) {
      final keptFor = await _keptFor();
      if (keptFor.isNotEmpty && keptFor != aiAddressOrigin(baseUrl)) return null;
    }
    return v;
  }

  /// Keeps [key] for [kind], sealed where the device seals its secrets; a compatible service's for
  /// the address [baseUrl] (where there is none yet, for the first address it is used with:
  /// [usedWith]).
  Future<void> write(AiProviderKind kind, String key, {String baseUrl = ''}) async {
    final slot = aiSecretName(kind);
    await _storage.write(key: slot, value: await keepSealed(_tree(), slot, key.trim()));
    if (kind.typedAddress) await _keepFor(aiAddressOrigin(baseUrl));
  }

  /// A compatible service's key is being sent to [baseUrl]: one kept for no address yet (pasted
  /// before the address was typed) is that address's from now on.
  Future<void> usedWith(AiProviderKind kind, String baseUrl) async {
    if (!kind.typedAddress) return;
    final keptFor = await _keptFor();
    final origin = aiAddressOrigin(baseUrl);
    if (keptFor.isEmpty && origin.isNotEmpty) await _keepFor(origin);
  }

  /// The address a compatible service's key was kept for. Its slot's name falls under the sealed
  /// names (ai_key_), so on a device that seals its secrets an unlock seals it as well: it is read
  /// as the key is, sealed or not. (Read as it was stored, a sealed address matched no address, and
  /// the key read as none.)
  Future<String> _keptFor() async =>
      await openKept(_tree(), kAiCompatibleKeyOriginName, await _storage.read(key: kAiCompatibleKeyOriginName)) ?? '';

  /// Keeps [origin] as the address a compatible service's key is for, sealed as the key is: every
  /// slot under the sealed names (ai_key_) is sealed where the device seals its secrets.
  Future<void> _keepFor(String origin) async => _storage.write(
      key: kAiCompatibleKeyOriginName, value: await keepSealed(_tree(), kAiCompatibleKeyOriginName, origin));

  Future<void> delete(AiProviderKind kind) async {
    await _storage.delete(key: aiSecretName(kind));
    if (kind.typedAddress) await _storage.delete(key: kAiCompatibleKeyOriginName);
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
    // (Read again as the address changes: a compatible service's key is one address's.)
    final baseUrl = ref.watch(aiSettingsProvider.select((s) => s.baseUrl));
    return {
      for (final k in AiProviderKind.values)
        if (await store.read(k, baseUrl: baseUrl) case final key?) k: aiKeyHint(key),
    };
  }

  Future<void> save(AiProviderKind kind, String key) async {
    final baseUrl = ref.read(aiSettingsProvider).baseUrl;
    await ref.read(aiKeyStoreProvider).write(kind, key, baseUrl: aiAddressProblem(baseUrl) == null ? baseUrl : '');
    state = AsyncData({...?state.valueOrNull, kind: aiKeyHint(key.trim())});
  }

  Future<void> forget(AiProviderKind kind) async {
    await ref.read(aiKeyStoreProvider).delete(kind);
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
  return settings.model.isNotEmpty && await keys.read(settings.kind) != null;
}

/// The client for [settings], with its key. Throws [AiFailure] where it is not set up (no key, an
/// address ZestSSH does not send to).
Future<AiClient> aiClientFor(AiSettings settings, AiKeyStore keys, AiClientFactory factory) async {
  final key = await keys.read(settings.kind, baseUrl: settings.baseUrl) ?? '';
  if (settings.kind.typedAddress) {
    if (aiAddressProblem(settings.baseUrl) != null) throw const AiFailure(AiFailureKind.addressRefused);
    if (key.isNotEmpty) await keys.usedWith(settings.kind, settings.baseUrl);
  } else if (key.isEmpty) {
    throw const AiFailure(AiFailureKind.keyRefused, cause: 'no key kept');
  }
  return factory(settings.kind, key: key, baseUrl: settings.kind.typedAddress ? settings.baseUrl : null);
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
