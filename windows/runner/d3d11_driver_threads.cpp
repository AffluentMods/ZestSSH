#include "d3d11_driver_threads.h"

#include <windows.h>
#include <d3d11.h>
#include <dxgi.h>

#include <atomic>
#include <cstring>

#pragma comment(lib, "dxgi.lib")

namespace d3d11_driver_threads {

namespace {

constexpr unsigned kAmd = 0x1002;

using CreateDevice = HRESULT(WINAPI*)(IDXGIAdapter*, D3D_DRIVER_TYPE, HMODULE, UINT,
                                      const D3D_FEATURE_LEVEL*, UINT, UINT, ID3D11Device**,
                                      D3D_FEATURE_LEVEL*, ID3D11DeviceContext**);

std::atomic<CreateDevice> g_real{nullptr};
std::atomic<int> g_cards{static_cast<int>(Cards::amd)};
std::atomic<int> g_made{0};
std::atomic<int> g_changed{0};

// The PCI vendor of the card a device asked for this way lands on: the
// adapter given, or for a hardware device without one the first adapter
// (where Direct3D puts it). 0 where it cannot be told, and for a software
// device (WARP, reference).
unsigned VendorOf(IDXGIAdapter* adapter, D3D_DRIVER_TYPE type) {
  DXGI_ADAPTER_DESC desc = {};
  if (adapter != nullptr) {
    return SUCCEEDED(adapter->GetDesc(&desc)) ? desc.VendorId : 0;
  }
  if (type != D3D_DRIVER_TYPE_HARDWARE) return 0;
  IDXGIFactory1* factory = nullptr;
  if (FAILED(::CreateDXGIFactory1(__uuidof(IDXGIFactory1), reinterpret_cast<void**>(&factory)))) {
    return 0;
  }
  unsigned vendor = 0;
  IDXGIAdapter1* first = nullptr;
  if (SUCCEEDED(factory->EnumAdapters1(0, &first))) {
    DXGI_ADAPTER_DESC1 desc1 = {};
    if (SUCCEEDED(first->GetDesc1(&desc1))) vendor = desc1.VendorId;
    first->Release();
  }
  factory->Release();
  return vendor;
}

HRESULT WINAPI Wrapped(IDXGIAdapter* adapter, D3D_DRIVER_TYPE type, HMODULE software, UINT flags,
                       const D3D_FEATURE_LEVEL* levels, UINT level_count, UINT sdk_version,
                       ID3D11Device** device, D3D_FEATURE_LEVEL* level,
                       ID3D11DeviceContext** context) {
  const auto cards = static_cast<Cards>(g_cards.load());
  const UINT asked = flags;
  flags = FlagsFor(flags, cards == Cards::all ? 0 : VendorOf(adapter, type), cards);
  g_made.fetch_add(1);
  if (flags != asked) g_changed.fetch_add(1);
  return g_real.load()(adapter, type, software, flags, levels, level_count, sdk_version, device,
                       level, context);
}

FARPROC WINAPI Lookup(HMODULE module, LPCSTR name) {
  FARPROC found = ::GetProcAddress(module, name);
  // A name, not an ordinal (an ordinal is a pointer below 64K).
  const bool by_name = (reinterpret_cast<ULONG_PTR>(name) >> 16) != 0;
  if (found != nullptr && by_name && std::strcmp(name, "D3D11CreateDevice") == 0) {
    g_real.store(reinterpret_cast<CreateDevice>(found));
    return reinterpret_cast<FARPROC>(&Wrapped);
  }
  return found;
}

}  // namespace

unsigned FlagsFor(unsigned flags, unsigned vendor_id, Cards cards) {
  if (cards == Cards::all || vendor_id == kAmd) {
    return flags | D3D11_CREATE_DEVICE_PREVENT_INTERNAL_THREADING_OPTIMIZATIONS;
  }
  return flags;
}

bool Install(const wchar_t* module, Cards cards) {
  g_cards.store(static_cast<int>(cards));
  auto* base = reinterpret_cast<BYTE*>(::GetModuleHandleW(module));
  if (base == nullptr) return false;
  const auto* dos = reinterpret_cast<const IMAGE_DOS_HEADER*>(base);
  if (dos->e_magic != IMAGE_DOS_SIGNATURE) return false;
  const auto* nt = reinterpret_cast<const IMAGE_NT_HEADERS*>(base + dos->e_lfanew);
  if (nt->Signature != IMAGE_NT_SIGNATURE) return false;
  const IMAGE_DATA_DIRECTORY& imports =
      nt->OptionalHeader.DataDirectory[IMAGE_DIRECTORY_ENTRY_IMPORT];
  if (imports.VirtualAddress == 0) return false;
  for (auto* from = reinterpret_cast<const IMAGE_IMPORT_DESCRIPTOR*>(base + imports.VirtualAddress);
       from->Name != 0; ++from) {
    if (_stricmp(reinterpret_cast<const char*>(base + from->Name), "kernel32.dll") != 0) continue;
    if (from->OriginalFirstThunk == 0) continue;
    auto* names = reinterpret_cast<const IMAGE_THUNK_DATA*>(base + from->OriginalFirstThunk);
    auto* slots = reinterpret_cast<IMAGE_THUNK_DATA*>(base + from->FirstThunk);
    for (; names->u1.AddressOfData != 0; ++names, ++slots) {
      if (IMAGE_SNAP_BY_ORDINAL(names->u1.Ordinal)) continue;
      const auto* by_name =
          reinterpret_cast<const IMAGE_IMPORT_BY_NAME*>(base + names->u1.AddressOfData);
      if (std::strcmp(reinterpret_cast<const char*>(by_name->Name), "GetProcAddress") != 0) {
        continue;
      }
      DWORD was = 0;
      if (!::VirtualProtect(&slots->u1.Function, sizeof(slots->u1.Function), PAGE_READWRITE,
                            &was)) {
        return false;
      }
      slots->u1.Function = reinterpret_cast<ULONG_PTR>(&Lookup);
      ::VirtualProtect(&slots->u1.Function, sizeof(slots->u1.Function), was, &was);
      ::FlushInstructionCache(::GetCurrentProcess(), &slots->u1.Function,
                              sizeof(slots->u1.Function));
      return true;
    }
  }
  return false;
}

int DevicesMade() { return g_made.load(); }
int DevicesChanged() { return g_changed.load(); }

}  // namespace d3d11_driver_threads
