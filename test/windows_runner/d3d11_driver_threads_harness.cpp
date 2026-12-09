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

#include "d3d11_driver_threads.h"

namespace {

int g_failures = 0;

void Check(bool ok, const char* what) {
  std::printf("%s: %s\n", ok ? "ok" : "FAILED", what);
  if (!ok) ++g_failures;
}

constexpr long long kNoThreads = D3D11_CREATE_DEVICE_PREVENT_INTERNAL_THREADING_OPTIMIZATIONS;

}  // namespace

int main() {
  using d3d11_driver_threads::Cards;
  using d3d11_driver_threads::FlagsFor;

  Check(FlagsFor(0x20, 0x1002, Cards::amd) == (0x20 | kNoThreads), "an AMD card: the flag added, the rest kept");
  Check(FlagsFor(0x20, 0x10de, Cards::amd) == 0x20, "an NVIDIA card: as asked");
  Check(FlagsFor(0x20, 0x8086, Cards::amd) == 0x20, "an Intel card: as asked");
  Check(FlagsFor(0, 0, Cards::amd) == 0, "a card not told (WARP): as asked");
  Check(FlagsFor(0, 0x10de, Cards::all) == kNoThreads, "Cards::all: every card");

  Check(!d3d11_driver_threads::Install(L"not_loaded_engine.dll", Cards::all), "a module not loaded: not installed");

  HMODULE engine = ::LoadLibraryW(L"engine.dll");
  Check(engine != nullptr, "the stand-in engine loads");
  if (engine == nullptr) return 1;
  using MakeDevice = long long (*)(int);
  using Find = void* (*)(const char*);
  auto make = reinterpret_cast<MakeDevice>(::GetProcAddress(engine, "MakeDevice"));
  auto find = reinterpret_cast<Find>(::GetProcAddress(engine, "Find"));
  Check(make != nullptr && find != nullptr, "the stand-in engine's functions");
  if (make == nullptr || find == nullptr) return 1;

  const long long before = make(D3D_DRIVER_TYPE_WARP);
  Check(before >= 0 && (before & kNoThreads) == 0, "before: a WARP device as asked");

  Check(d3d11_driver_threads::Install(L"engine.dll", Cards::amd), "installed in the engine");
  const long long warp_amd_only = make(D3D_DRIVER_TYPE_WARP);
  Check(warp_amd_only >= 0 && (warp_amd_only & kNoThreads) == 0, "Cards::amd: a WARP device as asked");
  const long long hardware = make(D3D_DRIVER_TYPE_HARDWARE);
  std::printf("note: the hardware device's flags here: %lld\n", hardware);
  Check(hardware == -1 || (hardware & kNoThreads) == 0, "Cards::amd: a hardware device on a card not AMD's as asked");
  Check(d3d11_driver_threads::DevicesMade() >= 1 && d3d11_driver_threads::DevicesChanged() == 0,
        "Cards::amd: devices made through the wrapper, none changed");

  Check(d3d11_driver_threads::Install(L"engine.dll", Cards::all), "installed again, every card");
  const long long warp_all = make(D3D_DRIVER_TYPE_WARP);
  Check(warp_all >= 0 && (warp_all & kNoThreads) != 0, "Cards::all: the WARP device made without driver threads");
  Check(d3d11_driver_threads::DevicesChanged() == 1, "Cards::all: one device changed");

  HMODULE kernel = ::GetModuleHandleW(L"kernel32.dll");
  Check(find("GetTickCount") == reinterpret_cast<void*>(::GetProcAddress(kernel, "GetTickCount")),
        "any other name: what kernel32 has");
  Check(find("NoSuchFunctionAnywhere") == nullptr, "a name not there: none");

  std::printf("%s\n", g_failures == 0 ? "all held" : "FAILURES");
  return g_failures == 0 ? 0 : 1;
}
