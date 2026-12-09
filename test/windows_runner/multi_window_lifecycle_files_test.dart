// The multi-window plugin's Windows window (packages/desktop_multi_window,
// vendored): its window procedure finds its object through the window's
// GWLP_USERDATA, and the manager deletes that object when told the window is
// gone. Told in WM_DESTROY, the object was deleted while the window still had
// messages to come (WM_NCDESTROY, its child view's destruction), each read
// from the deleted object; and the window was destroyed again from inside its
// own WM_DESTROY. A window run is not possible in a test (a desktop run of the
// app), so the order is read here.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

String _read(String path) => File(path).readAsStringSync().replaceAll('\r\n', '\n');

/// The body of `case <message>: { ... }` in [source].
String _case(String source, String message) {
  final start = source.indexOf('case $message: {');
  expect(start, isNot(-1), reason: message);
  final end = source.indexOf('\n    }', start);
  return source.substring(start, end);
}

void main() {
  const dir = 'packages/desktop_multi_window/windows';

  test('the object is let go only at WM_NCDESTROY, after the window stops pointing at it', () {
    final window = _read('$dir/flutter_window.cc');
    final destroy = _case(window, 'WM_DESTROY');
    expect(destroy, isNot(contains('OnWindowDestroy')), reason: 'not deleted while messages are still to come');
    final nc = window.indexOf('message == WM_NCDESTROY');
    expect(nc, isNot(-1));
    final clear = window.indexOf('SetWindowLongPtr(window, GWLP_USERDATA, 0);', nc);
    final told = window.indexOf('OnNcDestroy()', nc);
    expect(clear, greaterThan(nc));
    expect(told, greaterThan(clear), reason: 'the pointer is cleared before the object may be deleted');
    // The manager is told from OnNcDestroy, once.
    final onNc = window.indexOf('void FlutterWindow::OnNcDestroy()');
    expect(window.indexOf('callback->OnWindowDestroy(id_)', onNc), greaterThan(onNc));
  });

  test('the window is not destroyed again from inside its own destruction', () {
    final window = _read('$dir/flutter_window.cc');
    final body = window.substring(window.indexOf('void FlutterWindow::Destroy()'));
    expect(body.substring(0, body.indexOf('\n}')), isNot(contains('DestroyWindow(')));
  });

  test('a font change after the controller went asks nothing of it', () {
    final window = _read('$dir/flutter_window.cc');
    expect(_case(window, 'WM_FONTCHANGE'), contains('if (flutter_controller_)'));
  });

  test('no window is kept, and Dart gets an error, where its engine or view could not be made', () {
    final window = _read('$dir/flutter_window.cc');
    final ctor = window.substring(window.indexOf('FlutterWindow::FlutterWindow('), window.indexOf('// static'));
    expect(ctor, contains('if (window_handle == nullptr)'));
    final failed = ctor.indexOf('if (!flutter_controller_->engine() || !flutter_controller_->view())');
    expect(failed, isNot(-1));
    expect(ctor.indexOf('return;', failed), lessThan(ctor.indexOf('->view()->GetNativeWindow()')),
        reason: 'the view is not read from a controller without one');
    expect(ctor, contains('if (SetParent(view_handle, window_handle) == nullptr)'));
    expect(ctor.trimRight(), endsWith('valid_ = true;\n}'));
    expect(_read('$dir/multi_window_manager.cc'), contains('if (!window->IsValid())'));
    expect(_read('$dir/desktop_multi_window_plugin.cpp'), contains('if (window_id < 0)'));
  });

  test('a window object deleted with its window open leaves the window pointing at nothing', () {
    final window = _read('$dir/flutter_window.cc');
    final dtor = window.substring(window.indexOf('FlutterWindow::~FlutterWindow()'));
    expect(dtor.substring(0, dtor.indexOf('\n}')), contains('SetWindowLongPtr(window_handle_, GWLP_USERDATA, 0);'));
  });
}
