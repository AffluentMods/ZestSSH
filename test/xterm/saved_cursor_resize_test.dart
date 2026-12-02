import 'package:flutter_test/flutter_test.dart';
import 'package:xterm/xterm.dart';

/// A program saves the cursor (ESC 7, or CSI ? 1048 h), the screen gets
/// shorter while it runs (a split opened, a window resized, a phone's
/// keyboard coming up), and the program restores the cursor (ESC 8). The
/// saved row was taken as it was: the cursor stood below the last row, every
/// character written after that failed, and the session showed nothing more
/// until something placed the cursor absolutely (clear, reset).
void main() {
  /// A terminal of [rows] rows with a prompt on its last row.
  Terminal atLastRow({int columns = 80, int rows = 40, int maxLines = 1000}) {
    final terminal = Terminal(maxLines: maxLines);
    terminal.resize(columns, rows);
    for (var i = 1; i < rows; i++) {
      terminal.write('line $i\r\n');
    }
    terminal.write('alex@demo:~\$ ');
    return terminal;
  }

  List<Object> errorsOf(Terminal terminal) {
    final errors = <Object>[];
    terminal.onWriteError = (error, stack) => errors.add(error);
    return errors;
  }

  String screenOf(Terminal t) {
    final buffer = t.buffer;
    final rows = <String>[];
    for (var y = buffer.height - t.viewHeight; y < buffer.height; y++) {
      rows.add(buffer.lines[y].getText().trimRight());
    }
    return rows.join('\n');
  }

  test('Midnight Commander left after the screen got shorter: the cursor is on the screen and text shows', () {
    final t = atLastRow();
    final errors = errorsOf(t);
    expect(t.buffer.cursorY, 39);

    // What mc sends when it starts: save the cursor, the other screen.
    t.write('\x1b7\x1b[?47h');
    t.write('\x1b[H\x1b[2Jtwo panels');
    // The screen gets shorter while it runs.
    t.resize(80, 18);
    // What mc sends when it ends: the first screen, restore the cursor.
    t.write('\x1b[?47l\x1b8');

    expect(t.buffer.cursorY, lessThan(18));
    // The prompt moved up with the rows above it, and the cursor is on it.
    expect(t.buffer.currentLine.getText().trimRight(), r'alex@demo:~$');
    expect(t.buffer.cursorY, 17);
    expect(t.buffer.cursorX, 13);

    t.write('hello');
    expect(errors, isEmpty);
    expect(screenOf(t), contains(r'alex@demo:~$ hello'));

    t.write('\r\nfile1\r\n');
    expect(errors, isEmpty);
    expect(screenOf(t), contains('file1'));
  });

  test('CSI ? 1048 saves and restores the same way across a shorter screen', () {
    final t = atLastRow();
    final errors = errorsOf(t);
    t.write('\x1b[?1048h');
    t.resize(80, 10);
    t.write('\x1b[5;1H\x1b[?1048l');
    expect(t.buffer.cursorY, 9);
    expect(t.buffer.currentLine.getText().trimRight(), r'alex@demo:~$');
    t.write('ok');
    expect(errors, isEmpty);
    expect(screenOf(t), contains(r'alex@demo:~$ ok'));
  });

  test('a cursor saved on the other screen is held to a shorter and narrower screen', () {
    final t = atLastRow();
    final errors = errorsOf(t);
    // The other screen, the cursor in its last row and column, saved there.
    t.write('\x1b[?1049h\x1b[40;80H\x1b7');
    t.resize(30, 12);
    t.write('\x1b[H\x1b8');
    expect(t.buffer.cursorY, lessThan(12));
    expect(t.buffer.cursorX, lessThan(30));
    t.write('X');
    expect(errors, isEmpty);
    expect(screenOf(t), contains('X'));
  });

  test('a saved cursor follows its text when a wider screen joins the rows above it', () {
    final t = Terminal(maxLines: 1000);
    t.resize(20, 10);
    final errors = errorsOf(t);
    // Two lines of 40 letters, each wrapped over two rows of 20.
    t.write('${'a' * 40}\r\n');
    t.write('${'b' * 40}\r\n');
    t.write(r'alex@demo:~$ ');
    expect(t.buffer.cursorY, 4);
    t.write('\x1b7\x1b[?47h');
    // Twice as wide: each long line above the prompt is one row now, and
    // the prompt is two rows higher.
    t.resize(40, 10);
    t.write('\x1b[?47l\x1b8');
    expect(t.buffer.cursorY, 2);
    expect(t.buffer.currentLine.getText().trimRight(), r'alex@demo:~$');
    expect(t.buffer.cursorX, 13);
    t.write('ls');
    expect(errors, isEmpty);
    expect(screenOf(t), contains(r'alex@demo:~$ ls'));
  });

  test('a saved cursor moves down with its text when the screen gets taller again', () {
    final t = atLastRow(rows: 20);
    final errors = errorsOf(t);
    t.write('\x1b7\x1b[?47h');
    t.resize(80, 8);
    t.resize(80, 20);
    t.write('\x1b[?47l\x1b8');
    expect(t.buffer.currentLine.getText().trimRight(), r'alex@demo:~$');
    expect(t.buffer.cursorY, 19);
    t.write('pwd');
    expect(errors, isEmpty);
  });

  test('a saved cursor past the last column (a full row) is restored inside a narrower screen', () {
    final t = Terminal(maxLines: 100);
    t.resize(20, 5);
    t.reflowEnabled = false;
    final errors = errorsOf(t);
    t.write('x' * 20);
    t.write('\x1b7');
    t.resize(10, 5);
    t.write('\x1b8');
    expect(t.buffer.cursorX, lessThan(10));
    t.write('yz');
    expect(errors, isEmpty);
  });
}
