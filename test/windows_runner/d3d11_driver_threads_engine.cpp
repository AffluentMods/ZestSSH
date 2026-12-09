// A stand-in for flutter_windows.dll in d3d11_driver_threads_harness.cpp: as
// ANGLE does, it loads d3d11.dll itself and finds D3D11CreateDevice with
// GetProcAddress (its own import from kernel32.dll).

#include <windows.h>
#include <d3d11.h>

// The creation flags of a device made as ANGLE makes one (no adapter, the
// [type] given, no flags asked), or -1 where none was made.
extern "C" __declspec(dllexport) long long MakeDevice(int type) {
  HMODULE d3d11 = ::LoadLibraryW(L"d3d11.dll");
  if (d3d11 == nullptr) return -1;
  using CreateDevice = HRESULT(WINAPI*)(IDXGIAdapter*, D3D_DRIVER_TYPE, HMODULE, UINT,
                                        const D3D_FEATURE_LEVEL*, UINT, UINT, ID3D11Device**,
                                        D3D_FEATURE_LEVEL*, ID3D11DeviceContext**);
  auto create = reinterpret_cast<CreateDevice>(::GetProcAddress(d3d11, "D3D11CreateDevice"));
  if (create == nullptr) return -1;
  ID3D11Device* device = nullptr;
  ID3D11DeviceContext* context = nullptr;
  const HRESULT made = create(nullptr, static_cast<D3D_DRIVER_TYPE>(type), nullptr, 0, nullptr, 0,
                              D3D11_SDK_VERSION, &device, nullptr, &context);
  if (FAILED(made) || device == nullptr) return -1;
  const long long flags = device->GetCreationFlags();
  context->Release();
  device->Release();
  return flags;
}

// What GetProcAddress gives this module for [name] in kernel32.dll.
extern "C" __declspec(dllexport) void* Find(const char* name) {
  return reinterpret_cast<void*>(::GetProcAddress(::GetModuleHandleW(L"kernel32.dll"), name));
}
