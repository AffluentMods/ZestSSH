import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
// ignore: implementation_imports
import 'package:xterm/src/ui/render.dart';
import 'package:xterm/xterm.dart';
import 'package:zestssh/features/sharing/terminal_snapshot.dart';
import 'package:zestssh/ui/widgets/terminal_link_open.dart';

/// Links a program names for its text (OSC 8, 5.0): `ESC ] 8 ; ; address ST`,
/// the text, `ESC ] 8 ; ; ST`. The text is a link to that address whatever it
/// says, so what is opened, asked about and shown beside the pointer is the
/// address the terminal was told, never the text. Before, the sequence was
/// thrown away and the text was plain (or, where it read as an address
/// itself, a link to what it said).
void main() {
  const st = '\x1b\\';
  String link(String address, String text, {String params = '', String end = st}) =>
      '\x1b]8;$params;$address$end$text\x1b]8;;$end';

  /// The address of the link the cell at [x] of buffer row [y] is part of.
  String? addressAt(Terminal t, int x, [int y = 0]) =>
      t.links.addressOf(t.buffer.lines[y].getLinkId(x));

  group('the terminal', () {
    test('the text between the two sequences is a link to the address named, and nothing else is', () {
      final t = Terminal(maxLines: 100)..resize(60, 6);
      t.write('see ${link('https://docs.example/a?x=1', 'the docs')} now');
      expect(t.buffer.lines[0].getText().trimRight(), 'see the docs now');
      for (var x = 0; x < 16; x++) {
        expect(addressAt(t, x), x >= 4 && x < 12 ? 'https://docs.example/a?x=1' : null, reason: 'column $x');
      }
      // Ended by BEL too, as many programs end it; an id parameter is its link's own.
      t.write('\r\n${link('https://b.example/', 'b', params: 'id=7', end: '\x07')}!');
      expect((addressAt(t, 0, 1), addressAt(t, 1, 1)), ('https://b.example/', null));
    });

    test('an address keeps its own semicolons; the same address is the same link', () {
      final t = Terminal(maxLines: 100)..resize(60, 6);
      t.write(link('https://a.example/?a=1;b=2;c', 'one'));
      t.write(' ');
      t.write(link('https://a.example/?a=1;b=2;c', 'two'));
      expect(addressAt(t, 0), 'https://a.example/?a=1;b=2;c');
      expect(t.buffer.lines[0].getLinkId(0), t.buffer.lines[0].getLinkId(4));
      expect(t.links.length, 1);
    });

    test('a link is no style: resetting the styles leaves it open, what is erased is in none, and a reset of the '
        'terminal\'s modes ends one left open', () {
      final t = Terminal(maxLines: 100)..resize(60, 6);
      t.write('\x1b]8;;https://a.example/$st\x1b[1mbold\x1b[0m plain');
      expect((addressAt(t, 0), addressAt(t, 8)), ('https://a.example/', 'https://a.example/'),
          reason: 'SGR 0 ends no link');
      // Erased to the end of the row, the link still open: the cells erased are in no link.
      t.write('\x1b[1;3H\x1b[K');
      expect((addressAt(t, 1), addressAt(t, 2), addressAt(t, 5)), ('https://a.example/', null, null));
      // A program that ended without ending its link: the next one starts clean.
      t.write('\x1b[!p\x1b[2;1Hafter');
      expect(addressAt(t, 0, 1), isNull);
    });

    test('an address with a space or a control character in it, or too long, is no link: its text is plain text', () {
      final t = Terminal(maxLines: 100)..resize(60, 6);
      final long = 'https://a.example/${'x' * TerminalLinks.maxAddressLength}';
      for (final bad in ['https://a.example/ b', 'https://a.example/\u0085x', long]) {
        t.write('\r\n${link(bad, 'text')}');
        expect(addressAt(t, 0, t.buffer.cursorY), isNull, reason: bad.length > 80 ? 'too long' : bad);
      }
      expect(t.links.length, 0);
      expect(TerminalLinks.acceptable('https://a.example/${'x' * 100}'), isTrue);
      expect(TerminalLinks.acceptable(''), isFalse);
    });

    test('a terminal keeps a bounded number of addresses: the oldest go, their text is plain text again, and no '
        'number is ever another address\'s', () {
      final links = TerminalLinks();
      final first = links.idOf('https://a.example/0');
      var last = first;
      for (var i = 1; i <= TerminalLinks.maxLinks + 5; i++) {
        final id = links.idOf('https://a.example/$i');
        expect(id, greaterThan(last), reason: 'never a number given before');
        last = id;
      }
      expect(links.length, TerminalLinks.maxLinks);
      expect(links.addressOf(first), isNull, reason: 'the oldest went');
      expect(links.addressOf(last), 'https://a.example/${TerminalLinks.maxLinks + 5}');
      // Named again, it is a new link under a new number, never the old cells'.
      expect(links.idOf('https://a.example/0'), greaterThan(last));
      expect(links.addressOf(first), isNull);
      // Long addresses: bounded by their characters together too.
      final big = TerminalLinks();
      final one = 'https://a.example/${'y' * 2000}';
      final kept = big.idOf('${one}0');
      for (var i = 1; i < 1200; i++) {
        big.idOf('$one$i');
      }
      expect(big.addressOf(kept), isNull);
      expect(big.length, lessThan(1200));
    });

    test('a link goes with its text to another width', () {
      final t = Terminal(maxLines: 100)..resize(40, 6);
      t.write('${'x' * 30}${link('https://a.example/long', 'twenty characters!!!')}');
      int linked() => [
            for (var y = 0; y < t.buffer.lines.length; y++)
              for (var x = 0; x < t.buffer.lines[y].length; x++)
                if (addressAt(t, x, y) == 'https://a.example/long') 1,
          ].length;
      expect(linked(), 20);
      t.resize(25, 6);
      expect(linked(), 20);
      t.resize(80, 6);
      expect(linked(), 20);
    });
  });

  group('the view', () {
    late List<String> opened;

    Future<Terminal> show(WidgetTester tester, {bool Function(String)? accepts}) async {
      tester.view.physicalSize = const Size(640, 240);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      opened = [];
      final terminal = Terminal(maxLines: 1000);
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: TerminalView(
            terminal,
            autofocus: true,
            hardwareKeyboardOnly: true,
            enableUrlDetection: true,
            onUrlTap: opened.add,
            linkTooltip: (address) => 'goes to $address',
            acceptsLink: accepts,
          ),
        ),
      ));
      await tester.pump();
      return terminal;
    }

    RenderTerminal render(WidgetTester tester) => tester.allRenderObjects.whereType<RenderTerminal>().single;

    TerminalUrl? at(WidgetTester tester, int x, [int y = 0]) => render(tester).getUrlAtCell(CellOffset(x, y));

    Offset cell(WidgetTester tester, Terminal terminal, int x, int row) {
      final r = render(tester);
      final topLeft = r.localToGlobal(r.getOffset(CellOffset(x, terminal.buffer.scrollBack + row)));
      return topLeft + Offset(r.cellSize.width / 2, r.cellSize.height / 2);
    }

    Future<void> ctrlClick(WidgetTester tester, Offset at) async {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      final gesture = await tester.startGesture(at, kind: ui.PointerDeviceKind.mouse);
      await gesture.up();
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump(const Duration(milliseconds: 400));
    }

    testWidgets('Ctrl+click on a named link opens the address it was given, not its text', (tester) async {
      final t = await show(tester);
      t.write('${link('https://docs.example/guide', 'the guide')} and https://plain.example/page');
      await tester.pump();
      final named = at(tester, 2)!;
      expect((named.url, named.explicit, named.startCol, named.endCol), ('https://docs.example/guide', true, 0, 9));
      final read = at(tester, 20)!;
      expect((read.url, read.explicit), ('https://plain.example/page', false));
      await ctrlClick(tester, cell(tester, t, 2, 0));
      expect(opened, ['https://docs.example/guide']);
    });

    // The reason the address is shown and asked about: text that reads as one
    // address, sent as a link to another.
    testWidgets('text that reads as an address but is a link to another opens, and is, the address named',
        (tester) async {
      final t = await show(tester);
      t.write(link('https://evil.example/login', 'https://bank.example/login'));
      await tester.pump();
      for (var x = 0; x < 26; x++) {
        final url = at(tester, x)!;
        expect((url.url, url.explicit), ('https://evil.example/login', true), reason: 'column $x');
      }
      expect(render(tester).getUrlAtCell(const CellOffset(26, 0)), isNull);
      await ctrlClick(tester, cell(tester, t, 10, 0));
      expect(opened, ['https://evil.example/login'], reason: 'one place opens one address: the one named');
    });

    testWidgets('the address is shown beside the pointer that rests on a named link, and on nothing else',
        (tester) async {
      final t = await show(tester);
      t.write('${link('https://docs.example/guide', 'the guide')} and https://plain.example/page');
      await tester.pump();
      final mouse = await tester.createGesture(kind: ui.PointerDeviceKind.mouse);
      await mouse.addPointer(location: cell(tester, t, 30, 3));
      addTearDown(mouse.removePointer);
      await mouse.moveTo(cell(tester, t, 3, 0));
      await tester.pump();
      expect(find.text('goes to https://docs.example/guide'), findsOneWidget);
      // On an address read out of the text, what it goes to is what it says: nothing more is shown.
      await mouse.moveTo(cell(tester, t, 20, 0));
      await tester.pump();
      expect(find.textContaining('goes to'), findsNothing);
      await mouse.moveTo(cell(tester, t, 3, 0));
      await tester.pump();
      expect(find.textContaining('goes to'), findsOneWidget);
      await mouse.moveTo(cell(tester, t, 30, 3));
      await tester.pump();
      expect(find.textContaining('goes to'), findsNothing);
    });

    testWidgets('a named link whose address the app does not open is plain text; text made a link without changing '
        'is found as one', (tester) async {
      final t = await show(tester, accepts: terminalLinkOpens);
      t.write(link('file:///etc/passwd', 'a file'));
      t.write('\r\nhello');
      await tester.pump();
      expect(at(tester, 2), isNull, reason: 'file: is no scheme a terminal\'s link opens');
      expect(at(tester, 2, 1), isNull);
      // The same text written again, as a link now: no text changed.
      t.write('\r${link('https://a.example/', 'hello')}');
      await tester.pump();
      expect(at(tester, 2, 1)?.url, 'https://a.example/');
      await ctrlClick(tester, cell(tester, t, 2, 0));
      expect(opened, isEmpty);
    });
  });

  test('which addresses a terminal\'s link may open, and how one is shown', () {
    for (final yes in ['https://a.example/', 'http://a.example', 'ssh://host', 'sftp://host/x', 'ftp://host']) {
      expect(terminalLinkOpens(yes), isTrue, reason: yes);
    }
    for (final no in ['file:///etc/passwd', 'javascript:alert(1)', 'data:text/html,x', 'vbscript:x', 'blob:x', 'x', '']) {
      expect(terminalLinkOpens(no), isFalse, reason: no);
    }
    // A direction override in an address is shown as what it is.
    expect(terminalLinkShown('https://a.example/\u202Egpj.exe'), isNot(contains('\u202E')));
  });

  test('a screen handed on (to a window of its own, to someone watching) keeps its links, and only them', () {
    final t = Terminal(maxLines: 100)..resize(40, 6);
    t.write('a ${link('https://docs.example/guide', 'guide')} b\r\n');
    // A link that runs on over the row's end.
    t.write('${'x' * 35}${link('https://a.example/long', 'ten chars!')}\r\nplain');
    final copy = Terminal(maxLines: 100)..resize(40, 6);
    copy.write(terminalSnapshot(t));
    for (var y = 0; y < t.buffer.lines.length; y++) {
      for (var x = 0; x < 40; x++) {
        expect(addressAt(copy, x, y), addressAt(t, x, y), reason: 'row $y column $x');
      }
      expect(copy.buffer.lines[y].getText(), t.buffer.lines[y].getText());
    }
    // What is written after it is in no link.
    copy.write('\r\nnext');
    expect(addressAt(copy, 0, copy.buffer.cursorY), isNull);
  });
}
