#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>

#include <string>

#include "crash_report.h"
#include "d3d11_driver_threads.h"
#include "flutter_window.h"
#include "single_instance.h"
#include "starting_window.h"
#include "utils.h"

// Forcing the discrete GPU fixes a cross-adapter black screen on some
// hybrid-GPU PCs (the app's Direct3D device lands on the wrong adapter and a
// resize rebuilds the swapchain across GPUs, which ANGLE cannot survive). But
// it also spins up the power-hungry dGPU on every laptop and writes a system
// setting, so it is a poor default and is gated OFF here. Set this to 1 (later,
// a hidden / opt-in Setting) to re-enable both the driver exports and the
// per-app registry preference below.
#define ZEST_FORCE_HIGH_PERF_GPU 0

extern "C" {
__declspec(dllexport) DWORD NvOptimusEnablement = ZEST_FORCE_HIGH_PERF_GPU;
__declspec(dllexport) int AmdPowerXpressRequestHighPerformance =
    ZEST_FORCE_HIGH_PERF_GPU;
}

#if ZEST_FORCE_HIGH_PERF_GPU
// Belt-and-braces for the export above: some desktops (an enabled iGPU that
// drives no display, with the real monitor on the discrete card) ignore the
// driver export and only honour the per-app "High performance" choice in
// Windows' Graphics settings, which is just this registry value. Write it for
// our own exe if it is not already set, so the discrete GPU is chosen on the
// NEXT launch without the user touching Settings. HKCU, no admin needed, and
// we never overwrite a value the user set themselves.
static void EnsureHighPerformanceGpuPreference() {
  wchar_t exe_path[MAX_PATH];
  DWORD len = GetModuleFileNameW(nullptr, exe_path, MAX_PATH);
  if (len == 0 || len >= MAX_PATH) {
    return;
  }
  HKEY key;
  if (RegCreateKeyExW(HKEY_CURRENT_USER,
                      L"Software\\Microsoft\\DirectX\\UserGpuPreferences", 0,
                      nullptr, 0, KEY_READ | KEY_WRITE, nullptr, &key,
                      nullptr) != ERROR_SUCCESS) {
    return;
  }
  if (RegQueryValueExW(key, exe_path, nullptr, nullptr, nullptr, nullptr) !=
      ERROR_SUCCESS) {
    // GpuPreference=2 means "High performance" (the discrete GPU).
    const wchar_t* value = L"GpuPreference=2;";
    RegSetValueExW(key, exe_path, 0, REG_SZ,
                   reinterpret_cast<const BYTE*>(value),
                   static_cast<DWORD>((wcslen(value) + 1) * sizeof(wchar_t)));
  }
  RegCloseKey(key);
}
#endif  // ZEST_FORCE_HIGH_PERF_GPU

// The version the starting window shows at its top right: pubspec's, without
// the build number ("5.0.1").
static std::wstring VersionForStartingWindow() {
  std::string version = FLUTTER_VERSION;
  const size_t plus = version.find('+');
  if (plus != std::string::npos) version.resize(plus);
  return std::wstring(version.begin(), version.end());
}

// The folder zestssh.exe is in.
static std::wstring ExeFolder() {
  wchar_t path[MAX_PATH];
  const DWORD length = ::GetModuleFileNameW(nullptr, path, MAX_PATH);
  if (length == 0 || length >= MAX_PATH) return std::wstring();
  std::wstring folder(path, length);
  const size_t slash = folder.find_last_of(L"\\/");
  return slash == std::wstring::npos ? std::wstring() : folder.substr(0, slash);
}

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  // Local crash reports (crash_report.h), before anything else can crash.
  crash_report::Install();
#ifdef ZEST_CRASH_TEST_TRIGGER
  crash_report::CrashForTestIfAsked();
#endif

#if ZEST_FORCE_HIGH_PERF_GPU
  EnsureHighPerformanceGpuPreference();
#endif

  std::vector<std::string> command_line_arguments =
      GetCommandLineArguments();

  // Resolve opt-in Windows software graphics mode (or clear it via
  // --hardware-graphics) before single-instance handoff so external recovery
  // still clears the marker even if another instance is open.
  const auto graphics_mode =
      d3d11_driver_threads::ResolveStartupMode(command_line_arguments);

  // One ZestSSH per Windows session: a second start (a zestssh:// link
  // clicked in a browser, the Start menu again) hands its link to the one
  // running, which comes to the front, and ends here. Where the running one
  // does not answer within a few seconds, this one starts as before, its
  // link with it. A terminal command (zestssh admin ...) runs on its own.
  const bool on_its_own =
      single_instance::RunsOnItsOwn(command_line_arguments);
  if (!on_its_own && single_instance::AnotherIsRunning() &&
      single_instance::HandToRunningInstance(
          single_instance::LinkArgument(command_line_arguments))) {
    return EXIT_SUCCESS;
  }

  // ZestSSH's setup is replacing this folder's files right now (an update
  // that goes in as the app quits, and the app opened again a moment later):
  // this start would run a mix of the old version and the new, and hold
  // files the setup has yet to replace. It says so and ends at once; the
  // next start, a moment later, is the new version. Before anything of
  // Flutter is started, and after this session's mutex was claimed above
  // (single_instance::SetupIsInstalling).
  if (single_instance::SetupIsInstalling()) {
    if (on_its_own) {
      // A command from a terminal: said there, and the command fails.
      if (::AttachConsole(ATTACH_PARENT_PROCESS)) {
        const wchar_t text[] =
            L"ZestSSH is being updated. Run this again in a moment.\r\n";
        HANDLE console = ::CreateFileW(
            L"CONOUT$", GENERIC_WRITE, FILE_SHARE_READ | FILE_SHARE_WRITE,
            nullptr, OPEN_EXISTING, 0, nullptr);
        if (console != INVALID_HANDLE_VALUE) {
          DWORD written = 0;
          ::WriteConsoleW(console, text, static_cast<DWORD>(wcslen(text)),
                          &written, nullptr);
          ::CloseHandle(console);
        }
      }
      return EXIT_FAILURE;
    }
    single_instance::SayBeingUpdated();
    return EXIT_SUCCESS;
  }

  // Attach to console when present (e.g., 'flutter run') or create a
  // new console when running with a debugger.
  bool hasParentConsole = ::AttachConsole(ATTACH_PARENT_PROCESS);
  if (!hasParentConsole && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  // When running standalone (not via 'flutter run'), prevent the console
  // from intercepting Ctrl+C so it reaches the terminal emulator instead.
  // Skip this when attached to a parent console (flutter run) to keep the
  // debug connection alive.
  if (!hasParentConsole) {
    ::SetConsoleCtrlHandler(NULL, TRUE);
  }

  // The small window in the middle of the screen while the app starts
  // (starting_window.h): only where the start takes a moment, and never for
  // a command from a terminal. Before the engine loads, which is most of the
  // wait; Dart adds its steps (lib/services/starting_window.dart) and the
  // main window's showing ends it.
  if (!on_its_own) {
    starting_window::Options starting;
    starting.corner = VersionForStartingWindow();
    starting.mono_font_file =
        ExeFolder() + L"\\data\\flutter_assets\\assets\\fonts\\JetBrainsMono-Regular.ttf";
    starting_window::Start(starting);
  }

  // Initialize COM, so that it is available for use in the library and/or
  // plugins.
  ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

  flutter::DartProject project(L"data");
  // Skia, as up to Flutter 3.38: Impeller, on by default on Windows from
  // Flutter 3.50, crashed in its OpenGL (ANGLE, Direct3D 11) draw call while a
  // remote screen had a window of its own, a second engine in the process
  // (an access violation in rx::StateManager11::updateState). Every window of
  // the app's own (packages/desktop_multi_window) is set the same.
  project.set_impeller_switch(flutter::ImpellerSwitch::Disabled);
  // On AMD and Intel cards the engine's Direct3D 11 devices are made without
  // the driver's worker threads (d3d11_driver_threads.h), or in opt-in
  // software mode (WARP) when resolved above: before the first engine, so
  // every device is covered.
  d3d11_driver_threads::Install(L"flutter_windows.dll",
                                d3d11_driver_threads::Cards::amdAndIntel,
                                graphics_mode);

  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  FlutterWindow window(project);
  Win32Window::Point origin(10, 10);
  Win32Window::Size size(1280, 720);
  if (!window.Create(L"ZestSSH", origin, size)) {
    return EXIT_FAILURE;
  }
  window.SetQuitOnClose(true);
  // The engine and the plugins are loaded: the crash filter is ours again if
  // one of them set its own (which is then called after the report).
  crash_report::Reassert();

  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }

  // The app has closed: what it keeps was saved before it asked for this
  // (its closing steps, then destroyAppWindow, which takes the tray icon
  // away). The process ends here. Tearing the Flutter engine down instead
  // waits for every Dart isolate to stop, the database's and the sessions'
  // among them, and a native thread that calls into one of them meanwhile
  // makes the Dart VM abort: every close of 3.2.6 left a crash report
  // (0xc0000409, FAST_FAIL_FATAL_APP_EXIT in dart::Assert::Fail under
  // DLRT_GetFfiCallbackMetadata, 28 October 2026), where 3.2.5 had crashed
  // a step earlier. Nothing is left to do that the end of the process does
  // not do.
  ::TerminateProcess(::GetCurrentProcess(), EXIT_SUCCESS);

  ::CoUninitialize();
  return EXIT_SUCCESS;
}
