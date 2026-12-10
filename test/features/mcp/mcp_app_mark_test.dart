import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/core/theme/zest_colors.dart';
import 'package:zestssh/features/ai/ai_provider.dart';
import 'package:zestssh/features/ai/ai_settings.dart';
import 'package:zestssh/features/mcp/mcp_protocol.dart';
import 'package:zestssh/core/data/ai_app_marks.dart';
import 'package:zestssh/features/mcp/widgets/mcp_app_mark.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/theme/app_colors.dart';
import 'package:zestssh/theme/themes/all_themes.dart';
import 'package:zestssh/theme/zest_tokens.dart';

/// An AI app's mark (5.5): which one is drawn is the person's choice alone (their own name for the
/// app, or the provider they set up for ZestSSH's own AI), never the name the app gives itself; and
/// a mark is drawn in a colour that can be made out on its tile.
void main() {
  void theme(String id) => AppColors.applyTheme(BuiltInThemes.getById(id).colorScheme);
  tearDown(() => theme('default_dark'));

  Future<void> pump(WidgetTester tester, Widget child) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    await tester.pumpWidget(ProviderScope(
      overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
      child: Directionality(textDirection: TextDirection.ltr, child: Center(child: child)),
    ));
  }

  test('the mark comes from the words of the person\'s own name for the app', () {
    const table = <String, String?>{
      'Claude Code on this PC': 'claude',
      'claude-code': 'claude',
      'CLAUDE desktop': 'claude',
      'Anthropic console': 'anthropic',
      'Gemini CLI': 'gemini',
      'Cursor': 'cursor',
      'my cursor (laptop)': 'cursor',
      'GitHub Copilot': 'copilot',
      'Copilot in VS Code': 'copilot',
      'Windsurf': 'windsurf',
      'Cline': 'cline',
      'Zed': 'zed',
      'zed editor': 'zed',
      'JetBrains AI': 'jetbrains',
      'IntelliJ on the work laptop': 'jetbrains',
      'Ollama box': 'ollama',
      'OpenRouter': 'openrouter',
      'Mistral': 'mistral',
      'Perplexity': 'perplexity',
      // Known, with no mark in the set: initials, never another's mark.
      'Codex': null,
      'ChatGPT desktop': null,
      'ChatGPT, not Claude': null,
      'OpenAI agent': null,
      'VS Code': null,
      'LM Studio': null,
      // No known app named.
      'Deploy helper': null,
      'Home lab': null,
      'authorized agent': null,
      'recline': null,
      'gptscript': null,
      '': null,
      '   ': null,
    };
    for (final MapEntry(key: label, value: mark) in table.entries) {
      expect(aiAppMarkIdForLabel(label), mark, reason: '"$label"');
    }
    expect(aiAppMarkIdForLabel(null), isNull);
    // Every mark a label can lead to is in the set.
    for (final mark in table.values.whereType<String>()) {
      expect(kAiAppMarkSvgs, contains(mark));
    }
  });

  test('initials: the first two characters of the name\'s first word', () {
    expect(aiAppInitials('Codex'), 'Co');
    expect(aiAppInitials('codex on this PC'), 'Co');
    expect(aiAppInitials('VS Code'), 'VS');
    expect(aiAppInitials('LM Studio'), 'LM');
    expect(aiAppInitials('  (x) '), 'X');
    expect(aiAppInitials('デプロイ係'), 'デプ');
    expect(aiAppInitials('---'), '');
    expect(aiAppInitials(null), '');
  });

  testWidgets('THE TRUST RULE: the name an app gives itself never chooses the mark', (tester) async {
    // It says it is Claude; the person called it Deploy helper: initials, no mark of Claude's.
    await pump(tester, const McpCallerMark(McpCaller(name: 'Claude Code', label: 'Deploy helper', tokenId: 't')));
    expect(find.byKey(const ValueKey('ai-mark-claude')), findsNothing);
    expect(find.byType(SvgPicture), findsNothing);
    expect(find.text('De'), findsOneWidget);

    // The person called it Cursor; it says it is Claude: Cursor's mark.
    await pump(tester, const McpCallerMark(McpCaller(name: 'claude', label: 'Cursor', tokenId: 't')));
    expect(find.byKey(const ValueKey('ai-mark-cursor')), findsOneWidget);
    expect(find.byKey(const ValueKey('ai-mark-claude')), findsNothing);

    // No name of the person's at all: the bot, whatever it says it is, and no initials from its word.
    for (final said in ['Claude', 'Cursor', 'Gemini CLI', 'ZestSSH AI']) {
      await pump(tester, McpCallerMark(McpCaller(name: said)));
      expect(find.byType(SvgPicture), findsNothing, reason: said);
      expect(find.byKey(const ValueKey('ai-mark-initials')), findsNothing, reason: said);
      expect(find.byKey(const ValueKey('ai-mark-bot')), findsOneWidget, reason: said);
    }

    // Its version, and a title it sends, change nothing either.
    final fromInfo = McpCaller.fromInfo({'name': 'x', 'title': 'Claude', 'version': '1'}, tokenId: 't', label: 'Codex');
    await pump(tester, McpCallerMark(fromInfo));
    expect(find.byType(SvgPicture), findsNothing);
    expect(find.text('Co'), findsOneWidget);
  });

  test('a mark is drawn in its own colour only where that can be made out on the tile, measured', () {
    for (final themeId in ['default_dark', 'default_light', 'graphite']) {
      theme(themeId);
      final tile = McpAppMark.tileColor;
      for (final MapEntry(key: id, value: hex) in kAiAppMarkColors.entries) {
        final brand = Color(0xFF000000 | hex);
        final tint = aiMarkTint(brand, tile, ZestTokens.textPrimary);
        expect(ZestColors.contrast(tint, tile), greaterThanOrEqualTo(kAiMarkSeenAt), reason: '$id on $themeId');
        expect(tint, ZestColors.contrast(brand, tile) >= kAiMarkSeenAt ? brand : ZestTokens.textPrimary,
            reason: '$id on $themeId');
      }
    }
    Color own(String id) => Color(0xFF000000 | kAiAppMarkColors[id]!);
    Color drawn(String id) => aiMarkTint(own(id), McpAppMark.tileColor, ZestTokens.textPrimary);
    // Ember: the black marks cannot be made out, so they take the text colour; Claude keeps its own.
    theme('default_dark');
    for (final black in ['cursor', 'copilot', 'ollama', 'anthropic', 'jetbrains', 'windsurf', 'cline']) {
      expect(drawn(black), ZestTokens.textPrimary, reason: black);
    }
    expect(drawn('claude'), own('claude'));
    expect(drawn('gemini'), own('gemini'));
    // Daylight: the black ones are their own; the pale ones take the text colour; Claude keeps its own.
    theme('default_light');
    expect(drawn('cursor'), own('cursor'));
    expect(drawn('openrouter'), ZestTokens.textPrimary);
    expect(drawn('perplexity'), ZestTokens.textPrimary);
    expect(drawn('claude'), own('claude'));
  });

  testWidgets('every mark of the set draws, at 60 percent of its tile, in the colour measured for it', (tester) async {
    for (final id in kAiAppMarkSvgs.keys) {
      await pump(tester, McpAppMark(markId: id, size: 40));
      expect(tester.takeException(), isNull, reason: id);
      final picture = tester.widget<SvgPicture>(find.byKey(ValueKey('ai-mark-$id')));
      expect(picture.width, 24);
      expect(tester.getSize(find.byKey(const ValueKey('ai-mark'))), const Size(40, 40));
      final tint = aiMarkTint(Color(0xFF000000 | kAiAppMarkColors[id]!), McpAppMark.tileColor, ZestTokens.textPrimary);
      expect(picture.colorFilter, ColorFilter.mode(tint, BlendMode.srcIn), reason: id);
    }
    expect(kAiAppMarkSvgs.keys.toSet(), kAiAppMarkColors.keys.toSet());
    expect(kAiAppMarkSvgs.length, 13);
    // Not in the set, and not drawn: OpenAI's, Visual Studio Code's, LM Studio's.
    for (final absent in ['openai', 'chatgpt', 'codex', 'vscode', 'lmstudio']) {
      expect(kAiAppMarkSvgs.containsKey(absent), isFalse);
    }
  });

  testWidgets('a screen reader is given the name, not the mark', (tester) async {
    final handle = tester.ensureSemantics();
    await pump(tester, McpAppMark.forLabel('Claude Code on this PC'));
    expect(find.bySemanticsLabel('Claude Code on this PC'), findsOneWidget);
    handle.dispose();
  });

  test('ZestSSH\'s own AI: the mark of the provider the person set up', () {
    AiSettings of(AiProviderKind kind, [String url = '']) => AiSettings(kind: kind, models: const {}, baseUrl: url);
    expect(aiProviderMarkId(of(AiProviderKind.anthropic)), 'claude');
    expect(aiProviderMarkId(of(AiProviderKind.openai)), isNull);
    expect(aiProviderInitials(of(AiProviderKind.openai)), 'Op');
    expect(aiProviderMarkId(of(AiProviderKind.compatible, 'https://openrouter.ai/api/v1')), 'openrouter');
    expect(aiProviderMarkId(of(AiProviderKind.compatible, 'https://api.mistral.ai/v1')), 'mistral');
    expect(aiProviderMarkId(of(AiProviderKind.compatible, 'http://127.0.0.1:11434/v1')), 'ollama');
    expect(aiProviderMarkId(of(AiProviderKind.compatible, 'http://localhost:1234/v1')), isNull);
    expect(aiProviderInitials(of(AiProviderKind.compatible, 'http://localhost:1234/v1')), 'LM');
    // A name that only looks like a known one is not it.
    expect(aiProviderMarkId(of(AiProviderKind.compatible, 'https://openrouter.ai.example.com/v1')), isNull);
    expect(aiProviderMarkId(of(AiProviderKind.compatible, 'https://example.com/v1')), isNull);
    expect(aiProviderInitials(of(AiProviderKind.compatible, 'https://example.com/v1')), '');
    expect(aiProviderMarkId(of(AiProviderKind.compatible)), isNull);
  });

  testWidgets('ZestSSH\'s own AI is never given the mark of a name: an app that says it is ZestSSH AI gets the bot',
      (tester) async {
    await pump(tester, const McpCallerMark(McpCaller.inApp()));
    expect(find.byKey(const ValueKey('ai-mark-claude')), findsOneWidget, reason: 'Anthropic, as it comes');
    await pump(tester, const McpCallerMark(McpCaller(name: kInAppAiName)));
    expect(find.byType(SvgPicture), findsNothing);
    expect(find.byKey(const ValueKey('ai-mark-bot')), findsOneWidget);
  });
}
