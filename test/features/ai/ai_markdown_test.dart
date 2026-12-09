import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/features/ai/widgets/ai_markdown.dart';
import 'package:zestssh/features/help/guides/guide_markdown.dart';

/// An answer of the AI as blocks: Markdown, with nothing in it that loads from anywhere.
void main() {
  bool anyPicture(List<GuideBlock> blocks) => blocks.any((b) => switch (b) {
        GuideImage() => true,
        GuideCallout(:final children) => anyPicture(children),
        GuideList(:final items) => items.any(anyPicture),
        _ => false,
      });

  test('a picture is never a picture, wherever it stands: its words, or its address where it has none', () {
    final blocks = aiAnswerBlocks('![load chart](https://collect.example.net/a.png?d=web-01)\n\n'
        '1. First\n\n   ![](https://docs.zestssh.com/guides/img/x.png)\n\n'
        '> quoted\n>\n> ![in a quote](https://example.org/q.png)\n');
    expect(anyPicture(blocks), isFalse);
    expect((blocks.first as GuideParagraph).text, 'load chart');
    final words = <String>[];
    void gather(List<GuideBlock> bs) {
      for (final b in bs) {
        switch (b) {
          case GuideParagraph():
            words.add(b.text);
          case GuideCallout(:final children):
            gather(children);
          case GuideList(:final items):
            items.forEach(gather);
          default:
            break;
        }
      }
    }

    gather(blocks);
    expect(words, containsAll(['https://docs.zestssh.com/guides/img/x.png', 'in a quote']));
  });

  test('code, lists and emphasis are read; an answer that starts with a rule loses nothing', () {
    final blocks = aiAnswerBlocks('---\nkept: yes\n---\n\nRun **this**:\n\n```sh\ndf -h\n```\n');
    expect(blocks.whereType<GuideCode>().single.code, 'df -h');
    final text = blocks.whereType<GuideParagraph>().map((p) => p.text).join(' ');
    expect(text, contains('kept: yes'));
    expect(text, contains('Run this:'));
  });

  test('a code block still open while the answer streams is read as code', () {
    final blocks = aiAnswerBlocks('Try:\n\n```sh\nuptime');
    expect(blocks.whereType<GuideCode>().single.code, contains('uptime'));
  });
}
