import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/features/ai/ai_openai.dart';
import 'package:zestssh/features/ai/ai_provider.dart';
import 'package:zestssh/features/ai/ai_settings.dart';
import 'package:zestssh/features/ai/widgets/ai_settings_parts.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/ui/widgets/copy_details_button.dart';

/// A provider's client that only lists models (or fails to), counting the times it was asked.
class _Lister implements AiClient {
  _Lister(this.kind, this.answer, this.asked);

  @override
  final AiProviderKind kind;
  final Object answer;
  final List<String> asked;

  @override
  Stream<AiEvent> send({
    required String model,
    required String system,
    required List<AiMessage> messages,
    required List<AiToolSpec> tools,
  }) =>
      throw UnimplementedError();

  @override
  Future<List<AiModelInfo>> models() async {
    asked.add(kind.key);
    final a = answer;
    if (a is AiFailure) throw a;
    return [for (final id in a as List<String>) AiModelInfo(id: id)];
  }
}

/// Settings > AI's provider cards (5.2): Anthropic, OpenAI, a local model and another compatible
/// service, the last two a compatible service underneath with their own addresses kept; the address
/// presets; the key said to be optional for a local server; and the API's root, where a path the
/// person typed with a version in it is used as typed. Addresses are made up or the services' own.
void main() {
  late SharedPreferences prefs;
  late ProviderContainer container;

  Future<void> make() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    container = ProviderContainer(overrides: [sharedPreferencesProvider.overrideWithValue(prefs)]);
    addTearDown(container.dispose);
  }

  group("the API's root", () {
    test('an address with no version in its path gets /v1, as before 5.2', () {
      expect(aiBaseOf('https://api.openai.com'), 'https://api.openai.com/v1');
      expect(aiBaseOf('https://api.anthropic.com/'), 'https://api.anthropic.com/v1');
      expect(aiBaseOf('http://localhost:11434'), 'http://localhost:11434/v1');
      expect(aiBaseOf('https://openrouter.ai/api'), 'https://openrouter.ai/api/v1');
      expect(aiBaseOf('https://gateway.example.com/openai'), 'https://gateway.example.com/openai/v1');
    });

    test('a path that names a version is used as typed, /v1 or another', () {
      expect(aiBaseOf('https://openrouter.ai/api/v1/'), 'https://openrouter.ai/api/v1');
      expect(aiBaseOf('http://localhost:1234/v1'), 'http://localhost:1234/v1');
      expect(aiBaseOf('https://generativelanguage.googleapis.com/v1beta/openai/'),
          'https://generativelanguage.googleapis.com/v1beta/openai');
      expect(aiBaseOf('https://gateway.example.com/api/v2'), 'https://gateway.example.com/api/v2');
    });

    test('the whole endpoint typed is its root', () {
      expect(aiBaseOf('https://gateway.example.com/v1/chat/completions'), 'https://gateway.example.com/v1');
    });

    test('a service whose API is at /v1beta/openai is asked there', () async {
      final urls = <String>[];
      final mock = MockClient((request) async {
        urls.add(request.url.toString());
        return http.Response(jsonEncode({'data': [{'id': 'gemini-3-flash'}]}), 200);
      });
      await OpenAiClient(
        key: 'demo-key-0123456789',
        base: 'https://generativelanguage.googleapis.com/v1beta/openai/',
        kind: AiProviderKind.compatible,
        transport: AiTransport(newClient: () => mock, sleep: (_) async {}),
      ).models();
      expect(urls.single, 'https://generativelanguage.googleapis.com/v1beta/openai/models');
    });
  });

  group('one Save flow', () {
    test("OpenAI's list is its chat models; another provider's, and names not known here, are kept whole", () {
      List<String> ids(AiProviderKind k, List<String> all) =>
          [for (final m in aiChatModels(k, [for (final id in all) AiModelInfo(id: id)])) m.id];
      expect(
          ids(AiProviderKind.openai, [
            'gpt-5', 'gpt-4o-mini', 'gpt-4o-audio-preview', 'gpt-4o-mini-tts', 'gpt-4o-transcribe',
            'text-embedding-3-large', 'whisper-1', 'dall-e-3', 'o3', 'o4-mini', 'chatgpt-4o-latest',
            'gpt-image-1', 'omni-moderation-latest', 'gpt-4o-realtime-preview', 'gpt-3.5-turbo-instruct',
            'gpt-4o-search-preview',
          ]),
          ['gpt-5', 'gpt-4o-mini', 'o3', 'o4-mini', 'chatgpt-4o-latest']);
      expect(ids(AiProviderKind.compatible, ['whisper-1', 'qwen3-coder']), ['whisper-1', 'qwen3-coder']);
      expect(ids(AiProviderKind.openai, ['future-model-1']), ['future-model-1']);
    });

    Future<List<String>> mount(WidgetTester tester, Object Function(AiProviderKind kind) answer) async {
      await tester.runAsync(make);
      final asked = <String>[];
      final c = ProviderContainer(overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        aiClientFactoryProvider.overrideWithValue((kind, {required key, baseUrl}) => _Lister(kind, answer(kind), asked)),
      ]);
      addTearDown(c.dispose);
      container = c;
      tester.view.physicalSize = const Size(700, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(UncontrolledProviderScope(
        container: c,
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          locale: const Locale('en'),
          home: Scaffold(
            body: Consumer(builder: (context, ref, _) {
              final kind = ref.watch(aiSettingsProvider).kind;
              return ListView(padding: const EdgeInsets.all(16), children: [
                const AiProviderChooser(),
                if (kind.typedAddress) const AiAddressField(),
                const AiKeyField(),
                const AiModelChooser(),
                const AiConnectionRow(),
              ]);
            }),
          ),
        ),
      ));
      await tester.pump();
      return asked;
    }

    Future<void> settle(WidgetTester tester) async {
      for (var i = 0; i < 6; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
        await tester.pump();
      }
    }

    testWidgets('Save key checks the key and lists the models in one go; the list is kept for that provider',
        (tester) async {
      final asked = await mount(tester, (_) => ['claude-opus-5-5', 'claude-sonnet-5-5']);
      expect(find.byKey(const ValueKey('ai-connection-none')), findsOneWidget);
      await tester.enterText(find.byKey(const ValueKey('ai-key-input')), 'sk-ant-demo-0123456789abcd');
      await tester.tap(find.byKey(const ValueKey('ai-key-save')));
      await settle(tester);
      expect(asked, ['anthropic'], reason: 'reached once, as Save was pressed');
      expect(find.text('It works. Models available: 2'), findsOneWidget);
      expect(find.byKey(const ValueKey('ai-model')), findsOneWidget, reason: 'the list is there with no other press');
      expect(container.read(aiConnectionsProvider)[aiConnectionKeyOf(container.read(aiSettingsProvider))]?.models, hasLength(2));
      expect(find.textContaining('0123456789abcd'), findsNothing, reason: 'the key is never drawn');
    });

    testWidgets('a provider that refuses: one line with what went wrong, its code and Copy details', (tester) async {
      await mount(tester, (_) => const AiFailure(AiFailureKind.keyRefused, cause: 'HTTP 401'));
      await tester.enterText(find.byKey(const ValueKey('ai-key-input')), 'sk-ant-demo-0123456789abcd');
      await tester.tap(find.byKey(const ValueKey('ai-key-save')));
      await settle(tester);
      final line = find.byKey(const ValueKey('ai-failure'));
      expect(line, findsOneWidget);
      final l10n = AppLocalizations.of(tester.element(line))!;
      expect(find.descendant(of: line, matching: find.textContaining(l10n.aiFailKeyRefused)), findsOneWidget);
      expect(find.descendant(of: line, matching: find.byType(CopyDetailsButton)), findsOneWidget);
      expect(find.byKey(const ValueKey('ai-model')), findsNothing);
    });

    testWidgets('choosing a local server reaches it at once, with no key; Check again asks again', (tester) async {
      final asked = await mount(tester, (_) => ['qwen3-coder', 'llama-4']);
      await tester.tap(find.byKey(const ValueKey('ai-provider-card-local')));
      await settle(tester);
      expect(asked, ['compatible']);
      expect(find.text('It works. Models available: 2'), findsOneWidget);
      expect(container.read(aiConnectionsProvider)[aiConnectionKeyOf(container.read(aiSettingsProvider))], isNotNull);
      await tester.tap(find.byKey(const ValueKey('ai-test')));
      await settle(tester);
      expect(asked, ['compatible', 'compatible']);
    });
  });

  group('the cards', () {
    test('Local and Custom are a compatible service, each with its own address kept', () async {
      await make();
      final ai = container.read(aiSettingsProvider.notifier);
      expect(aiProviderCardOf(container.read(aiSettingsProvider)), AiProviderCard.anthropic);

      await ai.chooseCard(AiProviderCard.local);
      expect(container.read(aiSettingsProvider).kind, AiProviderKind.compatible);
      expect(container.read(aiSettingsProvider).baseUrl, kAiOllamaBase, reason: 'the first preset');
      await ai.setBaseUrl('http://192.168.10.21:1234/v1');

      await ai.chooseCard(AiProviderCard.custom);
      expect(container.read(aiSettingsProvider).baseUrl, kAiOpenRouterBase);
      await ai.setBaseUrl('https://gateway.example.com/openai');
      expect(aiProviderCardOf(container.read(aiSettingsProvider)), AiProviderCard.custom);

      await ai.chooseCard(AiProviderCard.local);
      expect(container.read(aiSettingsProvider).baseUrl, 'http://192.168.10.21:1234/v1',
          reason: 'its own address back, not a preset');
      await ai.chooseCard(AiProviderCard.openai);
      expect(container.read(aiSettingsProvider).kind, AiProviderKind.openai);
      await ai.chooseCard(AiProviderCard.custom);
      expect(container.read(aiSettingsProvider).baseUrl, 'https://gateway.example.com/openai');
    });

    test('a compatible service set up before 5.2 keeps its address on its card', () async {
      SharedPreferences.setMockInitialValues({kAiProviderKey: 'openai', kAiBaseUrlKey: 'https://gateway.example.com/openai'});
      prefs = await SharedPreferences.getInstance();
      container = ProviderContainer(overrides: [sharedPreferencesProvider.overrideWithValue(prefs)]);
      addTearDown(container.dispose);
      await container.read(aiSettingsProvider.notifier).chooseCard(AiProviderCard.custom);
      expect(container.read(aiSettingsProvider).baseUrl, 'https://gateway.example.com/openai');
    });

    testWidgets('the four cards are one row, two rows of two or one column: never three and one alone (5.2)',
        (tester) async {
      await tester.runAsync(make);
      tester.view.physicalSize = const Size(1400, 1200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      for (final (width, rows) in [(300.0, 4), (330.0, 2), (520.0, 2), (640.0, 2), (712.0, 2), (900.0, 2), (944.0, 1), (1100.0, 1)]) {
        await tester.pumpWidget(UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: Align(
                alignment: Alignment.topLeft,
                child: SizedBox(width: width, child: const AiProviderChooser()),
              ),
            ),
          ),
        ));
        await tester.pump();
        expect(tester.takeException(), isNull, reason: '$width');
        final rects = [
          for (final c in AiProviderCard.values) tester.getRect(find.byKey(ValueKey('ai-provider-card-${c.name}'))),
        ];
        final tops = rects.map((r) => r.top).toSet();
        expect(tops, hasLength(rows), reason: '$width wide');
        final perRow = {for (final t in tops) rects.where((r) => r.top == t).length};
        expect(perRow, hasLength(1), reason: '$width wide: every row holds as many cards');
        // 5.5.4: the cards of a row are as tall as each other (a Wrap gave them a jagged bottom edge).
        for (final t in tops) {
          final heights = {for (final r in rects.where((r) => r.top == t)) r.height};
          expect(heights, hasLength(1), reason: '$width wide: one height a row');
        }
        for (final r in rects) {
          expect(r.right, lessThanOrEqualTo(width + 0.01), reason: '$width wide');
        }
      }
    });

    testWidgets('on a 360 wide phone the four cards fit; a card chosen is shown so; Local offers its presets and '
        'says the key is optional', (tester) async {
      await tester.runAsync(make);
      tester.view.physicalSize = const Size(360, 1200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          locale: const Locale('de'),
          home: Scaffold(
            body: Consumer(builder: (context, ref, _) {
              final kind = ref.watch(aiSettingsProvider).kind;
              return ListView(padding: const EdgeInsets.all(16), children: [
                const AiProviderChooser(),
                if (kind.typedAddress) const AiAddressField(),
                const AiKeyField(),
              ]);
            }),
          ),
        ),
      ));
      await tester.pump();
      expect(tester.takeException(), isNull);
      for (final c in AiProviderCard.values) {
        final r = tester.getRect(find.byKey(ValueKey('ai-provider-card-${c.name}')));
        expect(r.right, lessThanOrEqualTo(344), reason: c.name);
      }
      expect(find.byKey(const ValueKey('ai-key-optional')), findsNothing);

      await tester.tap(find.byKey(const ValueKey('ai-provider-card-local')));
      await tester.pump();
      await tester.pump();
      expect(container.read(aiSettingsProvider).baseUrl, kAiOllamaBase);
      expect(find.byKey(const ValueKey('ai-key-optional')), findsOneWidget);
      expect(tester.widget<TextField>(find.byKey(const ValueKey('ai-address'))).controller!.text, kAiOllamaBase);

      await tester.tap(find.byKey(const ValueKey('ai-address-preset-LM Studio')));
      await tester.pump();
      expect(container.read(aiSettingsProvider).baseUrl, kAiLmStudioBase);
      expect(tester.widget<TextField>(find.byKey(const ValueKey('ai-address'))).controller!.text, kAiLmStudioBase);

      await tester.tap(find.byKey(const ValueKey('ai-provider-card-custom')));
      await tester.pump();
      await tester.pump();
      expect(find.byKey(const ValueKey('ai-key-optional')), findsNothing, reason: 'a service elsewhere wants its key');
      expect(find.byKey(const ValueKey('ai-address-preset-OpenRouter')), findsOneWidget);
      expect(tester.widget<TextField>(find.byKey(const ValueKey('ai-address'))).controller!.text, kAiOpenRouterBase);
      expect(tester.takeException(), isNull);
    });
  });
}
