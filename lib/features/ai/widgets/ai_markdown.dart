import 'package:flutter/material.dart';
import 'package:zestssh/features/help/guides/guide_entry.dart' show guidePageUri;
import 'package:zestssh/features/help/guides/guide_markdown.dart';
import 'package:zestssh/ui/screens/help/guide_markdown_view.dart';
import 'package:zestssh/ui/widgets/terminal_link_open.dart';

/// An answer of the AI as blocks: the Markdown the guides are read with, with nothing in it that
/// loads from anywhere. What a model writes is not trusted (a host's output it read can tell it
/// what to write): a picture is never fetched, its words stand in its place, so an answer cannot
/// make a request that carries something of the conversation in its address.
List<GuideBlock> aiAnswerBlocks(String text) =>
    // (A line break first: an answer that starts with a rule is not read as a page's frontmatter.)
    _withoutPictures(parseGuideMarkdown('\n$text'));

List<GuideBlock> _withoutPictures(List<GuideBlock> blocks) => [
      for (final b in blocks)
        switch (b) {
          GuideImage(:final alt, :final src) => GuideParagraph([GuideSpan(alt.trim().isEmpty ? src : alt)]),
          GuideCallout(:final children, :final kind, :final title) =>
            GuideCallout(_withoutPictures(children), kind: kind, title: title),
          GuideList(:final ordered, :final start, :final items) =>
            GuideList(ordered: ordered, start: start, items: [for (final item in items) _withoutPictures(item)]),
          _ => b,
        },
    ];

/// An answer of the AI, drawn as Markdown with the app's own widgets: headings, lists, tables and
/// code blocks (each with Copy). A link is opened as a link in a terminal is ([openTerminalLink]:
/// the same schemes, the address shown and asked about first), never by itself.
class AiAnswerMarkdown extends StatelessWidget {
  const AiAnswerMarkdown(this.text, {super.key, this.onPasteCode, this.pasteCodeLabel});

  final String text;

  /// Where given, a code block's code can be put into the terminal in front (5.2), named
  /// [pasteCodeLabel].
  final ValueChanged<String>? onPasteCode;
  final String? pasteCodeLabel;

  @override
  Widget build(BuildContext context) {
    return GuideMarkdownView(
      blocks: aiAnswerBlocks(text),
      // (Only what a link written without a site is read against: any guide's place.)
      slug: 'answer',
      fontSize: 13,
      onOpenGuide: (slug) => openTerminalLink(context, guidePageUri(slug).toString()),
      onOpenOutside: (uri) => openTerminalLink(context, uri.toString()),
      onPasteCode: onPasteCode,
      pasteCodeLabel: pasteCodeLabel,
    );
  }
}
