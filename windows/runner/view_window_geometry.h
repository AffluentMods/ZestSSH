#ifndef RUNNER_VIEW_WINDOW_GEOMETRY_H_
#define RUNNER_VIEW_WINDOW_GEOMETRY_H_

#include <windows.h>

// The sizes of a window of the app's own drawn as a view of the main engine
// (view_windows.h), worked out apart from the windows themselves so a test
// can check them (test/windows_runner/view_window_geometry_harness.cpp).
namespace view_window_geometry {

// Where a window goes for a frame in logical pixels (as Dart gives it) on a
// monitor of [dpi]: the window's outer rectangle in physical pixels.
inline RECT Frame(int x, int y, int width, int height, UINT dpi) {
  const double scale = (dpi == 0 ? 96 : dpi) / 96.0;
  const int left = static_cast<int>(x * scale);
  const int top = static_cast<int>(y * scale);
  return RECT{left, top, left + static_cast<int>(width * scale),
              top + static_cast<int>(height * scale)};
}

inline bool Same(const RECT& a, const RECT& b) {
  return a.left == b.left && a.top == b.top && a.right == b.right &&
         a.bottom == b.bottom;
}

// Whether the view inside a window is sized to its client area on a WM_SIZE
// of [type]: not for a window minimised, nor for an empty client area (a
// view sized to nothing makes its surface again for nothing, and again when
// the window comes back).
inline bool SizesView(WPARAM type, const RECT& client) {
  if (type == SIZE_MINIMIZED) return false;
  return client.right > client.left && client.bottom > client.top;
}

}  // namespace view_window_geometry

#endif  // RUNNER_VIEW_WINDOW_GEOMETRY_H_
