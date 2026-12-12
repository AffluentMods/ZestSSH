// A harness for windows/runner/starting_window.cpp: the starting window, left to itself, goes when the
// app's own window (a window of the runner's class, in this process) is on screen, though nobody told it
// the app's window had shown. A real window flashes on screen for a second or two while this runs.
#include <windows.h>

#include <cstdio>
#include <cwchar>

#include "starting_window.h"

// This process's own starting window only: a ZestSSH running on this PC has one of the same class.
static bool StartingWindowIsUp() {
  struct Look {
    DWORD pid;
    bool found;
  } look = {::GetCurrentProcessId(), false};
  ::EnumWindows(
      [](HWND hwnd, LPARAM param) -> BOOL {
        auto* look = reinterpret_cast<Look*>(param);
        DWORD pid = 0;
        ::GetWindowThreadProcessId(hwnd, &pid);
        wchar_t name[64] = {};
        if (pid == look->pid && ::GetClassNameW(hwnd, name, 64) > 0 && wcscmp(name, L"ZestSSHStartingWindow") == 0) {
          look->found = true;
          return FALSE;
        }
        return TRUE;
      },
      reinterpret_cast<LPARAM>(&look));
  return look.found;
}

static bool WaitFor(bool want_up, DWORD ms) {
  const ULONGLONG until = ::GetTickCount64() + ms;
  while (::GetTickCount64() < until) {
    if (StartingWindowIsUp() == want_up) return true;
    ::Sleep(20);
  }
  return StartingWindowIsUp() == want_up;
}

static int Fail(const char* what) {
  std::printf("FAILED: %s\n", what);
  return 1;
}

int wmain() {
  starting_window::Options options;
  options.corner = L"test";
  options.delay_ms = 40;
  starting_window::Start(options);
  starting_window::Step(L"Reading your settings");
  starting_window::Step(L"Opening your data");

  if (!WaitFor(true, 3000)) return Fail("the starting window never came up");
  std::printf("ok: the starting window is up while the start goes on\n");

  // The app's window exists but is hidden: the starting window stays.
  WNDCLASSW wc = {};
  wc.lpfnWndProc = ::DefWindowProcW;
  wc.hInstance = ::GetModuleHandleW(nullptr);
  wc.lpszClassName = L"FLUTTER_RUNNER_WIN32_WINDOW";
  ::RegisterClassW(&wc);
  HWND app = ::CreateWindowExW(WS_EX_TOOLWINDOW, wc.lpszClassName, L"app", WS_POPUP, 0, 0, 10, 10, nullptr, nullptr,
                               wc.hInstance, nullptr);
  if (app == nullptr) return Fail("the stand-in window was not made");
  ::Sleep(900);
  if (!StartingWindowIsUp()) return Fail("it went while the app's window was still hidden");
  std::printf("ok: it stays while the app's window is hidden\n");

  // The app's window shows, and nothing is said to the starting window: it goes by itself.
  ::ShowWindow(app, SW_SHOWNOACTIVATE);
  if (!WaitFor(false, 5000)) return Fail("it stayed up with the app's window on screen");
  std::printf("ok: it goes by itself once the app's window is on screen\n");
  ::DestroyWindow(app);
  return 0;
}
