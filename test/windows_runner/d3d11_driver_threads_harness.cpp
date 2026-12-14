// The Windows runner's d3d11_driver_threads.cpp, built on its own beside a
// stand-in engine (d3d11_driver_threads_engine.cpp, built as engine.dll), and
// driven by test/windows_runner/d3d11_driver_threads_runner_test.dart.
//
//   harness.exe            runs the checks; exit code 0 where all hold
//
// The devices are WARP (Direct3D's software device: every PC has it), and one
// hardware device where the PC has a card: neither is AMD's on the test PC,
// so Cards::all stands in for an AMD card.

#include <windows.h>
#include <d3d11.h>

#include <cstdio>
#include <string>
#include <vector>

#include "d3d11_driver_threads.h"

namespace {

int g_failures = 0;

void Check(bool ok, const char* what) {
  std::printf("%s: %s\n", ok ? "ok" : "FAILED", what);
  if (!ok) ++g_failures;
}

constexpr long long kNoThreads = D3D11_CREATE_DEVICE_PREVENT_INTERNAL_THREADING_OPTIMIZATIONS;
constexpr unsigned kMicrosoftVendor = 0x1414;

bool WriteMarker(const wchar_t* path) {
  HANDLE f = ::CreateFileW(path, GENERIC_WRITE, 0, nullptr, CREATE_ALWAYS,
                           FILE_ATTRIBUTE_NORMAL, nullptr);
  if (f == INVALID_HANDLE_VALUE) return false;
  ::CloseHandle(f);
  return true;
}

bool MarkerExists(const wchar_t* path) {
  const DWORD attrs = ::GetFileAttributesW(path);
  return attrs != INVALID_FILE_ATTRIBUTES && (attrs & FILE_ATTRIBUTE_DIRECTORY) == 0;
}

}  // namespace

int main() {
  using d3d11_driver_threads::Cards;
  using d3d11_driver_threads::FlagsFor;
  using d3d11_driver_threads::Mode;
  using d3d11_driver_threads::ResolveStartupMode;

  Check(FlagsFor(0x20, 0x1002, Cards::amdAndIntel) == (0x20 | kNoThreads), "an AMD card: the flag added, the rest kept");
  Check(FlagsFor(0x20, 0x8086, Cards::amdAndIntel) == (0x20 | kNoThreads), "an Intel card: the flag added, the rest kept");
  Check(FlagsFor(0x20, 0x10de, Cards::amdAndIntel) == 0x20, "an NVIDIA card: as asked");
  Check(FlagsFor(0, 0, Cards::amdAndIntel) == 0, "a card not told (WARP): as asked");
  Check(FlagsFor(0, 0x10de, Cards::all) == kNoThreads, "Cards::all: every card");

  // Startup mode resolution and external recovery (--hardware-graphics deletes marker).
  wchar_t temp_dir[MAX_PATH];
  const DWORD tlen = ::GetTempPathW(MAX_PATH, temp_dir);
  Check(tlen > 0 && tlen < MAX_PATH, "temp path available");
  const std::wstring marker = std::wstring(temp_dir) + L"zest_sw_graphics_test.marker";
  ::DeleteFileW(marker.c_str());

  Check(ResolveStartupMode({}, marker.c_str()) == Mode::hardware, "startup mode: default is hardware");
  Check(ResolveStartupMode({"--software-graphics"}, marker.c_str()) == Mode::software &&
            !MarkerExists(marker.c_str()),
        "startup mode: --software-graphics enables WARP without writing marker");
  Check(WriteMarker(marker.c_str()) && ResolveStartupMode({}, marker.c_str()) == Mode::software,
        "startup mode: marker file selects software");
  Check(ResolveStartupMode({"--hardware-graphics"}, marker.c_str()) == Mode::hardware &&
            !MarkerExists(marker.c_str()),
        "startup mode: --hardware-graphics forces hardware and removes marker");

  Check(!d3d11_driver_threads::Install(L"not_loaded_engine.dll", Cards::all), "a module not loaded: not installed");

  HMODULE engine = ::LoadLibraryW(L"engine.dll");
  Check(engine != nullptr, "the stand-in engine loads");
  if (engine == nullptr) return 1;
  using MakeDevice = long long (*)(int);
  using MakeDeviceExplicit = long long (*)(unsigned*);
  using MakeFailing = int (*)();
  using Find = void* (*)(const char*);
  auto make = reinterpret_cast<MakeDevice>(::GetProcAddress(engine, "MakeDevice"));
  auto make_explicit =
      reinterpret_cast<MakeDeviceExplicit>(::GetProcAddress(engine, "MakeDeviceExplicitAdapter"));
  auto make_failing = reinterpret_cast<MakeFailing>(::GetProcAddress(engine, "MakeFailingDevice"));
  auto find = reinterpret_cast<Find>(::GetProcAddress(engine, "Find"));
  Check(make != nullptr && make_explicit != nullptr && make_failing != nullptr && find != nullptr,
        "the stand-in engine's functions");
  if (make == nullptr || make_explicit == nullptr || make_failing == nullptr || find == nullptr) return 1;

  const long long before = make(D3D_DRIVER_TYPE_WARP);
  Check(before >= 0 && (before & kNoThreads) == 0, "before: a WARP device as asked");

  d3d11_driver_threads::ResetStatsForTest();
  Check(d3d11_driver_threads::Install(L"engine.dll", Cards::amdAndIntel, Mode::hardware), "installed in the engine");
  const long long warp_amd_only = make(D3D_DRIVER_TYPE_WARP);
  Check(warp_amd_only >= 0 && (warp_amd_only & kNoThreads) == 0, "Cards::amdAndIntel: a WARP device as asked");
  const int count_before_fail = d3d11_driver_threads::DevicesMade();
  Check(make_failing() == 0 && d3d11_driver_threads::DevicesMade() == count_before_fail,
        "failed device creation is not counted");
  const long long hardware = make(D3D_DRIVER_TYPE_HARDWARE);
  std::printf("note: the hardware device's flags here: %lld\n", hardware);
  Check(hardware == -1 || (hardware & kNoThreads) == 0, "Cards::amdAndIntel: a hardware device on an NVIDIA card as asked");
  Check(d3d11_driver_threads::DevicesMade() >= 1 && d3d11_driver_threads::DevicesChanged() == 0,
        "Cards::amdAndIntel: devices made through the wrapper, none changed");

  // Cards::all in hardware mode: verify actual GetCreationFlags() and summary line on succeeded WARP device.
  d3d11_driver_threads::ResetStatsForTest();
  Check(d3d11_driver_threads::Install(L"engine.dll", Cards::all, Mode::hardware), "installed again, every card");
  const long long warp_all = make(D3D_DRIVER_TYPE_WARP);
  Check(warp_all >= 0 && (warp_all & kNoThreads) != 0, "Cards::all: the WARP device made without driver threads");
  Check(d3d11_driver_threads::DevicesChanged() == 1, "Cards::all: one device changed");
  const auto last_all = d3d11_driver_threads::LastCreatedDevice();
  const std::string line_all = d3d11_driver_threads::SummaryLine();
  std::printf("note: summary(all): %s\n", line_all.c_str());
  Check(last_all.vendor_id == kMicrosoftVendor && (last_all.creation_flags & kNoThreads) != 0 &&
            line_all.find("vendor=0x1414") != std::string::npos &&
            line_all.find("flags=0x8") != std::string::npos,
        "diagnostics record actual vendor and GetCreationFlags() on succeeded WARP device");

  // Software mode (WARP fallback): rewrites explicit hardware adapter calls to D3D_DRIVER_TYPE_WARP with null adapter.
  d3d11_driver_threads::ResetStatsForTest();
  Check(d3d11_driver_threads::Install(L"engine.dll", Cards::amdAndIntel, Mode::software),
        "installed in software (WARP) mode");
  unsigned explicit_vendor = 0;
  const long long sw_flags = make_explicit(&explicit_vendor);
  const auto last_sw = d3d11_driver_threads::LastCreatedDevice();
  const std::string line_sw = d3d11_driver_threads::SummaryLine();
  std::printf("note: summary(software): %s\n", line_sw.c_str());
  Check(sw_flags >= 0 && explicit_vendor == kMicrosoftVendor &&
            last_sw.vendor_id == kMicrosoftVendor &&
            last_sw.driver_type == D3D_DRIVER_TYPE_WARP &&
            d3d11_driver_threads::SoftwareDevicesMade() == 1 &&
            line_sw.find("mode=software") != std::string::npos &&
            line_sw.find("driver=warp") != std::string::npos &&
            line_sw.find("vendor=0x1414") != std::string::npos,
        "Mode::software rewrites explicit adapter to D3D_DRIVER_TYPE_WARP with null adapter");

  // Switching back to hardware mode restores normal hardware creation.
  d3d11_driver_threads::ResetStatsForTest();
  Check(d3d11_driver_threads::Install(L"engine.dll", Cards::amdAndIntel, Mode::hardware),
        "switched back to hardware mode");
  unsigned hw_vendor = 0;
  const long long hw_flags = make_explicit(&hw_vendor);
  const auto last_hw = d3d11_driver_threads::LastCreatedDevice();
  std::printf("note: summary(hardware-restored): %s\n", d3d11_driver_threads::SummaryLine().c_str());
  Check(hw_flags >= 0 && d3d11_driver_threads::SoftwareDevicesMade() == 0 &&
            last_hw.driver_type != D3D_DRIVER_TYPE_WARP,
        "switching back to Mode::hardware restores non-WARP device creation");

  HMODULE kernel = ::GetModuleHandleW(L"kernel32.dll");
  Check(find("GetTickCount") == reinterpret_cast<void*>(::GetProcAddress(kernel, "GetTickCount")),
        "any other name: what kernel32 has");
  Check(find("NoSuchFunctionAnywhere") == nullptr, "a name not there: none");

  std::printf("%s\n", g_failures == 0 ? "all held" : "FAILURES");
  return g_failures == 0 ? 0 : 1;
}
