#include "starting_window.h"

#include <windows.h>
#include <dwmapi.h>
#include <shellscalingapi.h>

#include <algorithm>
#include <cmath>
#include <cwchar>
#include <fstream>
#include <iterator>
#include <mutex>
#include <vector>

#include "resource.h"

#pragma comment(lib, "dwmapi.lib")
#pragma comment(lib, "shcore.lib")

namespace starting_window {
namespace {

// Sizes at 96 DPI, scaled to the monitor's.
constexpr int kWidth = 380;
// The app's start has a few steps; an update's, the bar below them too.
constexpr int kHeight = 152;
constexpr int kHeightWithBar = 196;
constexpr int kPad = 18;
constexpr int kLinesTop = 52;
constexpr int kLineHeight = 21;

// The app's dark theme (lib/theme/app_colors.dart).
constexpr COLORREF kBackground = RGB(0x13, 0x13, 0x16);
constexpr COLORREF kBorder = RGB(0x2A, 0x2A, 0x2E);
constexpr COLORREF kTitle = RGB(0xE6, 0xE3, 0xDA);
constexpr COLORREF kText = RGB(0xC9, 0xC6, 0xBD);
constexpr COLORREF kMuted = RGB(0x8D, 0x8B, 0x83);
constexpr COLORREF kDim = RGB(0x5C, 0x5A, 0x55);
constexpr COLORREF kOrange = RGB(0xFF, 0x7A, 0x1A);
constexpr COLORREF kOk = RGB(0x4F, 0x9D, 0x69);
constexpr COLORREF kError = RGB(0xF0, 0x73, 0x6B);
constexpr COLORREF kTrack = RGB(0x26, 0x26, 0x2A);

constexpr UINT kWmChanged = WM_APP + 1;
constexpr UINT_PTR kShowTimer = 1;
constexpr UINT_PTR kTickTimer = 2;
constexpr int kTickMs = 16;
constexpr int kCharMs = 16;
constexpr int kBlinkMs = 530;
constexpr int kFadeInMs = 120;
constexpr int kFadeOutMs = 170;
// Once on screen: at least this long, and the last line seen done this long.
constexpr int kMinShownMs = 650;
constexpr int kDoneHoldMs = 220;
// The window looks for the app's own window this often, and gives up waiting for the app's word after this long.
constexpr int kLookMs = 250;
constexpr int kGiveUpMs = 120000;

// kStopped: a step that did not finish, no mark (the failure follows it).
enum class LineState { kRunning, kDone, kStopped, kFailed };

struct Line {
  std::wstring text;
  LineState state = LineState::kRunning;
};

// What the other threads tell the window, under [mutex].
struct Shared {
  std::mutex mutex;
  std::vector<Line> lines;  // lines[0] is the command
  double progress = 0;
  bool ending = false;
  HWND hwnd = nullptr;
  HANDLE thread = nullptr;
  HANDLE ready = nullptr;
  bool started = false;
};

Shared& shared() {
  static Shared* s = new Shared();  // never destroyed: other threads may still call in at exit
  return *s;
}

Options g_options;

void Notify() {
  HWND hwnd;
  {
    std::lock_guard<std::mutex> lock(shared().mutex);
    hwnd = shared().hwnd;
  }
  if (hwnd != nullptr) ::PostMessageW(hwnd, kWmChanged, 0, 0);
}

bool AnimationsOn() {
  BOOL on = TRUE;
  if (!::SystemParametersInfoW(SPI_GETCLIENTAREAANIMATION, 0, &on, 0)) return true;
  return on != FALSE;
}

// ── The window's own state (its thread only) ─────────────────────────────

struct View {
  HWND hwnd = nullptr;
  UINT dpi = 96;
  bool animate = true;
  bool dwm_border = false;
  bool shown = false;
  ULONGLONG shown_at = 0;
  ULONGLONG fade_from = 0;
  int fade = 0;  // 1 in, -1 out, 0 none
  BYTE alpha = 0;
  std::vector<Line> lines;          // a copy of Shared::lines
  std::vector<double> typed;        // characters typed of each line
  double progress_shown = 0;
  double progress_target = 0;
  bool ending = false;
  ULONGLONG all_done_at = 0;        // when every line was typed out after End()
  ULONGLONG last_tick = 0;
  ULONGLONG last_look = 0;
  HFONT title_font = nullptr;
  HFONT mono_font = nullptr;
  HFONT corner_font = nullptr;
  HFONT script_font = nullptr;      // a step in a script the terminal font lacks
  HICON icon = nullptr;
  HANDLE font_memory = nullptr;
  std::wstring mono_face = L"Consolas";
};

View g_view;

int S(int v) { return ::MulDiv(v, static_cast<int>(g_view.dpi), 96); }

void LoadMonoFace() {
  if (!g_options.mono_font_file.empty()) {
    std::ifstream in(g_options.mono_font_file, std::ios::binary);
    if (in) {
      std::vector<char> bytes((std::istreambuf_iterator<char>(in)), std::istreambuf_iterator<char>());
      DWORD count = 0;
      if (!bytes.empty()) {
        g_view.font_memory = ::AddFontMemResourceEx(bytes.data(), static_cast<DWORD>(bytes.size()), nullptr, &count);
      }
      if (g_view.font_memory != nullptr && count > 0) {
        g_view.mono_face = L"JetBrains Mono";
        return;
      }
    }
  }
  // Windows 11 has Cascadia Mono; every Windows has Consolas.
  HDC dc = ::GetDC(nullptr);
  LOGFONTW lf = {};
  lf.lfCharSet = DEFAULT_CHARSET;
  wcscpy_s(lf.lfFaceName, L"Cascadia Mono");
  bool found = false;
  ::EnumFontFamiliesExW(
      dc, &lf,
      [](const LOGFONTW*, const TEXTMETRICW*, DWORD, LPARAM found) -> int {
        *reinterpret_cast<bool*>(found) = true;
        return 0;
      },
      reinterpret_cast<LPARAM>(&found), 0);
  ::ReleaseDC(nullptr, dc);
  if (found) g_view.mono_face = L"Cascadia Mono";
}

HFONT MakeFont(const wchar_t* face, int px, int weight) {
  return ::CreateFontW(-S(px), 0, 0, 0, weight, FALSE, FALSE, FALSE, DEFAULT_CHARSET, OUT_DEFAULT_PRECIS,
                       CLIP_DEFAULT_PRECIS, CLEARTYPE_QUALITY, DEFAULT_PITCH, face);
}

void MakeFonts() {
  if (g_view.title_font) ::DeleteObject(g_view.title_font);
  if (g_view.mono_font) ::DeleteObject(g_view.mono_font);
  if (g_view.corner_font) ::DeleteObject(g_view.corner_font);
  if (g_view.script_font) ::DeleteObject(g_view.script_font);
  if (g_view.icon) ::DestroyIcon(g_view.icon);
  g_view.title_font = MakeFont(L"Segoe UI Semibold", 15, FW_NORMAL);
  g_view.mono_font = MakeFont(g_view.mono_face.c_str(), 13, FW_NORMAL);
  g_view.corner_font = MakeFont(g_view.mono_face.c_str(), 11, FW_NORMAL);
  // Segoe UI, which Windows fills in for Chinese, Japanese, Korean, Arabic
  // and Devanagari; the terminal fonts have Latin, Greek and Cyrillic only.
  g_view.script_font = MakeFont(L"Segoe UI", 13, FW_NORMAL);
  g_view.icon = static_cast<HICON>(::LoadImageW(::GetModuleHandleW(nullptr), MAKEINTRESOURCEW(IDI_APP_ICON),
                                                IMAGE_ICON, S(20), S(20), LR_DEFAULTCOLOR));
}

// Whether [text] has a character beyond Latin, Greek and Cyrillic.
bool NeedsScriptFont(const std::wstring& text) {
  return std::any_of(text.begin(), text.end(), [](wchar_t c) { return c >= 0x0530; });
}

int TextWidth(HDC dc, const std::wstring& text, size_t count) {
  if (count == 0) return 0;
  SIZE size = {};
  ::GetTextExtentPoint32W(dc, text.c_str(), static_cast<int>(count), &size);
  return size.cx;
}

void DrawRun(HDC dc, int& x, int y, const std::wstring& text, size_t count, COLORREF color, int right) {
  if (count == 0 || x >= right) return;
  ::SetTextColor(dc, color);
  RECT r = {x, y, right, y + S(kLineHeight)};
  ::DrawTextW(dc, text.c_str(), static_cast<int>(count), &r,
              DT_LEFT | DT_SINGLELINE | DT_VCENTER | DT_NOPREFIX | DT_END_ELLIPSIS);
  x += TextWidth(dc, text, count);
}

void Paint(HDC target) {
  const int w = S(kWidth);
  const int h = S(g_options.progress_bar ? kHeightWithBar : kHeight);
  HDC dc = ::CreateCompatibleDC(target);
  HBITMAP bitmap = ::CreateCompatibleBitmap(target, w, h);
  HGDIOBJ old_bitmap = ::SelectObject(dc, bitmap);

  RECT all = {0, 0, w, h};
  HBRUSH background = ::CreateSolidBrush(kBackground);
  ::FillRect(dc, &all, background);
  ::DeleteObject(background);
  if (!g_view.dwm_border) {
    HBRUSH border = ::CreateSolidBrush(kBorder);
    ::FrameRect(dc, &all, border);
    ::DeleteObject(border);
  }
  ::SetBkMode(dc, TRANSPARENT);

  // The name, the icon, the corner text.
  if (g_view.icon) ::DrawIconEx(dc, S(kPad), S(15), g_view.icon, S(20), S(20), 0, nullptr, DI_NORMAL);
  HGDIOBJ old_font = ::SelectObject(dc, g_view.title_font);
  ::SetTextColor(dc, kTitle);
  RECT title = {S(kPad) + S(28), S(12), w / 2 + S(40), S(38)};
  ::DrawTextW(dc, g_options.title.c_str(), -1, &title, DT_LEFT | DT_SINGLELINE | DT_VCENTER | DT_NOPREFIX);
  if (!g_options.corner.empty()) {
    ::SelectObject(dc, g_view.corner_font);
    ::SetTextColor(dc, kMuted);
    RECT corner = {w / 2 - S(20), S(12), w - S(kPad), S(38)};
    ::DrawTextW(dc, g_options.corner.c_str(), -1, &corner,
                DT_RIGHT | DT_SINGLELINE | DT_VCENTER | DT_NOPREFIX | DT_END_ELLIPSIS);
  }

  // The terminal.
  ::SelectObject(dc, g_view.mono_font);
  const int bottom = h - S(g_options.progress_bar ? 30 : 12);
  const int max_lines = std::max(1, (bottom - S(kLinesTop)) / S(kLineHeight));
  const size_t count = g_view.lines.size();
  const size_t first = count > static_cast<size_t>(max_lines) ? count - max_lines : 0;
  const ULONGLONG now = ::GetTickCount64();
  const bool cursor_on = !g_view.animate || ((now / kBlinkMs) % 2 == 0);
  const int right = w - S(kPad);
  for (size_t i = first; i < count; ++i) {
    const Line& line = g_view.lines[i];
    const int y = S(kLinesTop) + static_cast<int>(i - first) * S(kLineHeight);
    int x = S(kPad);
    const size_t typed = std::min(line.text.size(), static_cast<size_t>(g_view.typed[i]));
    const bool failed = line.state == LineState::kFailed;
    if (i == 0) {
      DrawRun(dc, x, y, L"$ ", 2, kOrange, right);
      DrawRun(dc, x, y, line.text, typed, kTitle, right);
    } else {
      DrawRun(dc, x, y, L"> ", 2, kDim, right);
      const bool script = NeedsScriptFont(line.text);
      if (script) ::SelectObject(dc, g_view.script_font);
      DrawRun(dc, x, y, line.text, typed, failed ? kError : kText, right);
      if (script) ::SelectObject(dc, g_view.mono_font);
    }
    const bool typed_out = typed >= line.text.size();
    const bool last = i + 1 == count;
    if (typed_out && i > 0 && line.state == LineState::kDone) {
      DrawRun(dc, x, y, L"  ok", 4, kOk, right);
    } else if (typed_out && failed) {
      DrawRun(dc, x, y, L"  !", 3, kError, right);
    }
    if (last && !failed && !(g_view.ending && typed_out) && cursor_on) {
      const int cx = x + S(2);
      RECT cursor = {cx, y + S(4), cx + S(7), y + S(kLineHeight) - S(3)};
      if (cursor.right <= right) {
        HBRUSH orange = ::CreateSolidBrush(kOrange);
        ::FillRect(dc, &cursor, orange);
        ::DeleteObject(orange);
      }
    }
  }

  if (g_options.progress_bar) {
    const int top = h - S(kPad) - S(3);
    RECT track = {S(kPad), top, w - S(kPad), top + S(3)};
    HBRUSH track_brush = ::CreateSolidBrush(kTrack);
    ::FillRect(dc, &track, track_brush);
    ::DeleteObject(track_brush);
    RECT fill = track;
    fill.right = track.left + static_cast<int>((track.right - track.left) * std::clamp(g_view.progress_shown, 0.0, 1.0));
    const bool failed = !g_view.lines.empty() && g_view.lines.back().state == LineState::kFailed;
    if (fill.right > fill.left) {
      HBRUSH orange = ::CreateSolidBrush(failed ? kError : kOrange);
      ::FillRect(dc, &fill, orange);
      ::DeleteObject(orange);
    }
  }

  ::BitBlt(target, 0, 0, w, h, dc, 0, 0, SRCCOPY);
  ::SelectObject(dc, old_font);
  ::SelectObject(dc, old_bitmap);
  ::DeleteObject(bitmap);
  ::DeleteDC(dc);
}

void SetAlpha(BYTE alpha) {
  g_view.alpha = alpha;
  ::SetLayeredWindowAttributes(g_view.hwnd, 0, alpha, LWA_ALPHA);
}

// The shared lines into the window's copy; a line new since the last look
// starts typing, and every line before it is typed out at once.
void TakeShared() {
  std::vector<Line> lines;
  double progress;
  bool ending;
  {
    std::lock_guard<std::mutex> lock(shared().mutex);
    lines = shared().lines;
    progress = shared().progress;
    ending = shared().ending;
  }
  g_view.lines = lines;
  g_view.typed.resize(lines.size(), 0);
  for (size_t i = 0; i + 1 < lines.size(); ++i) {
    g_view.typed[i] = static_cast<double>(lines[i].text.size());
  }
  // The line under way types (from where it was) once the window is up.
  if (!lines.empty() && !g_view.animate) {
    g_view.typed.back() = static_cast<double>(lines.back().text.size());
  }
  g_view.progress_target = progress;
  if (!g_view.animate) g_view.progress_shown = progress;
  if (ending && !g_view.ending) {
    g_view.ending = true;
    if (!g_view.shown) {
      ::DestroyWindow(g_view.hwnd);
      return;
    }
  }
  ::InvalidateRect(g_view.hwnd, nullptr, FALSE);
}

void Show() {
  if (g_view.shown) return;
  g_view.shown = true;
  g_view.shown_at = ::GetTickCount64();
  TakeShared();
  if (!::IsWindow(g_view.hwnd)) return;
  // In front, as the window just asked for (the person started the app, or
  // the update): the app's own window takes the focus from it a moment later.
  ::ShowWindow(g_view.hwnd, SW_SHOW);
  if (g_view.animate) {
    g_view.fade = 1;
    g_view.fade_from = g_view.shown_at;
  } else {
    SetAlpha(255);
  }
  g_view.last_tick = g_view.shown_at;
  ::SetTimer(g_view.hwnd, kTickTimer, kTickMs, nullptr);
}

// Whether the app's own window (the runner's, in this process) is on screen. The runner tells the
// window so when it shows (End), and the app says so when it has its window; this is the third way,
// for the day neither word arrives: a window that stays up with the app running behind it is worse
// than one that goes a moment early.
bool AppWindowIsUp() {
  struct Look {
    DWORD pid;
    bool found;
  } look = {::GetCurrentProcessId(), false};
  ::EnumWindows(
      [](HWND hwnd, LPARAM param) -> BOOL {
        auto* look = reinterpret_cast<Look*>(param);
        DWORD pid = 0;
        ::GetWindowThreadProcessId(hwnd, &pid);
        if (pid != look->pid || !::IsWindowVisible(hwnd)) return TRUE;
        wchar_t name[64] = {};
        if (::GetClassNameW(hwnd, name, 64) > 0 && wcscmp(name, L"FLUTTER_RUNNER_WIN32_WINDOW") == 0) {
          look->found = true;
          return FALSE;
        }
        return TRUE;
      },
      reinterpret_cast<LPARAM>(&look));
  return look.found;
}

void Tick() {
  const ULONGLONG now = ::GetTickCount64();
  const double dt = static_cast<double>(now - g_view.last_tick);
  g_view.last_tick = now;

  if (!g_view.ending && now - g_view.last_look >= kLookMs) {
    g_view.last_look = now;
    if (AppWindowIsUp() || (!g_options.progress_bar && now - g_view.shown_at >= kGiveUpMs)) End();
  }

  if (g_view.fade == 1) {
    const double t = std::min(1.0, (now - g_view.fade_from) / static_cast<double>(kFadeInMs));
    SetAlpha(static_cast<BYTE>(255 * t));
    if (t >= 1) g_view.fade = 0;
  } else if (g_view.fade == -1) {
    const double t = std::min(1.0, (now - g_view.fade_from) / static_cast<double>(kFadeOutMs));
    SetAlpha(static_cast<BYTE>(255 * (1 - t)));
    if (t >= 1) {
      ::DestroyWindow(g_view.hwnd);
      return;
    }
  }

  // Typing: the line under way, a character every kCharMs (faster while
  // ending, to finish).
  bool all_typed = true;
  for (size_t i = 0; i < g_view.lines.size(); ++i) {
    const double full = static_cast<double>(g_view.lines[i].text.size());
    if (g_view.typed[i] < full) {
      g_view.typed[i] = std::min(full, g_view.typed[i] + dt / (g_view.ending ? kCharMs / 3.0 : kCharMs));
      all_typed = all_typed && g_view.typed[i] >= full;
    }
  }
  // The bar eases toward where it should be.
  g_view.progress_shown += (g_view.progress_target - g_view.progress_shown) * std::min(1.0, dt / 120.0);

  if (g_view.ending && g_view.fade != -1) {
    if (all_typed && g_view.all_done_at == 0) g_view.all_done_at = now;
    const bool long_enough = now - g_view.shown_at >= kMinShownMs;
    if (g_view.all_done_at != 0 && now - g_view.all_done_at >= kDoneHoldMs && long_enough) {
      if (g_view.animate) {
        g_view.fade = -1;
        g_view.fade_from = now;
      } else {
        ::DestroyWindow(g_view.hwnd);
        return;
      }
    }
  }
  ::InvalidateRect(g_view.hwnd, nullptr, FALSE);
}

LRESULT CALLBACK WndProc(HWND hwnd, UINT message, WPARAM wparam, LPARAM lparam) {
  switch (message) {
    case WM_TIMER:
      if (wparam == kShowTimer) {
        ::KillTimer(hwnd, kShowTimer);
        Show();
      } else if (wparam == kTickTimer) {
        Tick();
      }
      return 0;
    case kWmChanged:
      TakeShared();
      return 0;
    case WM_PAINT: {
      PAINTSTRUCT ps;
      HDC dc = ::BeginPaint(hwnd, &ps);
      Paint(dc);
      ::EndPaint(hwnd, &ps);
      return 0;
    }
    case WM_PRINTCLIENT:
      Paint(reinterpret_cast<HDC>(wparam));
      return 0;
    case WM_ERASEBKGND:
      return 1;
    case WM_DPICHANGED: {
      g_view.dpi = HIWORD(wparam);
      MakeFonts();
      const RECT* r = reinterpret_cast<RECT*>(lparam);
      ::SetWindowPos(hwnd, nullptr, r->left, r->top, r->right - r->left, r->bottom - r->top,
                     SWP_NOZORDER | SWP_NOACTIVATE);
      return 0;
    }
    case WM_DESTROY: {
      {
        std::lock_guard<std::mutex> lock(shared().mutex);
        shared().hwnd = nullptr;
      }
      ::PostQuitMessage(0);
      return 0;
    }
  }
  return ::DefWindowProcW(hwnd, message, wparam, lparam);
}

DWORD WINAPI ThreadMain(LPVOID) {
  g_view.animate = AnimationsOn();
  LoadMonoFace();

  // In the middle of the primary monitor's work area, where the app's
  // window opens (WindowService centres it there).
  HMONITOR monitor = ::MonitorFromPoint(POINT{0, 0}, MONITOR_DEFAULTTOPRIMARY);
  UINT dpi_x = 96, dpi_y = 96;
  if (SUCCEEDED(::GetDpiForMonitor(monitor, MDT_EFFECTIVE_DPI, &dpi_x, &dpi_y))) g_view.dpi = dpi_x;
  MONITORINFO info = {sizeof(info)};
  ::GetMonitorInfoW(monitor, &info);
  const RECT& work = info.rcWork;
  MakeFonts();

  WNDCLASSEXW wc = {sizeof(wc)};
  wc.lpfnWndProc = WndProc;
  wc.hInstance = ::GetModuleHandleW(nullptr);
  wc.hCursor = ::LoadCursorW(nullptr, IDC_APPSTARTING);
  wc.lpszClassName = L"ZestSSHStartingWindow";
  ::RegisterClassExW(&wc);

  const int w = S(kWidth);
  const int h = S(g_options.progress_bar ? kHeightWithBar : kHeight);
  const int x = work.left + ((work.right - work.left) - w) / 2;
  const int y = work.top + ((work.bottom - work.top) - h) / 2;
  HWND hwnd = ::CreateWindowExW(WS_EX_LAYERED | WS_EX_TOOLWINDOW, wc.lpszClassName,
                                g_options.title.c_str(), WS_POPUP, x, y, w, h, nullptr, nullptr, wc.hInstance,
                                nullptr);
  g_view.hwnd = hwnd;
  if (hwnd != nullptr) {
    SetAlpha(0);
    // Windows 11: round corners and a hairline of the app's border colour.
    const DWORD round = 2;  // DWMWCP_ROUND
    ::DwmSetWindowAttribute(hwnd, 33 /* DWMWA_WINDOW_CORNER_PREFERENCE */, &round, sizeof(round));
    const COLORREF border = kBorder;
    g_view.dwm_border =
        SUCCEEDED(::DwmSetWindowAttribute(hwnd, 34 /* DWMWA_BORDER_COLOR */, &border, sizeof(border)));
  }
  bool ending;
  {
    std::lock_guard<std::mutex> lock(shared().mutex);
    shared().hwnd = hwnd;
    ending = shared().ending;
  }
  ::SetEvent(shared().ready);
  if (hwnd == nullptr) return 0;
  if (ending) {
    ::DestroyWindow(hwnd);
  } else {
    ::SetTimer(hwnd, kShowTimer, static_cast<UINT>(std::max(1, g_options.delay_ms)), nullptr);
  }

  MSG msg;
  while (::GetMessageW(&msg, nullptr, 0, 0) > 0) {
    ::TranslateMessage(&msg);
    ::DispatchMessageW(&msg);
  }
  if (g_view.font_memory != nullptr) ::RemoveFontMemResourceEx(g_view.font_memory);
  return 0;
}

}  // namespace

void Start(const Options& options) {
  Shared& s = shared();
  {
    std::lock_guard<std::mutex> lock(s.mutex);
    if (s.started) return;
    s.started = true;
    s.lines.push_back(Line{options.command, LineState::kRunning});
  }
  g_options = options;
  s.ready = ::CreateEventW(nullptr, TRUE, FALSE, nullptr);
  s.thread = ::CreateThread(nullptr, 0, ThreadMain, nullptr, 0, nullptr);
  if (s.thread != nullptr && s.ready != nullptr) {
    // The window exists before this returns (a few milliseconds), so a Step
    // straight after finds it.
    ::WaitForSingleObject(s.ready, 1000);
  }
}

void Step(const std::wstring& text) {
  {
    std::lock_guard<std::mutex> lock(shared().mutex);
    auto& lines = shared().lines;
    if (!shared().started || shared().ending || lines.empty()) return;
    if (lines.back().state == LineState::kFailed) return;
    lines.back().state = LineState::kDone;
    lines.push_back(Line{text, LineState::kRunning});
  }
  Notify();
}

void Fail(const std::wstring& text) {
  {
    std::lock_guard<std::mutex> lock(shared().mutex);
    auto& lines = shared().lines;
    if (!shared().started || shared().ending || lines.empty()) return;
    lines.back().state = LineState::kStopped;
    lines.push_back(Line{text, LineState::kFailed});
  }
  Notify();
}

void Progress(double fraction) {
  {
    std::lock_guard<std::mutex> lock(shared().mutex);
    shared().progress = std::clamp(fraction, 0.0, 1.0);
  }
  Notify();
}

void End() {
  {
    std::lock_guard<std::mutex> lock(shared().mutex);
    if (!shared().started || shared().ending) return;
    shared().ending = true;
    auto& lines = shared().lines;
    if (lines.size() > 1 && lines.back().state == LineState::kRunning) lines.back().state = LineState::kDone;
  }
  Notify();
}

void WaitUntilGone() {
  HANDLE thread = shared().thread;
  if (thread != nullptr) ::WaitForSingleObject(thread, INFINITE);
}

}  // namespace starting_window
