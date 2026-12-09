// zestssh_updating.exe: the small window that stays on screen while an
// update installs after "Update and restart" (lib/services/app_updater.dart,
// startUpdateWindow). The app copies this program out of the install folder
// (the setup replaces that folder) and starts it once the setup is
// installing, then quits. It shows the same window as the app's start
// (windows/runner/starting_window.h): the install's steps, a bar filled from
// the setup's log, and it goes once the new version is on screen.
//
//   zestssh_updating.exe --setup-pid <pid> --log <setup log> --files <count>
//       --corner "5.0.0 → 5.0.1" --checked <text> --installing <text>
//       --opening <text> --failed <text>
//   zestssh_updating.exe --demo         (the window alone, with made-up timing)
//   zestssh_updating.exe --demo-start   (the app's start, likewise)
//
// Every text comes from the app, in the person's language. It never changes
// anything: it reads the setup's log and watches for windows, nothing more.

#include <windows.h>

#include <shellapi.h>

#include <algorithm>
#include <fstream>
#include <string>

#include "../runner/starting_window.h"

namespace {

struct Args {
  DWORD setup_pid = 0;
  std::wstring log;
  int files = 0;
  std::wstring corner;
  std::wstring checked = L"Downloaded and checked";
  std::wstring installing = L"Installing";
  std::wstring opening = L"Opening ZestSSH";
  std::wstring failed = L"The update did not install";
  bool demo = false;
  bool demo_start = false;
};

Args ReadArgs() {
  Args args;
  int count = 0;
  LPWSTR* argv = ::CommandLineToArgvW(::GetCommandLineW(), &count);
  if (argv == nullptr) return args;
  for (int i = 1; i < count; ++i) {
    const std::wstring key = argv[i];
    const bool has_value = i + 1 < count;
    auto value = [&]() { return std::wstring(argv[++i]); };
    if (key == L"--demo") {
      args.demo = true;
    } else if (key == L"--demo-start") {
      args.demo_start = true;
    } else if (!has_value) {
      break;
    } else if (key == L"--setup-pid") {
      args.setup_pid = static_cast<DWORD>(_wtoi(value().c_str()));
    } else if (key == L"--log") {
      args.log = value();
    } else if (key == L"--files") {
      args.files = _wtoi(value().c_str());
    } else if (key == L"--corner") {
      args.corner = value();
    } else if (key == L"--checked") {
      args.checked = value();
    } else if (key == L"--installing") {
      args.installing = value();
    } else if (key == L"--opening") {
      args.opening = value();
    } else if (key == L"--failed") {
      args.failed = value();
    } else {
      ++i;  // an argument this version does not know, and its value
    }
  }
  ::LocalFree(argv);
  return args;
}

// How many files the setup has written so far: Inno Setup logs a
// "Dest filename:" line for each. The log is read as it grows, shared.
int FilesWritten(const std::wstring& log) {
  if (log.empty()) return 0;
  HANDLE file = ::CreateFileW(log.c_str(), GENERIC_READ, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
                              nullptr, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, nullptr);
  if (file == INVALID_HANDLE_VALUE) return 0;
  std::string text;
  char buffer[64 * 1024];
  DWORD read = 0;
  while (::ReadFile(file, buffer, sizeof(buffer), &read, nullptr) && read > 0) {
    text.append(buffer, read);
    if (text.size() > 64 * 1024 * 1024) break;
  }
  ::CloseHandle(file);
  int count = 0;
  for (size_t at = text.find("Dest filename:"); at != std::string::npos; at = text.find("Dest filename:", at + 1)) {
    ++count;
  }
  return count;
}

// The new version on screen: its starting window, or its main window.
BOOL CALLBACK FindNewApp(HWND hwnd, LPARAM found) {
  if (!::IsWindowVisible(hwnd)) return TRUE;
  DWORD pid = 0;
  ::GetWindowThreadProcessId(hwnd, &pid);
  if (pid == ::GetCurrentProcessId()) return TRUE;
  wchar_t name[64] = {};
  ::GetClassNameW(hwnd, name, 64);
  if (wcscmp(name, L"ZestSSHStartingWindow") == 0 || ::GetPropW(hwnd, L"ZestSSH.MainWindow") != nullptr) {
    *reinterpret_cast<bool*>(found) = true;
    return FALSE;
  }
  return TRUE;
}

bool NewAppOnScreen() {
  bool found = false;
  ::EnumWindows(FindNewApp, reinterpret_cast<LPARAM>(&found));
  return found;
}

// The app's start, as windows/runner/main.cpp opens it, with made-up steps.
int RunStartDemo() {
  starting_window::Options options;
  options.corner = L"5.0.1";
  options.delay_ms = 400;
  starting_window::Start(options);
  ::Sleep(900);
  starting_window::Step(L"Reading your settings");
  ::Sleep(700);
  starting_window::Step(L"Opening your data");
  ::Sleep(1600);
  starting_window::End();
  starting_window::WaitUntilGone();
  return 0;
}

int RunDemo(const Args& args) {
  starting_window::Options options;
  options.corner = args.corner.empty() ? L"5.0.0 \x2192 5.0.1" : args.corner;
  options.command = L"zestssh update";
  options.delay_ms = 0;
  options.progress_bar = true;
  starting_window::Start(options);
  ::Sleep(700);
  starting_window::Step(args.checked);
  ::Sleep(500);
  starting_window::Step(args.installing);
  for (int i = 0; i <= 40; ++i) {
    starting_window::Progress(i / 40.0);
    ::Sleep(90);
  }
  starting_window::Step(args.opening);
  ::Sleep(1400);
  starting_window::End();
  starting_window::WaitUntilGone();
  return 0;
}

}  // namespace

int APIENTRY wWinMain(_In_ HINSTANCE, _In_opt_ HINSTANCE, _In_ wchar_t*, _In_ int) {
  const Args args = ReadArgs();
  if (args.demo) return RunDemo(args);
  if (args.demo_start) return RunStartDemo();
  if (args.setup_pid == 0) return 1;

  HANDLE setup = ::OpenProcess(SYNCHRONIZE | PROCESS_QUERY_LIMITED_INFORMATION, FALSE, args.setup_pid);
  if (setup == nullptr) return 1;  // already over, or not ours to watch: nothing to show

  starting_window::Options options;
  options.corner = args.corner;
  options.command = L"zestssh update";
  options.delay_ms = 0;
  options.progress_bar = true;
  starting_window::Start(options);
  starting_window::Step(args.checked);
  starting_window::Step(args.installing);

  // Until the setup ends: the bar follows the files written. Never quite
  // full before it ends (the setup's last steps are not files).
  while (::WaitForSingleObject(setup, 150) == WAIT_TIMEOUT) {
    if (args.files > 0) {
      starting_window::Progress(std::min(0.95, FilesWritten(args.log) / static_cast<double>(args.files)));
    }
  }
  DWORD code = 1;
  ::GetExitCodeProcess(setup, &code);
  ::CloseHandle(setup);

  if (code != 0) {
    // Said, then gone: the app opens again where it can, and its update
    // notice has the details (lib/services/app_updater.dart reads the log).
    starting_window::Fail(args.failed);
    ::Sleep(3000);
    starting_window::End();
    starting_window::WaitUntilGone();
    return 0;
  }

  starting_window::Progress(1);
  starting_window::Step(args.opening);
  // The setup opens the new version as it ends; this window goes once it is
  // on screen (its own starting window takes over in the same place), or
  // after 20 seconds whatever happens.
  const ULONGLONG until = ::GetTickCount64() + 20000;
  while (::GetTickCount64() < until && !NewAppOnScreen()) ::Sleep(100);
  starting_window::End();
  starting_window::WaitUntilGone();
  return 0;
}
