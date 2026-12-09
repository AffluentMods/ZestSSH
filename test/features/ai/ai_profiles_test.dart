import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/ai/ai_profiles.dart';
import 'package:zestssh/features/ai/ai_provider.dart';
import 'package:zestssh/features/ai/ai_settings.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/purchase_providers.dart';
import 'package:zestssh/services/clear_all_data.dart';

/// Named AI profiles (5.2): the first is made from the settings before profiles and keeps every key
/// where it was (nothing is moved, so nothing can be lost at the first start); each later profile
/// keeps its keys in slots of its own; removing one deletes its keys; there are at most eight; and
/// Clear all data leaves no profile and no key of one. Keys and addresses are made up.
class _Pro extends StateNotifier<bool> implements ProStatusNotifier {
  _Pro(super.state);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late ProviderContainer container;
  late FlutterSecureStorage storage;
  late SharedPreferences prefs;

  Future<void> start(
      {Map<String, Object> before = const {}, Map<String, String> keychain = const {}, bool squeezed = true}) async {
    FlutterSecureStorage.setMockInitialValues({...keychain});
    SharedPreferences.setMockInitialValues(before);
    prefs = await SharedPreferences.getInstance();
    storage = const FlutterSecureStorage();
    container = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      secureStorageProvider.overrideWithValue(storage),
      aiKeyStoreProvider.overrideWith((ref) => AiKeyStore(storage, tree: () => null)),
      isProProvider.overrideWith((ref) => _Pro(squeezed)),
    ]);
    addTearDown(container.dispose);
  }

  AiSettingsNotifier profiles() => container.read(aiSettingsProvider.notifier);
  AiSettings now() => container.read(aiSettingsProvider);
  Future<String?> keyOf(AiSettings s, AiProviderKind kind) =>
      container.read(aiKeyStoreProvider).read(kind, baseUrl: s.baseUrl, slots: s.slotsFor(kind));

  test('the first start: one profile from the settings before, its keys read where they always were', () async {
    await start(
      before: {'ai_provider': 'compatible', 'ai_base_url': 'https://openrouter.ai/api/v1', 'ai_model_compatible': 'demo-model'},
      keychain: {
        'ai_key_compatible': 'sk-or-demo-0000-1111',
        'ai_key_compatible_origin': 'https://openrouter.ai:443',
        'ai_key_anthropic': 'sk-ant-demo-2222-3333',
      },
    );
    final s = now();
    expect(s.kind, AiProviderKind.compatible);
    expect(s.model, 'demo-model');
    expect(s.shownName, 'openrouter.ai', reason: 'not named yet: shown by its provider');
    expect(await keyOf(s, AiProviderKind.compatible), 'sk-or-demo-0000-1111');
    expect(await keyOf(s, AiProviderKind.anthropic), 'sk-ant-demo-2222-3333', reason: 'every kind it had is kept');
    expect(aiProfilesFromStore(prefs.getString(kAiProfilesKey)), hasLength(1), reason: 'kept at once, its id stable');
    expect(await storage.readAll(), hasLength(3), reason: 'nothing moved, nothing copied');
  });

  test('a later profile keeps its keys in its own slots: two services with a key each, neither reaching the other',
      () async {
    await start(
      before: {'ai_provider': 'compatible', 'ai_base_url': 'https://openrouter.ai/api/v1'},
      keychain: {'ai_key_compatible': 'sk-or-demo-0000-1111', 'ai_key_compatible_origin': 'https://openrouter.ai:443'},
    );
    final first = now();
    final second = await profiles().create('Groq at home', AiProviderKind.compatible);
    expect(second, isNotNull);
    await profiles().setBaseUrl('https://api.groq.example/openai/v1');
    expect(now().profileId, second!.id);
    expect(await keyOf(now(), AiProviderKind.compatible), isNull, reason: "the first profile's key is not this one's");
    await container.read(aiKeyHintsProvider.notifier).save(AiProviderKind.compatible, 'gsk-demo-4444-5555');
    expect(await keyOf(now(), AiProviderKind.compatible), 'gsk-demo-4444-5555');
    final names = (await storage.readAll()).keys.toSet();
    expect(names, containsAll(['ai_key_p_${second.id}_compatible', 'ai_key_p_${second.id}_origin']));
    expect(await storage.read(key: 'ai_key_compatible'), 'sk-or-demo-0000-1111', reason: 'untouched');

    await profiles().use(first.profileId);
    expect(now().baseUrl, 'https://openrouter.ai/api/v1');
    expect(await keyOf(now(), AiProviderKind.compatible), 'sk-or-demo-0000-1111');
    expect(prefs.getString(kAiProfileActiveKey), first.profileId);
  });

  test('removing a profile deletes its keys; the last is not removed; the one in use going puts the first in use',
      () async {
    await start(before: {'ai_provider': 'anthropic'}, keychain: {'ai_key_anthropic': 'sk-ant-demo-2222-3333'});
    final first = now().profileId;
    final second = (await profiles().create('OpenAI work', AiProviderKind.openai))!;
    await container.read(aiKeyHintsProvider.notifier).save(AiProviderKind.openai, 'sk-demo-openai-6666');
    expect((await storage.readAll()).keys, contains('ai_key_p_${second.id}_openai'));

    expect(await profiles().remove(second.id), isTrue);
    expect((await storage.readAll()).keys.where((n) => n.startsWith(kAiOwnSlotPrefix)), isEmpty);
    expect(now().profileId, first);
    expect(await storage.read(key: 'ai_key_anthropic'), 'sk-ant-demo-2222-3333', reason: "the other profile's key stays");
    expect(await profiles().remove(first), isFalse, reason: 'the last profile stays');
    expect(profiles().profiles, hasLength(1));
  });

  test('at most eight profiles, and a name is one line of at most 40 characters', () async {
    await start();
    for (var i = 2; i <= kAiMaxProfiles; i++) {
      expect(await profiles().create('Profile $i', AiProviderKind.anthropic), isNotNull);
    }
    expect(profiles().profiles, hasLength(kAiMaxProfiles));
    expect(await profiles().create('One too many', AiProviderKind.anthropic), isNull);
    expect(aiProfileName('  Work\n\tlaptop  '), 'Work laptop');
    expect(aiProfileName('x' * 60), hasLength(kAiProfileNameMax));
    expect(await profiles().create('   ', AiProviderKind.anthropic), isNull);
  });

  test('a list edited by hand: a provider slot claimed twice is kept by the first only; broken entries are left out',
      () {
    final a = 'a' * 32, b = 'b' * 32;
    final list = aiProfilesFromStore('[{"id":"$a","name":"A","kind":"openai","claims":["openai"]},'
        '{"id":"$b","name":"B","kind":"openai","claims":["openai"]},{"id":"nope"},42]');
    expect(list, hasLength(2));
    expect(list![0].claims, {AiProviderKind.openai});
    expect(list[1].claims, isEmpty);
    expect(aiKeySlotsFor(b, list[1].claims, AiProviderKind.openai).key, 'ai_key_p_${b}_openai');
  });

  test('saved AI profiles are Squeezed\'s (5.2): on the free plan none is made or switched to; the one in use works',
      () async {
    await start(squeezed: false, before: {'ai_provider': 'anthropic'}, keychain: {'ai_key_anthropic': 'sk-ant-demo-2222-3333'});
    expect(await profiles().create('Second', AiProviderKind.openai), isNull);
    expect(profiles().profiles, hasLength(1));
    expect(await keyOf(now(), AiProviderKind.anthropic), 'sk-ant-demo-2222-3333');

    // Two kept from a paid plan before: the one in use stays in use.
    final a = 'a' * 32, b = 'b' * 32;
    await start(squeezed: false, before: {
      kAiProfilesKey: '[{"id":"$a","name":"A","kind":"anthropic","claims":["anthropic","openai","compatible"]},'
          '{"id":"$b","name":"B","kind":"openai","claims":[]}]',
      kAiProfileActiveKey: b,
    });
    expect(now().profileId, b);
    await profiles().use(a);
    expect(now().profileId, b, reason: 'switching is Squeezed\'s');
    expect(await profiles().remove(a), isTrue, reason: 'one kept from before can still be removed');
  });

  test('Clear all data leaves no profile and no key of one', () async {
    await start(before: {'ai_provider': 'anthropic'}, keychain: {'ai_key_anthropic': 'sk-ant-demo-2222-3333'});
    await profiles().create('Second', AiProviderKind.openai);
    await container.read(aiKeyHintsProvider.notifier).save(AiProviderKind.openai, 'sk-demo-openai-6666');
    final tree = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(tree.close);
    await clearAllDataOnThisDevice(tree: tree, secureStorage: storage, preferences: prefs, forgetOrchards: () async {});
    expect((await storage.readAll()).keys.where((n) => n.startsWith('ai_key_')), isEmpty);
    expect(prefs.getString(kAiProfilesKey), isNull);
    expect(prefs.getString(kAiProfileActiveKey), isNull);
  });
}
