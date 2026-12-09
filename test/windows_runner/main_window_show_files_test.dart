// The Windows runner shows the main window at the first frame (flutter_window.cpp,
// SetNextFrameCallback). From 5.4 the app may have shown it before that, at the
// size and place it was left and maximised where it was. Read from the files:
// the runner must leave a window that is visible already as it is, since
// SW_SHOWNORMAL puts a maximised window back to its normal size (5.4.0 opened
// maximised for a moment, then small in the middle).

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('the runner does not put a window the app already showed back to its normal size', () {
    final window = File('windows/runner/win32_window.cpp').readAsStringSync().replaceAll('\r\n', '\n');
    final show = window.substring(window.indexOf('bool Win32Window::Show() {'));
    final body = show.substring(0, show.indexOf('\n}\n'));
    final guard = body.indexOf('if (::IsWindowVisible(window_handle_)) {');
    final normal = body.indexOf('ShowWindow(window_handle_, SW_SHOWNORMAL)');
    expect(guard, greaterThan(0), reason: 'Show() must return early for a visible window');
    expect(normal, greaterThan(guard), reason: 'the early return comes before SW_SHOWNORMAL');
    // And the first frame is still what calls it.
    final flutterWindow = File('windows/runner/flutter_window.cpp').readAsStringSync();
    expect(flutterWindow, contains('SetNextFrameCallback'));
    expect(flutterWindow, contains('this->Show();'));
  });
}
