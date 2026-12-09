#ifndef RUNNER_D3D11_DRIVER_THREADS_H_
#define RUNNER_D3D11_DRIVER_THREADS_H_

// Direct3D 11 devices the Flutter engine makes (ANGLE, in flutter_windows.dll)
// on an AMD graphics card are made with
// D3D11_CREATE_DEVICE_PREVENT_INTERNAL_THREADING_OPTIMIZATIONS: the driver
// then does its work on the thread that calls it and starts no worker threads
// of its own.
//
// Why: AMD's Direct3D 11 driver (amdxx64.dll) crashed on one of its own
// worker threads, a call to address 0 at amdxx64+0x124815, while Flutter's
// raster thread waited inside the driver for that worker (a remote screen
// open, the window being resized). Two dumps, 5.0.0 and 5.1.0, driver
// 32.0.32015.14001, the newest for that PC. Nothing the app or the engine did
// was wrong; without the driver's worker threads that code is not run.
//
// ANGLE loads d3d11.dll itself and finds D3D11CreateDevice with
// GetProcAddress, so the engine's import of GetProcAddress is pointed at a
// lookup that hands back a wrapper for that one name and every other name as
// it is. Every engine in the process (each window of the app's own) uses the
// one flutter_windows.dll, so one call covers them all.
namespace d3d11_driver_threads {

enum class Cards {
  // Only a device on an AMD card (PCI vendor 0x1002) is changed: the app.
  amd,
  // Every device: the runner's test, which has no AMD card.
  all,
};

// Points [module]'s import of GetProcAddress (from kernel32.dll) at the
// lookup above. Before the engine makes its first device. False where the
// module is not loaded or has no such import; nothing is changed then.
bool Install(const wchar_t* module, Cards cards);

// The creation flags a device on a card of [vendor_id] is made with, given
// the [flags] asked for.
unsigned FlagsFor(unsigned flags, unsigned vendor_id, Cards cards);

// How many devices were made through the wrapper, and of them how many with
// the flag added.
int DevicesMade();
int DevicesChanged();

}  // namespace d3d11_driver_threads

#endif  // RUNNER_D3D11_DRIVER_THREADS_H_
