// The Windows runner's view_window_geometry.h (the sizes of a window of the
// app's own drawn as a view of the main engine), built on its own and driven
// by test/windows_runner/view_windows_runner_test.dart. No window is made.
//
//   harness.exe            runs the checks; exit code 0 where all hold

#include <windows.h>

#include <cstdio>

#include "view_window_geometry.h"

namespace {

int g_failures = 0;

void Check(bool ok, const char* what) {
  std::printf("%s: %s\n", ok ? "ok" : "FAILED", what);
  if (!ok) {
    ++g_failures;
  }
}

}  // namespace

int main() {
  using view_window_geometry::Frame;
  using view_window_geometry::Same;
  using view_window_geometry::SizesView;

  Check(Same(Frame(120, 100, 1100, 720, 96), RECT{120, 100, 1220, 820}),
        "at 100%: the frame as given");
  Check(Same(Frame(120, 100, 1100, 720, 144), RECT{180, 150, 1830, 1230}),
        "at 150%: every side scaled");
  Check(Same(Frame(120, 100, 1100, 720, 0), RECT{120, 100, 1220, 820}),
        "no DPI known: taken as 100%");
  // "place" with the frame the window was opened at moves nothing.
  Check(Same(Frame(120, 100, 1100, 720, 120), Frame(120, 100, 1100, 720, 120)),
        "the same frame on the same monitor: the same rectangle");

  Check(!SizesView(SIZE_MINIMIZED, RECT{0, 0, 0, 0}),
        "minimised: the view is not sized to nothing");
  Check(!SizesView(SIZE_MINIMIZED, RECT{0, 0, 800, 600}),
        "minimised with a client area: the view is left as it is");
  Check(!SizesView(SIZE_RESTORED, RECT{0, 0, 0, 600}),
        "no width: the view is left as it is");
  Check(!SizesView(SIZE_RESTORED, RECT{0, 0, 800, 0}),
        "no height: the view is left as it is");
  Check(SizesView(SIZE_RESTORED, RECT{0, 0, 800, 600}),
        "restored: the view follows the window");
  Check(SizesView(SIZE_MAXIMIZED, RECT{0, 0, 1920, 1040}),
        "maximised: the view follows the window");

  if (g_failures == 0) std::printf("all hold\n");
  return g_failures == 0 ? 0 : 1;
}
