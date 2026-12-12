// A stand-in for flutter_windows.dll in d3d11_driver_threads_harness.cpp: as
// ANGLE does, it loads d3d11.dll itself and finds D3D11CreateDevice with
// GetProcAddress (its own import from kernel32.dll).

#include <windows.h>
#include <d3d11.h>
#include <dxgi.h>

#pragma comment(lib, "dxgi.lib")

namespace {

using CreateDevice = HRESULT(WINAPI*)(IDXGIAdapter*, D3D_DRIVER_TYPE, HMODULE, UINT,
                                      const D3D_FEATURE_LEVEL*, UINT, UINT, ID3D11Device**,
                                      D3D_FEATURE_LEVEL*, ID3D11DeviceContext**);

CreateDevice ResolveCreateDevice() {
  HMODULE d3d11 = ::LoadLibraryW(L"d3d11.dll");
  if (d3d11 == nullptr) return nullptr;
  return reinterpret_cast<CreateDevice>(::GetProcAddress(d3d11, "D3D11CreateDevice"));
}

}  // namespace

// The creation flags of a device made as ANGLE makes one (no adapter, the
// [type] given, no flags asked), or -1 where none was made.
extern "C" __declspec(dllexport) long long MakeDevice(int type) {
  auto create = ResolveCreateDevice();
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

// Makes a device passing adapter 0 explicitly with D3D_DRIVER_TYPE_UNKNOWN, as
// ANGLE does when targeting a specific DXGI adapter, and writes the created
// device's actual DXGI vendor ID into [out_vendor]. Returns creation flags or -1.
extern "C" __declspec(dllexport) long long MakeDeviceExplicitAdapter(unsigned* out_vendor) {
  if (out_vendor != nullptr) *out_vendor = 0;
  auto create = ResolveCreateDevice();
  if (create == nullptr) return -1;
  IDXGIFactory1* factory = nullptr;
  if (FAILED(::CreateDXGIFactory1(__uuidof(IDXGIFactory1), reinterpret_cast<void**>(&factory))) ||
      factory == nullptr) {
    return -1;
  }
  IDXGIAdapter1* adapter = nullptr;
  if (FAILED(factory->EnumAdapters1(0, &adapter)) || adapter == nullptr) {
    factory->Release();
    return -1;
  }
  ID3D11Device* device = nullptr;
  ID3D11DeviceContext* context = nullptr;
  const HRESULT made = create(adapter, D3D_DRIVER_TYPE_UNKNOWN, nullptr, 0, nullptr, 0,
                              D3D11_SDK_VERSION, &device, nullptr, &context);
  adapter->Release();
  factory->Release();
  if (FAILED(made) || device == nullptr) return -1;
  if (out_vendor != nullptr) {
    IDXGIDevice* dxgi = nullptr;
    if (SUCCEEDED(device->QueryInterface(__uuidof(IDXGIDevice),
                                         reinterpret_cast<void**>(&dxgi))) &&
        dxgi != nullptr) {
      IDXGIAdapter* actual = nullptr;
      if (SUCCEEDED(dxgi->GetAdapter(&actual)) && actual != nullptr) {
        DXGI_ADAPTER_DESC desc = {};
        if (SUCCEEDED(actual->GetDesc(&desc))) *out_vendor = desc.VendorId;
        actual->Release();
      }
      dxgi->Release();
    }
  }
  const long long flags = device->GetCreationFlags();
  context->Release();
  device->Release();
  return flags;
}

// Calls D3D11CreateDevice with invalid parameters (D3D_DRIVER_TYPE_SOFTWARE and
// a null software rasterizer DLL) so D3D11 fails with E_INVALIDARG.
extern "C" __declspec(dllexport) int MakeFailingDevice() {
  auto create = ResolveCreateDevice();
  if (create == nullptr) return -1;
  ID3D11Device* device = nullptr;
  ID3D11DeviceContext* context = nullptr;
  const HRESULT hr = create(nullptr, D3D_DRIVER_TYPE_SOFTWARE, nullptr, 0, nullptr, 0,
                            D3D11_SDK_VERSION, &device, nullptr, &context);
  if (SUCCEEDED(hr) && device != nullptr) {
    if (context != nullptr) context->Release();
    device->Release();
    return 1;
  }
  return 0;
}

// What GetProcAddress gives this module for [name] in kernel32.dll.
extern "C" __declspec(dllexport) void* Find(const char* name) {
  return reinterpret_cast<void*>(::GetProcAddress(::GetModuleHandleW(L"kernel32.dll"), name));
}
