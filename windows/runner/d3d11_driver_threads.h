#ifndef RUNNER_D3D11_DRIVER_THREADS_H_
#define RUNNER_D3D11_DRIVER_THREADS_H_

#include <string>
#include <vector>

// Direct3D 11 devices the Flutter engine makes (ANGLE, in flutter_windows.dll)
// on AMD and Intel graphics cards are made with
// D3D11_CREATE_DEVICE_PREVENT_INTERNAL_THREADING_OPTIMIZATIONS: the driver
// then does its work on the thread that calls it instead of crashing on
// internal driver worker threads (seen on AMD amdxx64.dll and Intel Xe
// igd10umt64xe.DLL while Flutter's GPU threads wait in ANGLE's
// rx::Renderer11::finish).
//
// In opt-in software mode (Mode::software, enabled by the local
// software-graphics marker file or --software-graphics, and recovered without
// opening Settings via --hardware-graphics), the wrapper instead rewrites
// D3D11CreateDevice calls to D3D_DRIVER_TYPE_WARP with a null adapter so
// ANGLE uses Windows' software rasterizer (Microsoft Basic Render Driver)
// instead of the GPU vendor's user-mode D3D11 driver.
//
// ANGLE loads d3d11.dll itself and finds D3D11CreateDevice with
// GetProcAddress, so the engine's import of GetProcAddress is pointed at a
// lookup that hands back a wrapper for that one name and every other name as
// it is. Every engine in the process (each window of the app's own) uses the
// one flutter_windows.dll, so one call covers them all.
namespace d3d11_driver_threads {

enum class Cards {
  // Devices on AMD (PCI vendor 0x1002) and Intel (PCI vendor 0x8086) cards are
  // changed: the app. NVIDIA and other cards stay as asked.
  amdAndIntel,
  // Every device: the runner's test, which has no AMD or Intel card.
  all,
};

enum class Mode {
  // Normal hardware rendering (with the driver-threads flag on AMD/Intel cards).
  hardware,
  // Opt-in software rendering via Direct3D 11 WARP (Microsoft Basic Render Driver).
  software,
};

// Properties queried directly from the last ID3D11Device that D3D11CreateDevice
// actually returned with SUCCEEDED(hr).
struct LastDevice {
  unsigned vendor_id = 0;
  unsigned creation_flags = 0;
  int driver_type = 0;
  std::string adapter_name;
};

// Marker file name inside %LOCALAPPDATA%\com.affluentlabs.zestssh\.
constexpr wchar_t kSoftwareGraphicsMarker[] = L"software-graphics";

// Resolves the startup graphics mode before the first Flutter engine starts.
// --hardware-graphics removes [marker_path] if present and returns Mode::hardware
// (recovery without opening Settings). --software-graphics returns Mode::software
// for this run without creating the marker. Otherwise the presence of
// [marker_path] selects Mode::software. Pass nullptr for [marker_path] to use
// %LOCALAPPDATA%\com.affluentlabs.zestssh\software-graphics.
Mode ResolveStartupMode(const std::vector<std::string>& args,
                        const wchar_t* marker_path = nullptr);

// Points [module]'s import of GetProcAddress (from kernel32.dll) at the
// lookup above. Before the engine makes its first device. False where the
// module is not loaded or has no such import; nothing is changed then.
bool Install(const wchar_t* module, Cards cards, Mode mode = Mode::hardware);

// The creation flags a device on a card of [vendor_id] is made with, given
// the [flags] asked for.
unsigned FlagsFor(unsigned flags, unsigned vendor_id, Cards cards);

// The mode currently active in the wrapper.
Mode ActiveMode();

// Counts of devices that actually succeeded (SUCCEEDED(hr) with non-null device)
// through the wrapper: total, with the AMD driver-threads flag added, and
// rewritten to WARP software rendering.
int DevicesMade();
int DevicesChanged();
int SoftwareDevicesMade();

// Actual adapter vendor, creation flags (from ID3D11Device::GetCreationFlags),
// driver type, and adapter name of the last succeeded device.
LastDevice LastCreatedDevice();

// Single-line local diagnostic summary of the active mode and actual created
// device (safe for the local app log; holds no personal data).
std::string SummaryLine();

// Resets recorded counters and last-device details (for runner tests).
void ResetStatsForTest();

}  // namespace d3d11_driver_threads

#endif  // RUNNER_D3D11_DRIVER_THREADS_H_
