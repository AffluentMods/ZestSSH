#ifndef RUNNER_VIEW_WINDOWS_H_
#define RUNNER_VIEW_WINDOWS_H_

#include <flutter/encodable_value.h>
#include <flutter/flutter_view_controller.h>
#include <flutter/method_channel.h>
#include <flutter_windows.h>
#include <windows.h>

#include <map>
#include <memory>

// Windows of the app's own drawn by the main window's engine, each a view of
// it (a remote screen in a window of its own, 4.0). A second engine in the
// process, as desktop_multi_window opens, shares ANGLE's one Direct3D device
// with the first, and the two engines' threads drawing at once crashed in the
// graphics driver: one engine, drawing every window, never does.
//
// The channel zestssh/view_windows (lib/features/screens/window/view_windows.dart):
//   open {x?, y?, width, height}    -> {id, viewId}: a hidden window at that frame
//                                      (logical pixels) with a new view of its size
//   place {id, x, y, width, height, title}: where it is and its title; shown
//   focus {id}, close {id}, fullScreen {id, on}, ids -> [id]
// and to Dart: closeRequested {id} when its person closes the window (Dart
// takes the view out of its tree, then asks close).
class ViewWindows {
 public:
  // For the engine of [main_controller], its messages on that engine.
  explicit ViewWindows(flutter::FlutterViewController* main_controller);
  ~ViewWindows();

  ViewWindows(const ViewWindows&) = delete;
  ViewWindows& operator=(const ViewWindows&) = delete;

  // The window procedure of every such window (registered with its class).
  static LRESULT CALLBACK WndProcThunk(HWND hwnd, UINT message, WPARAM wparam,
                                       LPARAM lparam);

 private:
  struct Window {
    HWND top = nullptr;
    HWND child = nullptr;
    FlutterDesktopViewControllerRef controller = nullptr;
    // Full screen: the style and the place it had before.
    bool full_screen = false;
    LONG style_before = 0;
    WINDOWPLACEMENT placement_before{};
  };

  // Where a new window opens, in logical pixels as Dart gives them; where
  // Windows puts it when Dart names no place.
  struct OpenFrame {
    bool has_position = false;
    int x = 0;
    int y = 0;
    int width = 1100;
    int height = 720;
  };

  LRESULT Handle(int id, Window& w, HWND hwnd, UINT message, WPARAM wparam,
                 LPARAM lparam);

  void OnCall(const flutter::MethodCall<flutter::EncodableValue>& call,
              std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                  result);
  // A new hidden window at [frame], made the monitor's own, with a view made
  // at that size.
  bool Open(const OpenFrame& frame, int* id_out, int64_t* view_id_out);
  // [top], still hidden and with no view, to [frame].
  static bool MoveHidden(HWND top, const OpenFrame& frame);
  // Window [id] off the list, then removed (Remove).
  void Close(int id);
  // Window [id] destroyed some other way than Close: off the list, its view
  // removed, Dart told. Nothing where [id] is not [top]'s.
  void Forget(int id, HWND top);
  // The one way a window goes, from a failed open, a close and the app
  // closing alike: its view removed from the engine, then (with
  // [destroy_window]) its window destroyed. The caller has taken it off the
  // list first, so no window is removed twice.
  static void Remove(const Window& w, bool destroy_window);
  void SetFullScreen(Window& w, bool on);

  FlutterDesktopEngineRef engine_ = nullptr;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> channel_;
  std::map<int, Window> windows_;
  int next_id_ = 1000;
};

#endif  // RUNNER_VIEW_WINDOWS_H_
