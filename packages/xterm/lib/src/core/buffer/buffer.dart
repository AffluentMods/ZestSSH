import 'dart:math' show max, min;

import 'package:xterm/src/core/buffer/cell_offset.dart';
import 'package:xterm/src/core/buffer/line.dart';
import 'package:xterm/src/core/buffer/range_line.dart';
import 'package:xterm/src/core/buffer/range.dart';
import 'package:xterm/src/core/cell.dart';
import 'package:xterm/src/core/charset.dart';
import 'package:xterm/src/core/cursor.dart';
import 'package:xterm/src/core/reflow.dart';
import 'package:xterm/src/core/state.dart';
import 'package:xterm/src/utils/circular_buffer.dart';
import 'package:xterm/src/utils/unicode_v11.dart';

class Buffer {
  final TerminalState terminal;

  final int maxLines;

  final bool isAltBuffer;

  /// Characters that break selection when calling [getWordBoundary]. If null,
  /// defaults to [defaultWordSeparators].
  final Set<int>? wordSeparators;

  Buffer(
    this.terminal, {
    required this.maxLines,
    required this.isAltBuffer,
    this.wordSeparators,
  }) {
    for (int i = 0; i < terminal.viewHeight; i++) {
      lines.push(_newEmptyLine());
    }

    resetVerticalMargins();
  }

  int _cursorX = 0;

  int _cursorY = 0;

  late int _marginTop;

  late int _marginBottom;

  var _savedCursorX = 0;

  var _savedCursorY = 0;

  final _savedCursorStyle = CursorStyle();

  final charset = Charset();

  /// Width of the viewport in columns. Also the index of the last column.
  int get viewWidth => terminal.viewWidth;

  /// Height of the viewport in rows. Also the index of the last line.
  int get viewHeight => terminal.viewHeight;

  /// lines of the buffer. the length of [lines] should always be equal or
  /// greater than [viewHeight].
  late final lines = IndexAwareCircularBuffer<BufferLine>(maxLines);

  /// Total number of lines in the buffer. Always equal or greater than
  /// [viewHeight].
  int get height => lines.length;

  /// Horizontal position of the cursor relative to the top-left cornor of the
  /// screen, starting from 0.
  int get cursorX => _cursorX.clamp(0, terminal.viewWidth - 1);

  /// Vertical position of the cursor relative to the top-left cornor of the
  /// screen, starting from 0.
  int get cursorY => _cursorY;

  /// Index of the first line in the scroll region.
  int get marginTop => _marginTop;

  /// Index of the last line in the scroll region.
  int get marginBottom => _marginBottom;

  /// The number of lines above the viewport.
  int get scrollBack => height - viewHeight;

  /// Vertical position of the cursor relative to the top of the buffer,
  /// starting from 0.
  int get absoluteCursorY => _cursorY + scrollBack;

  /// Absolute index of the first line in the scroll region.
  int get absoluteMarginTop => _marginTop + scrollBack;

  /// Absolute index of the last line in the scroll region.
  int get absoluteMarginBottom => _marginBottom + scrollBack;

  /// Writes data to the _terminal. Terminal sequences or special characters are
  /// not interpreted and directly added to the buffer.
  ///
  /// See also: [Terminal.write]
  void write(String text) {
    for (var char in text.runes) {
      writeChar(char);
    }
  }

  /// Writes a single character to the _terminal. Escape sequences or special
  /// characters are not interpreted and directly added to the buffer.
  ///
  /// See also: [Terminal.writeChar]
  void writeChar(int codePoint) {
    codePoint = charset.translate(codePoint);

    final cellWidth = unicodeV11.wcwidth(codePoint);

    // A character of no width (an accent, a variation selector, U+200D)
    // takes no cell: it goes with the character before it, as in tmux,
    // xterm and every terminal a program counts columns for. So does a wide
    // character that a U+200D joins to a wide one before it (the rest of a
    // family emoji). Each took a cell of its own here, which put the rest of
    // the line where the program, or tmux, did not have it: what tmux then
    // wrote in place landed on other characters, and text on screen and
    // copied from it was garbled. (Control characters, below U+00A0, are
    // left as they were.)
    if (codePoint >= 0xA0 &&
        (cellWidth == 0 || (cellWidth == 2 && _joinsPrevious()))) {
      _addToPrevious(codePoint);
      return;
    }

    if (_cursorX >= terminal.viewWidth) {
      index();
      setCursorX(0);
      if (terminal.autoWrapMode) {
        currentLine.isWrapped = true;
      }
    }

    final line = currentLine;
    line.setCell(_cursorX, codePoint, cellWidth, terminal.cursor);

    if (_cursorX < viewWidth) {
      _cursorX++;
    }

    if (cellWidth == 2) {
      writeChar(0);
    }
  }

  static const _zeroWidthJoiner = 0x200D;
  static const _emojiPresentation = 0xFE0F;

  /// The cell of the character just written, before the cursor: its line and
  /// column (the first cell of a wide one), or null when there is none there
  /// (the cursor at the start of a line no other runs on into, or a cell
  /// nothing was written to).
  (BufferLine, int)? _previousCell() {
    var line = currentLine;
    var x = (_cursorX >= viewWidth ? viewWidth : _cursorX) - 1;
    if (x < 0) {
      if (!line.isWrapped || absoluteCursorY == 0) return null;
      line = lines[absoluteCursorY - 1];
      x = viewWidth - 1;
    }
    if (x >= line.length) return null;
    if (line.getCodePoint(x) == 0 && x > 0 && line.getWidth(x - 1) == 2) x--;
    if (line.getCodePoint(x) == 0) return null;
    return (line, x);
  }

  /// Whether the character before the cursor is a wide one that a U+200D
  /// joins the next to.
  bool _joinsPrevious() {
    final previous = _previousCell();
    if (previous == null) return false;
    final (line, x) = previous;
    if (line.getWidth(x) != 2) return false;
    final marks = line.getMarks(x);
    return marks != null &&
        marks.isNotEmpty &&
        marks.codeUnitAt(marks.length - 1) == _zeroWidthJoiner;
  }

  /// Adds [codePoint] to the character before the cursor (see
  /// [BufferLine.getMarks]); with nothing there it is dropped. U+FE0F (show
  /// as an emoji) makes a character of one cell two, as tmux 3.3 and later
  /// count it, and the cursor moves on past the second cell.
  void _addToPrevious(int codePoint) {
    final previous = _previousCell();
    if (previous == null) return;
    final (line, x) = previous;
    if (codePoint == _emojiPresentation &&
        line.getWidth(x) == 1 &&
        identical(line, currentLine) &&
        _cursorX == x + 1 &&
        x + 1 < viewWidth) {
      final had = line.getMarks(x);
      line.setContent(x, line.getCodePoint(x) | (2 << CellContent.widthShift));
      if (had != null) {
        for (final mark in had.runes) {
          line.addMark(x, mark);
        }
      }
      // The second cell takes the first one's colours. A wide character
      // whose first half it was loses its second half.
      if (line.getWidth(x + 1) == 2 && x + 2 < line.length) {
        line.eraseCell(x + 2, terminal.cursor);
      }
      final cell = CellData.empty();
      line.getCellData(x, cell);
      cell.content = 0;
      line.setCellData(x + 1, cell);
      _cursorX = x + 2;
    }
    line.addMark(x, codePoint);
  }

  /// The line at the current cursor position.
  BufferLine get currentLine {
    return lines[absoluteCursorY];
  }

  void backspace() {
    if (_cursorX == 0 && currentLine.isWrapped) {
      currentLine.isWrapped = false;
      moveCursor(viewWidth - 1, -1);
    } else if (_cursorX == viewWidth) {
      moveCursor(-2, 0);
    } else {
      moveCursor(-1, 0);
    }
  }

  /// Erases the viewport from the cursor position to the end of the buffer,
  /// including the cursor position.
  void eraseDisplayFromCursor() {
    eraseLineFromCursor();

    for (var i = absoluteCursorY + 1; i < height; i++) {
      final line = lines[i];
      line.isWrapped = false;
      line.eraseRange(0, viewWidth, terminal.cursor);
    }
  }

  /// Erases the viewport from the top-left corner to the cursor, including the
  /// cursor.
  void eraseDisplayToCursor() {
    eraseLineToCursor();

    for (var i = 0; i < _cursorY; i++) {
      final line = lines[i + scrollBack];
      line.isWrapped = false;
      line.eraseRange(0, viewWidth, terminal.cursor);
    }
  }

  /// Erases the whole viewport.
  void eraseDisplay() {
    for (var i = 0; i < viewHeight; i++) {
      final line = lines[i + scrollBack];
      line.isWrapped = false;
      line.eraseRange(0, viewWidth, terminal.cursor);
    }
  }

  /// Erases the line from the cursor to the end of the line, including the
  /// cursor position.
  void eraseLineFromCursor() {
    currentLine.isWrapped = false;
    currentLine.eraseRange(_cursorX, viewWidth, terminal.cursor);
  }

  /// Erases the line from the start of the line to the cursor, including the
  /// cursor.
  void eraseLineToCursor() {
    currentLine.isWrapped = false;
    currentLine.eraseRange(0, _cursorX + 1, terminal.cursor);
  }

  /// Erases the line at the current cursor position.
  void eraseLine() {
    currentLine.isWrapped = false;
    currentLine.eraseRange(0, viewWidth, terminal.cursor);
  }

  /// Erases [count] cells starting at the cursor position.
  void eraseChars(int count) {
    final start = _cursorX;
    currentLine.eraseRange(start, start + count, terminal.cursor);
  }

  /// Scrolls the scroll region down by [lines]: its rows move towards the
  /// bottom, the last ones leave, and empty rows come in at the top.
  ///
  /// The rows are MOVED (see [IndexAwareCircularBuffer.shiftDown]), so each
  /// still knows it is in the buffer and where. They used to be assigned one
  /// over the other, which left every moved row marked as removed while it
  /// was on screen; a selection or a highlight on such a row showed nothing.
  /// That is what "highlighting is broken in vim/nano after you scroll" was.
  void scrollDown(int lines) {
    this.lines.shiftDown(
        absoluteMarginTop, absoluteMarginBottom, lines, _newScrolledLine);
  }

  /// Scrolls the scroll region up by [lines]: its rows move towards the top,
  /// the first ones leave, and empty rows come in at the bottom. See
  /// [scrollDown].
  void scrollUp(int lines) {
    this.lines.shiftUp(
        absoluteMarginTop, absoluteMarginBottom, lines, _newScrolledLine);
  }

  /// https://vt100.net/docs/vt100-ug/chapter3.html#IND IND: Index
  ///
  /// ESC D
  ///
  /// [index] causes the active position to move downward one line without
  /// changing the column position. If the active position is at the bottom
  /// margin, a scroll up is performed.
  void index() {
    if (isInVerticalMargin) {
      if (_cursorY == _marginBottom) {
        if (marginTop == 0 && !isAltBuffer) {
          lines.insert(absoluteMarginBottom + 1, _newScrolledLine());
          _compactLeftScreen();
        } else {
          scrollUp(1);
        }
      } else {
        moveCursorY(1);
      }
      return;
    }

    // the cursor is not in the scrollable region
    if (_cursorY >= viewHeight - 1) {
      // we are at the bottom
      if (isAltBuffer) {
        scrollUp(1);
      } else {
        lines.push(_newScrolledLine());
        _compactLeftScreen();
      }
    } else {
      // there're still lines so we simply move cursor down.
      moveCursorY(1);
    }
  }

  /// The row that has just scrolled off the top of the screen into the
  /// scrollback keeps only what it holds (see [BufferLine.compact]).
  void _compactLeftScreen() {
    final at = scrollBack - 1;
    if (at >= 0) lines[at].compact();
  }

  /// Every row of the scrollback above a screen [screenHeight] rows high
  /// keeps only what it holds. A row that is compacted already costs a look.
  void _compactScrollback(int screenHeight) {
    if (isAltBuffer) return;
    final end = lines.length - screenHeight;
    for (var i = 0; i < end; i++) {
      lines[i].compact();
    }
  }

  void lineFeed() {
    index();
    if (terminal.lineFeedMode) {
      setCursorX(0);
    }
  }

  /// https://terminalguide.namepad.de/seq/a_esc_cm/
  void reverseIndex() {
    if (isInVerticalMargin) {
      if (_cursorY == _marginTop) {
        scrollDown(1);
      } else {
        moveCursorY(-1);
      }
    } else {
      moveCursorY(-1);
    }
  }

  void cursorGoForward() {
    _cursorX = min(_cursorX + 1, viewWidth);
  }

  void setCursorX(int cursorX) {
    _cursorX = cursorX.clamp(0, viewWidth - 1);
  }

  void setCursorY(int cursorY) {
    _cursorY = cursorY.clamp(0, viewHeight - 1);
  }

  void moveCursorX(int offset) {
    setCursorX(_cursorX + offset);
  }

  void moveCursorY(int offset) {
    setCursorY(_cursorY + offset);
  }

  void setCursor(int cursorX, int cursorY) {
    var maxCursorY = viewHeight - 1;

    if (terminal.originMode) {
      cursorY += _marginTop;
      maxCursorY = _marginBottom;
    }

    _cursorX = cursorX.clamp(0, viewWidth - 1);
    _cursorY = cursorY.clamp(0, maxCursorY);
  }

  void moveCursor(int offsetX, int offsetY) {
    final cursorX = _cursorX + offsetX;
    final cursorY = _cursorY + offsetY;
    setCursor(cursorX, cursorY);
  }

  /// Save cursor position, charmap and text attributes.
  void saveCursor() {
    _savedCursorX = _cursorX;
    _savedCursorY = _cursorY;
    _savedCursorStyle.foreground = terminal.cursor.foreground;
    _savedCursorStyle.background = terminal.cursor.background;
    _savedCursorStyle.attrs = terminal.cursor.attrs;
    charset.save();
  }

  /// Restore cursor position, charmap and text attributes.
  ///
  /// The position is held to the screen as it is now: every other cursor
  /// move is, and a row saved on a taller screen would put the cursor below
  /// the last row, where nothing written after it can be stored. (The column
  /// may be one past the last: a cursor saved after a full row.)
  void restoreCursor() {
    _cursorX = _savedCursorX.clamp(0, viewWidth);
    _cursorY = _savedCursorY.clamp(0, viewHeight - 1);
    terminal.cursor.foreground = _savedCursorStyle.foreground;
    terminal.cursor.background = _savedCursorStyle.background;
    terminal.cursor.attrs = _savedCursorStyle.attrs;
    charset.restore();
  }

  /// Sets the vertical scrolling margin to [top] and [bottom].
  /// Both values must be between 0 and [viewHeight] - 1.
  void setVerticalMargins(int top, int bottom) {
    _marginTop = top.clamp(0, viewHeight - 1);
    _marginBottom = bottom.clamp(0, viewHeight - 1);

    _marginTop = min(_marginTop, _marginBottom);
    _marginBottom = max(_marginTop, _marginBottom);
  }

  bool get isInVerticalMargin {
    return _cursorY >= _marginTop && _cursorY <= _marginBottom;
  }

  void resetVerticalMargins() {
    setVerticalMargins(0, viewHeight - 1);
  }

  /// What a soft reset puts back on a screen: the whole of it scrolls,
  /// letters are letters, and the saved cursor is home with a plain pen.
  /// What is on the screen, and where the cursor is, stay.
  void resetState() {
    resetVerticalMargins();
    charset.reset();
    _savedCursorX = 0;
    _savedCursorY = 0;
    _savedCursorStyle.reset();
  }

  /// As when the terminal was new: empty, no scrollback, the cursor home.
  void reset() {
    clear();
    _cursorX = 0;
    _cursorY = 0;
    resetState();
  }

  void deleteChars(int count) {
    // (After a full line the cursor waits past the last column: what it stands
    // on is the last column, as [cursorX] says.)
    final start = cursorX;
    count = min(count, viewWidth - start);
    currentLine.removeCells(start, count, terminal.cursor);
  }

  /// Remove all lines above the top of the viewport.
  void clearScrollback() {
    if (height <= viewHeight) {
      return;
    }

    lines.trimStart(scrollBack);
  }

  /// The program switched to its other screen, so this one is no longer the
  /// one shown. A selection is of text on the screen that is shown: whatever
  /// was selected here ends with that. (Only lines something is anchored to
  /// are marked; nothing on this screen changes.)
  void leave() {
    lines.forEach((line) {
      if (line.anchors.isNotEmpty) line.touch();
    });
  }

  /// Clears the viewport and scrollback buffer. Then fill with empty lines.
  void clear() {
    lines.clear();
    for (int i = 0; i < viewHeight; i++) {
      lines.push(_newEmptyLine());
    }
  }

  void insertBlankChars(int count) {
    currentLine.insertCells(_cursorX, count, terminal.cursor);
  }

  void insertLines(int count) {
    if (!isInVerticalMargin) {
      return;
    }

    setCursorX(0);

    // From the cursor row to the bottom of the scroll region: the rows move
    // down by [count], the ones pushed past the bottom leave, and empty rows
    // come in at the cursor.
    lines.shiftDown(
        absoluteCursorY, absoluteMarginBottom, count, _newScrolledLine);
  }

  /// Remove [count] lines starting at the current cursor position. Lines below
  /// the removed lines are shifted up. This only affects the scrollable region.
  /// Lines outside the scrollable region are not affected.
  void deleteLines(int count) {
    if (!isInVerticalMargin) {
      return;
    }

    setCursorX(0);

    // The rows below the removed ones move up (moved, not copied: see
    // [scrollDown]) and empty rows come in at the bottom of the region.
    lines.shiftUp(
        absoluteCursorY, absoluteMarginBottom, count, _newScrolledLine);
  }

  void resize(int oldWidth, int oldHeight, int newWidth, int newHeight) {
    // 1. Adjust the height. A saved cursor goes with the rows as the cursor
    // does: where the rows move up or down on the screen, both move with
    // them, so a cursor restored after the resize is on the text it was
    // saved on.
    if (newHeight > oldHeight) {
      // Grow larger
      for (var i = 0; i < newHeight - oldHeight; i++) {
        if (newHeight > lines.length) {
          lines.push(_newEmptyLine(newWidth));
        } else {
          _cursorY++;
          _savedCursorY++;
        }
      }
    } else {
      // Shrink smaller
      for (var i = 0; i < oldHeight - newHeight; i++) {
        if (_cursorY > newHeight - 1) {
          _cursorY--;
          _savedCursorY--;
        } else {
          lines.pop();
        }
      }
    }

    // Ensure cursor is within the screen. Its column is held to the new
    // width once the text has been laid out again: before that, it is where
    // it stood in the old width, which is what the text moving with it
    // needs (held to the new width first, a cursor in the middle of a long
    // line was moved to the wrong cell before the line wrapped).
    //
    // A cursor one past the last column is waiting to wrap: a character was
    // just written in the last column, and the next one goes after it. It
    // is anchored on that character and put back one past it, so the next
    // character is not written over the last one (held to the last column,
    // a prompt or a progress line that filled its row lost its last
    // character to the next one typed after the window was resized).
    final waitingToWrap = _cursorX >= oldWidth;
    final savedWaitingToWrap = _savedCursorX >= oldWidth;
    var cursorPastLastColumn = waitingToWrap && newWidth == oldWidth;
    _cursorX = _cursorX.clamp(0, oldWidth - 1);
    _cursorY = _cursorY.clamp(0, newHeight - 1);
    _savedCursorY = _savedCursorY.clamp(0, newHeight - 1);

    // 2. Adjust the width.
    if (newWidth != oldWidth) {
      if (terminal.reflowEnabled && !isAltBuffer) {
        // The cursor goes with the text it stands after: long lines join or
        // break at the new width, so the row it is on moves up or down. It
        // used to keep its row number on the screen, and after a pane was
        // made narrower and then wider again it stood rows below the prompt,
        // where what was typed next landed.
        // (The screen is already [newHeight] rows high here, while the
        // terminal's own height is still the old one.) A cursor below every
        // row there is (the rows were cleared) keeps its place as before.
        final row = _cursorY + max<int>(0, lines.length - newHeight);
        final cursor = row < lines.length ? createAnchor(_cursorX, row) : null;
        // The saved cursor goes with its text the same way.
        final savedRow = _savedCursorY + max<int>(0, lines.length - newHeight);
        final saved = savedRow < lines.length
            ? createAnchor(_savedCursorX.clamp(0, oldWidth - 1), savedRow)
            : null;

        final reflowResult = reflow(lines, oldWidth, newWidth);

        while (reflowResult.length < newHeight) {
          reflowResult.add(_newEmptyLine(newWidth));
        }

        lines.replaceWith(reflowResult);

        // Rows the text grew by push the screen down; blank rows below the
        // cursor give way first, so the row it is on is not pushed up off
        // the screen while blank rows stay below it.
        if (cursor != null && cursor.attached) {
          while (lines.length > newHeight &&
              cursor.y < lines.length - newHeight &&
              lines[lines.length - 1].getTrimmedLength(newWidth) == 0) {
            lines.pop();
          }
        }

        if (cursor != null && cursor.attached) {
          _cursorX = _columnAfterReflow(cursor, newWidth, waitingToWrap: waitingToWrap);
          cursorPastLastColumn = _cursorX == newWidth;
          _cursorY = (cursor.y - max<int>(0, lines.length - newHeight)).clamp(0, newHeight - 1);
        }
        cursor?.dispose();
        if (saved != null && saved.attached) {
          _savedCursorX = _columnAfterReflow(saved, newWidth, waitingToWrap: savedWaitingToWrap);
          _savedCursorY = (saved.y - max<int>(0, lines.length - newHeight)).clamp(0, newHeight - 1);
        }
        saved?.dispose();
      } else {
        lines.forEach((item) => item.resize(newWidth));
        // Not laid out again: the text stays where it was, and the cursor
        // after it, which is a column of a wider screen.
        if (waitingToWrap) _cursorX = oldWidth;
      }
    }
    _cursorX = cursorPastLastColumn ? newWidth : _cursorX.clamp(0, newWidth - 1);
    // What is kept is never outside the screen (one past the last column is
    // a cursor saved after a full row).
    _savedCursorX = _savedCursorX.clamp(0, newWidth);
    _savedCursorY = _savedCursorY.clamp(0, newHeight - 1);

    // Rows the new layout put above the screen (laid out again, or pushed up
    // by a shorter screen) are scrollback now.
    _compactScrollback(newHeight);
  }

  /// The column of a cursor held by [anchor] once the text was laid out
  /// again at [width]; where [waitingToWrap], it was anchored on the
  /// character before it and goes one past that character. Right after a
  /// character that ends a full row it is one past the last column, waiting
  /// to wrap, as writing that character there leaves it; anywhere else it
  /// is held to the last column.
  static int _columnAfterReflow(CellAnchor anchor, int width, {required bool waitingToWrap}) {
    final x = anchor.x + (waitingToWrap ? 1 : 0);
    if (x < width) return x;
    final line = anchor.line;
    if (x == width && line != null && width > 0) {
      final last = width - 1;
      final endsInCharacter = line.getCodePoint(last) != 0 || (last > 0 && line.getWidth(last - 1) == 2);
      if (endsInCharacter) return width;
    }
    return width - 1;
  }

  /// Create a new [CellAnchor] at the specified [x] and [y] coordinates.
  CellAnchor createAnchor(int x, int y) {
    return lines[y].createAnchor(x);
  }

  /// Create a new [CellAnchor] at the specified [x] and [y] coordinates.
  CellAnchor createAnchorFromOffset(CellOffset offset) {
    return lines[offset.y].createAnchor(offset.x);
  }

  CellAnchor createAnchorFromCursor() {
    return createAnchor(cursorX, absoluteCursorY);
  }

  /// Create a new empty [BufferLine] with the current [viewWidth] if [width]
  /// is not specified.
  BufferLine _newEmptyLine([int? width]) {
    final line = BufferLine(width ?? viewWidth);
    return line;
  }

  /// An empty row that scrolls into view or is inserted between rows. It
  /// carries the current background colour, as it does in xterm and in every
  /// terminal that announces `bce` (and `xterm-256color` does): a program
  /// that has set a background and then scrolls counts on the new row having
  /// it, and draws only the text. Without it vim with a colour scheme lost
  /// the background (and the cursor line and colour column) of every row
  /// that scrolled in, until something forced a full repaint.
  ///
  /// Only the colour: a blank cell has no ink and no style of its own.
  BufferLine _newScrolledLine() {
    final line = BufferLine(viewWidth);
    final background = terminal.cursor.background;
    if (background != 0) {
      line.fillBackground(background);
    }
    return line;
  }

  static final defaultWordSeparators = <int>{
    0,
    r' '.codeUnitAt(0),
    r'.'.codeUnitAt(0),
    r':'.codeUnitAt(0),
    r'-'.codeUnitAt(0),
    r'\'.codeUnitAt(0),
    r'"'.codeUnitAt(0),
    r'*'.codeUnitAt(0),
    r'+'.codeUnitAt(0),
    r'/'.codeUnitAt(0),
    r'\'.codeUnitAt(0),
  };

  BufferRangeLine? getWordBoundary(CellOffset position) {
    var separators = wordSeparators ?? defaultWordSeparators;
    if (position.y >= lines.length) {
      return null;
    }

    var line = lines[position.y];
    var start = position.x;
    var end = position.x;

    do {
      if (start == 0) {
        break;
      }
      final char = line.getCodePoint(start - 1);
      if (separators.contains(char)) {
        break;
      }
      start--;
    } while (true);

    do {
      if (end >= viewWidth) {
        break;
      }
      final char = line.getCodePoint(end);
      if (separators.contains(char)) {
        break;
      }
      end++;
    } while (true);

    if (start == end) {
      return null;
    }

    return BufferRangeLine(
      CellOffset(start, position.y),
      CellOffset(end, position.y),
    );
  }

  /// Get the plain text content of the buffer including the scrollback.
  /// Accepts an optional [range] to get a specific part of the buffer.
  String getText([BufferRange? range]) {
    range ??= BufferRangeLine(
      CellOffset(0, 0),
      CellOffset(viewWidth - 1, height - 1),
    );

    range = range.normalized;

    final builder = StringBuffer();

    for (var segment in range.toSegments()) {
      if (segment.line < 0 || segment.line >= height) {
        continue;
      }
      final line = lines[segment.line];
      if (!(segment.line == range.begin.y ||
          segment.line == 0 ||
          line.isWrapped)) {
        builder.write("\n");
      }
      builder.write(line.getText(segment.start, segment.end));
    }

    return builder.toString();
  }

  /// Returns a debug representation of the buffer.
  @override
  String toString() {
    final builder = StringBuffer();
    final lineNumberLength = lines.length.toString().length;

    for (var i = 0; i < lines.length; i++) {
      final line = lines[i];

      builder.write('${i.toString().padLeft(lineNumberLength)}: |${lines[i]}|');

      if (line.isWrapped) {
        builder.write(' (⏎)');
      }

      builder.write('\n');
    }

    return builder.toString();
  }
}
