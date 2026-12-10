import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:zestssh/core/data/os_catalog.dart';
import 'package:zestssh/core/models/host_icon_limits.dart' show hostIconBytes;
import 'package:zestssh/core/theme/zest_colors.dart';
import 'package:zestssh/features/ai/ai_provider.dart' show AiProviderKind;
import 'package:zestssh/features/ai/ai_settings.dart';
import 'package:zestssh/features/mcp/mcp_protocol.dart' show McpCaller, kInAppAiName;
import 'package:zestssh/features/mcp/mcp_tokens.dart';
import 'package:zestssh/core/data/ai_app_marks.dart';
import 'package:zestssh/theme/zest_tokens.dart';

// The mark of an AI app, wherever one is named (5.5): a question it asks, the AI room's waiting
// card, the AI apps list, the provider cards.
//
// THE TRUST RULE (security, not style). Which mark is drawn is decided only by the person:
//   * by the icon THEY chose for the app in Settings, AI apps ([McpAppToken.iconId],
//     [McpAppToken.customIcon]), found by the token its request came with, which the server checked;
//   * else by what THEY called the app, the label of its token ([McpCaller.label]), matched on
//     plain words ("claude", "cursor", "gemini");
//   * for ZestSSH's own AI, by the provider they set up for it.
// It is NEVER decided by the name the app gives itself ([McpCaller.name], [McpCaller.givenName]):
// any program on the computer can say it is Claude, and the app treats that name as hearsay ("It
// says it is ..."). A label with no known brand in it gets initials even when the given name is a
// known one. test/features/mcp/mcp_app_mark_test.dart holds this.
//
// The marks are Simple Icons paths (CC0), in ai_app_marks.dart. OpenAI (ChatGPT, Codex), Visual
// Studio Code and LM Studio are not in that set and are not drawn here: they are matched so that
// "ChatGPT" is not taken for something else, and get initials.

/// A word in a label and the mark it stands for (null: a known app with no mark in the set, which
/// gets initials). [whole]: the word must stand alone ("zed" is in "authorized").
typedef _Brand = ({String word, String? mark, bool whole});

const List<_Brand> _brands = [
  (word: 'claude', mark: 'claude', whole: false),
  (word: 'anthropic', mark: 'anthropic', whole: false),
  (word: 'gemini', mark: 'gemini', whole: false),
  (word: 'cursor', mark: 'cursor', whole: false),
  (word: 'copilot', mark: 'copilot', whole: false),
  (word: 'windsurf', mark: 'windsurf', whole: false),
  (word: 'cline', mark: 'cline', whole: true),
  (word: 'zed', mark: 'zed', whole: true),
  (word: 'jetbrains', mark: 'jetbrains', whole: false),
  (word: 'intellij', mark: 'jetbrains', whole: false),
  (word: 'pycharm', mark: 'jetbrains', whole: false),
  (word: 'webstorm', mark: 'jetbrains', whole: false),
  (word: 'goland', mark: 'jetbrains', whole: false),
  (word: 'ollama', mark: 'ollama', whole: false),
  (word: 'openrouter', mark: 'openrouter', whole: false),
  (word: 'mistral', mark: 'mistral', whole: false),
  (word: 'perplexity', mark: 'perplexity', whole: false),
  // Known, with no mark in the set: initials.
  (word: 'codex', mark: null, whole: false),
  (word: 'chatgpt', mark: null, whole: false),
  (word: 'openai', mark: null, whole: false),
  (word: 'gpt', mark: null, whole: true),
  (word: 'vs code', mark: null, whole: false),
  (word: 'vscode', mark: null, whole: false),
  (word: 'visual studio', mark: null, whole: false),
  (word: 'lm studio', mark: null, whole: false),
  (word: 'lmstudio', mark: null, whole: false),
];

bool _letterOrDigit(int c) => (c >= 0x30 && c <= 0x39) || (c >= 0x61 && c <= 0x7a);

/// The id of the mark (a key of [kAiAppMarkSvgs]) for an app the person called [label], or null
/// where the label names no app whose mark is in the set. The first known app named in the label
/// decides ("Copilot in VS Code" is Copilot's; "ChatGPT, not Claude" gets initials).
///
/// Only ever given the person's own word for the app: see the trust rule at the top of this file.
String? aiAppMarkIdForLabel(String? label) {
  final text = label?.toLowerCase() ?? '';
  if (text.trim().isEmpty) return null;
  var first = text.length;
  String? mark;
  for (final brand in _brands) {
    var at = text.indexOf(brand.word);
    while (at >= 0) {
      final end = at + brand.word.length;
      final starts = at == 0 || !_letterOrDigit(text.codeUnitAt(at - 1));
      final ends = !brand.whole || end == text.length || !_letterOrDigit(text.codeUnitAt(end));
      if (starts && ends) break;
      at = text.indexOf(brand.word, at + 1);
    }
    if (at >= 0 && at < first) {
      first = at;
      mark = brand.mark;
    }
  }
  return mark;
}

/// The one or two letters that stand for an app the person called [label], where it has no mark:
/// the first two characters of its first word, the first in capitals ("Codex" is "Co", "VS Code"
/// is "VS"). Empty where the label has no letter or digit.
String aiAppInitials(String? label) {
  final word = RegExp(r'[\p{L}\p{N}]+', unicode: true).firstMatch(label ?? '')?.group(0);
  if (word == null) return '';
  final letters = word.runes.take(2).map(String.fromCharCode).toList();
  return letters.first.toUpperCase() + (letters.length > 1 ? letters[1] : '');
}

/// The id of the mark for ZestSSH's own AI as [settings] has it: the provider the person chose
/// (Anthropic: Claude's mark), or the service their address names (OpenRouter, Mistral, Ollama by
/// its name or its usual port). Null where the set has no mark for it (OpenAI, LM Studio, any
/// other service).
String? aiProviderMarkId(AiSettings settings) {
  switch (settings.kind) {
    case AiProviderKind.anthropic:
      return 'claude';
    case AiProviderKind.openai:
      return null;
    case AiProviderKind.compatible:
      final uri = Uri.tryParse(settings.baseUrl.trim());
      final host = uri?.host.toLowerCase() ?? '';
      if (host.isEmpty) return null;
      if (host == 'openrouter.ai' || host.endsWith('.openrouter.ai')) return 'openrouter';
      if (host == 'mistral.ai' || host.endsWith('.mistral.ai')) return 'mistral';
      if (host.contains('ollama') || (aiAddressIsLocal(settings.baseUrl) && uri?.port == 11434)) return 'ollama';
      return null;
  }
}

/// The initials for ZestSSH's own AI where its provider has no mark and is still known: OpenAI,
/// and LM Studio by its usual port. Empty otherwise (the bot icon).
String aiProviderInitials(AiSettings settings) {
  switch (settings.kind) {
    case AiProviderKind.openai:
      return 'Op';
    case AiProviderKind.compatible:
      final uri = Uri.tryParse(settings.baseUrl.trim());
      return uri != null && aiAddressIsLocal(settings.baseUrl) && uri.port == 1234 ? 'LM' : '';
    case AiProviderKind.anthropic:
      return '';
  }
}

/// What a mark must hold against its tile to be made out (WCAG's measure for what is not text).
const double kAiMarkSeenAt = 3.0;

/// The colour a mark whose own colour is [brand] is drawn in on [tile]: its own where that holds
/// [kAiMarkSeenAt] against the tile, else [fallback] (the theme's main text colour). The black
/// marks (Cursor, GitHub Copilot, Ollama) are drawn in the text colour on a dark theme, the pale
/// ones on a light theme. Measured, never guessed.
Color aiMarkTint(Color brand, Color tile, Color fallback) =>
    ZestColors.contrast(brand, tile) >= kAiMarkSeenAt ? brand : fallback;

/// An AI app's mark in its tile: a rounded square on a raised surface with a quiet line round it,
/// the mark in the middle at 60 percent of the tile.
///
///  * [customIcon], a picture the person chose: drawn as it is, clipped to the tile, never tinted;
///  * else [iconId], an icon of the picker's catalog the person chose: an AI app's mark, its
///    initials, or any host icon;
///  * else [markId] known: that mark, in its own colour where it can be made out ([aiMarkTint]);
///  * else [initials]: those letters;
///  * else [icon], the bot where none is given.
///
/// [McpAppMark.forLabel] and [McpCallerMark] choose these by the trust rule at the top of this
/// file. The mark is decoration: a screen reader is given [name] instead.
class McpAppMark extends StatelessWidget {
  const McpAppMark({
    super.key,
    this.markId,
    this.initials = '',
    this.icon,
    this.name,
    this.size = 40,
    this.iconId,
    this.customIcon,
  });

  /// The mark of an app the person called [label].
  McpAppMark.forLabel(String? label, {super.key, this.size = 40})
      : markId = aiAppMarkIdForLabel(label),
        initials = aiAppInitials(label),
        icon = null,
        iconId = null,
        customIcon = null,
        name = label == null || label.trim().isEmpty ? null : label.trim();

  /// The mark of the AI app [app]: the icon the person chose for it, else its label's.
  McpAppMark.forToken(McpAppToken app, {super.key, this.size = 40})
      : markId = aiAppMarkIdForLabel(app.label),
        initials = aiAppInitials(app.label),
        icon = null,
        iconId = app.iconId,
        customIcon = app.customIcon,
        name = app.label.trim().isEmpty ? null : app.label.trim();

  /// The icon of the picker's catalog the person chose ([McpAppToken.iconId]).
  final String? iconId;

  /// The picture the person chose ([McpAppToken.customIcon]).
  final String? customIcon;

  final String? markId;
  final String initials;

  /// The sign drawn where there is neither a mark nor initials; null: the bot.
  final IconData? icon;

  /// The name read out for the tile; null: nothing is (the name stands beside it).
  final String? name;
  final double size;

  /// The tile's colour: on a dark theme a chip's, a step lighter than the cards and dialogs it sits
  /// on; on a light theme the raised white, told from them by its line (a light theme's chip is a
  /// grey that washes the marks' own colours out: Claude's would not hold [kAiMarkSeenAt] on it).
  static Color get tileColor =>
      ZestTokens.surfaceRaised.computeLuminance() > 0.5 ? ZestTokens.surfaceRaised : ZestTokens.surfaceChipStrong;

  @override
  Widget build(BuildContext context) {
    final tile = tileColor;
    final radius = size * 0.27;
    final picture = hostIconBytes(customIcon);
    // A chosen icon of the catalog: an AI app's mark or initials, as a label gives them; any other
    // in the colour measured for it, as a mark is.
    final chosenMark = OsCatalog.aiMarkOf(iconId);
    final chosenLetters = kAiAppIconLetters[iconId];
    final mark = chosenMark ?? (chosenLetters != null ? null : markId);
    final letters = chosenLetters ?? (chosenMark != null ? '' : initials);
    final svg = kAiAppMarkSvgs[mark];
    final Widget inside;
    if (chosenMark == null && chosenLetters == null && OsCatalog.has(iconId)) {
      final os = OsCatalog.get(iconId);
      inside = KeyedSubtree(
        key: ValueKey('ai-mark-icon-$iconId'),
        child: os.iconBuilder(size * 0.6, aiMarkTint(os.brandColor, tile, ZestTokens.textPrimary)),
      );
    } else if (svg != null) {
      final tint = aiMarkTint(Color(0xFF000000 | kAiAppMarkColors[mark]!), tile, ZestTokens.textPrimary);
      inside = SvgPicture.string(
        svg,
        key: ValueKey('ai-mark-$mark'),
        width: size * 0.6,
        height: size * 0.6,
        colorFilter: ColorFilter.mode(tint, BlendMode.srcIn),
      );
    } else if (letters.isNotEmpty) {
      inside = Text(
        letters,
        key: const ValueKey('ai-mark-initials'),
        maxLines: 1,
        softWrap: false,
        // A sign, not words: it keeps its size in the tile whatever the text size.
        textScaler: TextScaler.noScaling,
        style: TextStyle(
          fontFamily: 'GeistSans',
          fontSize: size * 0.38,
          height: 1,
          fontWeight: FontWeight.w600,
          letterSpacing: -0.2,
          color: ZestTokens.textSecondary,
        ),
      );
    } else {
      inside = Icon(icon ?? LucideIcons.bot,
          key: const ValueKey('ai-mark-bot'), size: size * 0.5, color: ZestTokens.textSecondary);
    }
    return Semantics(
      label: name,
      image: name != null,
      child: ExcludeSemantics(
        child: picture != null
            ? _picture(context, picture, radius)
            : Container(
                key: const ValueKey('ai-mark'),
                width: size,
                height: size,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: tile,
                  borderRadius: BorderRadius.circular(radius),
                  border: Border.all(color: ZestTokens.borderStrong),
                ),
                child: inside,
              ),
      ),
    );
  }

  /// The person's own picture filling the tile, cut to its corners, its line drawn over it: as it
  /// is, never tinted. One that will not draw shows what the rest would give.
  Widget _picture(BuildContext context, Uint8List bytes, double radius) {
    final fallback = McpAppMark(markId: markId, initials: initials, icon: icon, size: size, iconId: iconId);
    return Container(
      key: const ValueKey('ai-mark'),
      width: size,
      height: size,
      foregroundDecoration: BoxDecoration(
        borderRadius: BorderRadius.circular(radius),
        border: Border.all(color: ZestTokens.borderStrong),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(radius),
        child: Image.memory(
          bytes,
          key: const ValueKey('ai-mark-picture'),
          width: size,
          height: size,
          fit: BoxFit.cover,
          cacheWidth: (size * (MediaQuery.maybeDevicePixelRatioOf(context) ?? 1)).ceil(),
          gaplessPlayback: true,
          filterQuality: FilterQuality.medium,
          errorBuilder: (_, _, _) => fallback,
        ),
      ),
    );
  }
}

/// The mark of whoever asks a question: an AI app by the person's label for it, ZestSSH's own AI
/// by the provider the person set up for it. Never by the name the app gives itself (the trust
/// rule at the top of this file).
class McpCallerMark extends ConsumerWidget {
  const McpCallerMark(this.caller, {super.key, this.size = 40, this.name});

  final McpCaller caller;
  final double size;

  /// The name read out for the tile, where it differs from the label.
  final String? name;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!caller.inApp) {
      final label = caller.label?.trim() ?? '';
      // The icon the person chose for the app, by the token its request came with (which the
      // server checked): the tokens are read wherever an AI app can ask, never read for this.
      final id = caller.tokenId;
      final token = id == null || !ref.exists(mcpTokensProvider)
          ? null
          : ref.watch(mcpTokensProvider).valueOrNull?.where((t) => t.id == id).firstOrNull;
      return McpAppMark(
        markId: aiAppMarkIdForLabel(label),
        initials: aiAppInitials(label),
        name: name ?? (label.isEmpty ? null : label),
        size: size,
        iconId: token?.iconId,
        customIcon: token?.customIcon,
      );
    }
    AiSettings? settings;
    try {
      settings = ref.watch(aiSettingsProvider);
    } catch (_) {
      // (Settings that cannot be read: the bot icon.)
    }
    return McpAppMark(
      markId: settings == null ? null : aiProviderMarkId(settings),
      initials: settings == null ? '' : aiProviderInitials(settings),
      name: name ?? kInAppAiName,
      size: size,
    );
  }
}
