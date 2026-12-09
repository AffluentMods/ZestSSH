// The Windows runner's windows drawn as views of the main engine
// (windows/runner/view_windows.cpp): a remote screen's window of its own.
// Opening one, closing one and the app closing must go one way, a view's
// window must never size the view to nothing, and the window must forget its
// entry when it is destroyed. A window needs a desktop run of the app, so the
// sizes are checked by a harness built with Visual Studio
// (view_window_geometry_harness.cpp) and the wiring is read.
// The harness is skipped where no Visual Studio with the C++ tools is installed.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

const _vswhere = r'C:\Program Files (x86)\Microsoft Visual Studio\Installer\vswhere.exe';

String _read(String path) => File(path).readAsStringSync().replaceAll('\r\n', '\n');

/// The body of the function that starts at [signature] in [source].
String _body(String source, String signature) {
  final start = source.indexOf(signature);
  expect(start, isNot(-1), reason: signature);
  return source.substring(start, source.indexOf('\n}\n', start));
}

void main() {
  final cpp = _read('windows/runner/view_windows.cpp');

  test('a view is made once, at the size it is shown at: the window is placed first, hidden', () {
    final open = _body(cpp, 'bool ViewWindows::Open(');
    expect(open.indexOf('MoveHidden(w.top, frame)'), greaterThan(-1));
    expect(open.indexOf('MoveHidden(w.top, frame)'), lessThan(open.indexOf('FlutterDesktopEngineCreateViewController(')),
        reason: 'placed before the view is made');
    expect(open, contains('SetParent(w.child, w.top) == nullptr'), reason: 'a view that could not be parented fails');
    // "place" with that frame again moves nothing.
    expect(cpp, contains('!view_window_geometry::Same(now, target)'));
  });

  test('a failed open, a close and the app closing all go through Remove; nothing is removed twice', () {
    final open = _body(cpp, 'bool ViewWindows::Open(');
    expect(open, isNot(contains('DestroyWindow(')));
    expect(open, isNot(contains('FlutterDesktopViewControllerDestroy(')));
    expect('Remove(w, /*destroy_window=*/true);'.allMatches(open).length, greaterThanOrEqualTo(3));
    final close = _body(cpp, 'void ViewWindows::Close(');
    expect(close.indexOf('windows_.erase(it);'), lessThan(close.indexOf('Remove(w,')), reason: 'off the list first');
    // Only Remove destroys a view controller or a window of ours.
    expect('FlutterDesktopViewControllerDestroy('.allMatches(cpp).length, 1);
    final remove = _body(cpp, 'void ViewWindows::Remove(');
    expect(remove.indexOf('FlutterDesktopViewControllerDestroy('), lessThan(remove.indexOf('DestroyWindow(')),
        reason: 'the view before its window');
    expect(_body(cpp, 'ViewWindows::~ViewWindows()'), contains('Close('));
  });

  test('a window destroyed some other way forgets its entry and its view, and names no window after', () {
    final thunk = _body(cpp, 'LRESULT CALLBACK ViewWindows::WndProcThunk(');
    final nc = thunk.indexOf('message == WM_NCDESTROY');
    expect(nc, isNot(-1));
    expect(thunk.indexOf('SetWindowLongPtr(hwnd, GWLP_USERDATA, 0);', nc), greaterThan(nc));
    expect(thunk.indexOf('Forget(id, hwnd)', nc), greaterThan(nc));
    expect(cpp, contains('case WM_DESTROY:\n'));
    final forget = _body(cpp, 'void ViewWindows::Forget(');
    expect(forget.indexOf('windows_.erase(it);'), lessThan(forget.indexOf('Remove(w, /*destroy_window=*/false);')));
    expect(forget, contains('"closeRequested"'));
  });

  // Focusing a view while its window is being deactivated activates that window again (SetFocus
  // activates the parent of what it focuses): the main window pulled itself back over the
  // window being activated, a screen's window of its own among them.
  test('a window being deactivated does not focus its view: the main window and a view\'s window alike', () {
    for (final (file, child) in [
      ('windows/runner/win32_window.cpp', 'child_content_'),
      ('windows/runner/view_windows.cpp', 'w.child'),
    ]) {
      final source = _read(file);
      final start = source.indexOf('case WM_ACTIVATE:');
      expect(start, isNot(-1), reason: file);
      final body = source.substring(start, source.indexOf('return 0;', start));
      expect(body, contains('SetFocus($child)'), reason: file);
      expect(body, contains('LOWORD(wparam) != WA_INACTIVE'), reason: file);
    }
  });

  test('a window minimised, or with no client area, does not size its view to nothing', () {
    final size = cpp.substring(cpp.indexOf('case WM_SIZE:'), cpp.indexOf('case WM_DESTROY:'));
    expect(size, contains('view_window_geometry::SizesView(wparam, rect)'));
  });

  test('the sizes, built and run', () async {
    final found = await Process.run(_vswhere, [
      '-latest',
      '-products',
      '*',
      '-requires',
      'Microsoft.VisualStudio.Component.VC.Tools.x86.x64',
      '-property',
      'installationPath',
    ]);
    final install = '${found.stdout}'.trim();
    final vcvars = p.join(install, 'VC', 'Auxiliary', 'Build', 'vcvars64.bat');
    if (install.isEmpty || !File(vcvars).existsSync()) {
      markTestSkipped('No Visual Studio with the C++ tools on this PC');
      return;
    }
    final dir = await Directory.systemTemp.createTemp('zest_view_windows_');
    addTearDown(() => dir.delete(recursive: true));
    final runner = p.absolute('windows', 'runner');
    final build = File(p.join(dir.path, 'build.cmd'))
      ..writeAsStringSync(
        [
          '@echo off',
          'call "$vcvars" >nul',
          'cd /d "${dir.path}"',
          'cl /nologo /EHsc /std:c++17 /W4 /WX /DNOMINMAX /DUNICODE /D_UNICODE /I "$runner" '
              '"${p.absolute('test', 'windows_runner', 'view_window_geometry_harness.cpp')}" /Fe:harness.exe',
        ].join('\r\n'),
      );
    final built = await Process.run('cmd.exe', ['/d', '/c', build.path]);
    expect(built.exitCode, 0, reason: '${built.stdout}${built.stderr}');
    final run = await Process.run(p.join(dir.path, 'harness.exe'), const []).timeout(const Duration(minutes: 2));
    final said = '${run.stdout}';
    expect(run.exitCode, 0, reason: said);
    expect(said, isNot(contains('FAILED')));
    for (final line in const [
      'ok: at 150%: every side scaled',
      'ok: minimised: the view is not sized to nothing',
      'ok: no width: the view is left as it is',
      'ok: restored: the view follows the window',
      'all hold',
    ]) {
      expect(said, contains(line));
    }
  }, skip: !Platform.isWindows, timeout: const Timeout(Duration(minutes: 4)));

  test('"monitors" answers the work area of each monitor in logical pixels by its own DPI, as "place" takes a frame '
      '(where the AI window kept from before still fits)', () {
    final at = cpp.indexOf('if (method == "monitors")');
    expect(at, isNot(-1));
    expect(at, lessThan(cpp.indexOf('const int id = IntArg(args, "id", 0);')), reason: 'asked of no window');
    final body = cpp.substring(at, cpp.indexOf('return;', at));
    expect(body, contains('EnumDisplayMonitors('));
    expect(body, contains('info.rcWork'), reason: 'the work area, not under the taskbar');
    expect(body, contains('FlutterDesktopGetDpiForMonitor(monitor)'));
    for (final key in ['"x"', '"y"', '"width"', '"height"']) {
      expect(body, contains('flutter::EncodableValue($key)'));
    }
  });
}
