import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/features/ai/ai_provider.dart';
import 'package:zestssh/features/ai/ai_settings.dart';
import 'package:zestssh/providers/core_providers.dart';

import 'ai_test_support.dart';

/// A compatible service's key is the key of one address: it goes to the address it was pasted
/// for (or first used with) and to no other, and the key row says so. Keys and addresses are made up.
void main() {
  const key = 'sk-or-made-up-key-9f3c';
  const openRouter = 'https://openrouter.ai/api';
  const onTheNetwork = 'http://192.168.10.20:11434';

  AiSettings at(String baseUrl) =>
      AiSettings(kind: AiProviderKind.compatible, models: const {AiProviderKind.compatible: 'a-model'}, baseUrl: baseUrl);

  test('the key is sent to the address it was first used with, and to no other: not to a machine on the network '
      'over plain http, another service or another port', () async {
    FlutterSecureStorage.setMockInitialValues({});
    final keys = AiKeyStore(const FlutterSecureStorage());
    // Pasted before the address was typed: it is the first address's it is used with.
    await keys.write(AiProviderKind.compatible, key);
    final sent = <String, String>{};
    AiClient factory(AiProviderKind kind, {required String key, String? baseUrl}) {
      sent[baseUrl!] = key;
      return FakeAiClient(const []);
    }

    await aiClientFor(at(openRouter), keys, factory);
    expect(sent[openRouter], key);
    for (final other in [onTheNetwork, 'https://api.example.com/v1', 'https://openrouter.ai:8443/api']) {
      await aiClientFor(at(other), keys, factory);
      expect(sent[other], '', reason: 'no key goes to $other');
    }
    // The same service, another path; and the address put back.
    await aiClientFor(at('https://OpenRouter.ai/api/v1'), keys, factory);
    expect(sent['https://OpenRouter.ai/api/v1'], key);
    sent.clear();
    await aiClientFor(at(openRouter), keys, factory);
    expect(sent[openRouter], key);
  });

  test('the key row: a key pasted for one address is not shown as the key of the next; forgetting it forgets what '
      'it was for', () async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({kAiProviderKey: 'compatible', kAiBaseUrlKey: openRouter});
    final container = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(await SharedPreferences.getInstance()),
    ]);
    addTearDown(container.dispose);
    container.listen(aiKeyHintsProvider, (_, _) {});
    expect(await container.read(aiKeyHintsProvider.future), isEmpty);
    await container.read(aiKeyHintsProvider.notifier).save(AiProviderKind.compatible, key);
    expect(container.read(aiKeyHintsProvider).value, {AiProviderKind.compatible: '9f3c'});

    await container.read(aiSettingsProvider.notifier).setBaseUrl(onTheNetwork);
    expect(await container.read(aiKeyHintsProvider.future), isEmpty, reason: 'this address has no key');
    await container.read(aiSettingsProvider.notifier).setBaseUrl(openRouter);
    expect(await container.read(aiKeyHintsProvider.future), {AiProviderKind.compatible: '9f3c'});

    await container.read(aiKeyHintsProvider.notifier).forget(AiProviderKind.compatible);
    expect(await const FlutterSecureStorage().readAll(), isEmpty);
  });

  test('Anthropic\'s and OpenAI\'s keys are their own service\'s, whatever address a compatible service has', () async {
    FlutterSecureStorage.setMockInitialValues({});
    final keys = AiKeyStore(const FlutterSecureStorage());
    await keys.write(AiProviderKind.anthropic, 'sk-ant-made-up-key-1a2b');
    expect(await keys.read(AiProviderKind.anthropic, baseUrl: onTheNetwork), 'sk-ant-made-up-key-1a2b');
    expect(aiAddressOrigin(openRouter), 'https://openrouter.ai:443');
    expect(aiAddressOrigin(onTheNetwork), 'http://192.168.10.20:11434');
    expect(aiAddressOrigin(''), '');
  });
}
