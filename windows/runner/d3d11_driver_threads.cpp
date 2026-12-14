#include "d3d11_driver_threads.h"

#include <windows.h>
#include <d3d11.h>
#include <dxgi.h>

#include <atomic>
#include <cstdio>
#include <cstring>

#pragma comment(lib, "dxgi.lib")

namespace d3d11_driver_threads {

namespace {

constexpr unsigned kAmd = 0x1002;
constexpr unsigned kIntel = 0x8086;

using CreateDevice = HRESULT(WINAPI*)(IDXGIAdapter*, D3D_DRIVER_TYPE, HMODULE, UINT,
                                      const D3D_FEATURE_LEVEL*, UINT, UINT, ID3D11Device**,
                                      D3D_FEATURE_LEVEL*, ID3D11DeviceContext**);

std::atomic<CreateDevice> g_real{nullptr};
std::atomic<int> g_cards{static_cast<int>(Cards::amdAndIntel)};
std::atomic<int> g_mode{static_cast<int>(Mode::hardware)};
std::atomic<int> g_made{0};
std::atomic<int> g_changed{0};
std::atomic<int> g_software_made{0};

SRWLOCK g_last_lock = SRWLOCK_INIT;
LastDevice g_last_device{};

std::wstring DefaultMarkerPath() {
  wchar_t local[MAX_PATH];
  const DWORD length = ::GetEnvironmentVariableW(L"LOCALAPPDATA", local, MAX_PATH);
  if (length == 0 || length >= MAX_PATH) return std::wstring();
  return std::wstring(local, length) + L"\\com.affluentlabs.zestssh\\" + kSoftwareGraphicsMarker;
}

std::string WideToUtf8(const wchar_t* wide) {
  if (wide == nullptr || wide[0] == L'\0') return std::string();
  const int needed = ::WideCharToMultiByte(CP_UTF8, 0, wide, -1, nullptr, 0, nullptr, nullptr);
  if (needed <= 1) return std::string();
  std::string out(static_cast<size_t>(needed - 1), '\0');
  ::WideCharToMultiByte(CP_UTF8, 0, wide, -1, out.data(), needed - 1, nullptr, nullptr);
  return out;
}

const char* DriverTypeName(int type) {
  switch (type) {
    case D3D_DRIVER_TYPE_HARDWARE:
      return "hardware";
    case D3D_DRIVER_TYPE_WARP:
      return "warp";
    case D3D_DRIVER_TYPE_REFERENCE:
      return "reference";
    case D3D_DRIVER_TYPE_SOFTWARE:
      return "software";
    case D3D_DRIVER_TYPE_UNKNOWN:
      return "explicit-adapter";
    default:
      return "other";
  }
}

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

void RecordSucceededDevice(ID3D11Device* created, D3D_DRIVER_TYPE effective_type,
                           bool flags_changed, bool rewritten_to_warp) {
  LastDevice info{};
  info.driver_type = static_cast<int>(effective_type);
  info.creation_flags = created->GetCreationFlags();

  IDXGIDevice* dxgi = nullptr;
  if (SUCCEEDED(created->QueryInterface(__uuidof(IDXGIDevice),
                                        reinterpret_cast<void**>(&dxgi))) &&
      dxgi != nullptr) {
    IDXGIAdapter* actual_adapter = nullptr;
    if (SUCCEEDED(dxgi->GetAdapter(&actual_adapter)) && actual_adapter != nullptr) {
      DXGI_ADAPTER_DESC desc = {};
      if (SUCCEEDED(actual_adapter->GetDesc(&desc))) {
        info.vendor_id = desc.VendorId;
        info.adapter_name = WideToUtf8(desc.Description);
      }
      actual_adapter->Release();
    }
    dxgi->Release();
  }

  g_made.fetch_add(1);
  if (flags_changed) g_changed.fetch_add(1);
  if (rewritten_to_warp) g_software_made.fetch_add(1);

  ::AcquireSRWLockExclusive(&g_last_lock);
  g_last_device = std::move(info);
  ::ReleaseSRWLockExclusive(&g_last_lock);
}

HRESULT WINAPI Wrapped(IDXGIAdapter* adapter, D3D_DRIVER_TYPE type, HMODULE software, UINT flags,
                       const D3D_FEATURE_LEVEL* levels, UINT level_count, UINT sdk_version,
                       ID3D11Device** device, D3D_FEATURE_LEVEL* level,
                       ID3D11DeviceContext** context) {
  const auto mode = static_cast<Mode>(g_mode.load());
  const auto cards = static_cast<Cards>(g_cards.load());
  const UINT asked_flags = flags;
  bool rewritten_to_warp = false;

  if (mode == Mode::software) {
    // D3D_DRIVER_TYPE_WARP requires adapter == nullptr (otherwise E_INVALIDARG).
    adapter = nullptr;
    type = D3D_DRIVER_TYPE_WARP;
    software = nullptr;
    rewritten_to_warp = true;
    if (cards == Cards::all) {
      flags = FlagsFor(flags, 0, cards);
    }
  } else {
    flags = FlagsFor(flags, cards == Cards::all ? 0 : VendorOf(adapter, type), cards);
  }

  const HRESULT hr = g_real.load()(adapter, type, software, flags, levels, level_count, sdk_version,
                                   device, level, context);
  if (SUCCEEDED(hr) && device != nullptr && *device != nullptr) {
    RecordSucceededDevice(*device, type, flags != asked_flags, rewritten_to_warp);
  }
  return hr;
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

Mode ResolveStartupMode(const std::vector<std::string>& args, const wchar_t* marker_path) {
  const std::wstring path =
      (marker_path != nullptr && marker_path[0] != L'\0') ? std::wstring(marker_path)
                                                          : DefaultMarkerPath();
  for (const auto& arg : args) {
    if (arg == "--hardware-graphics") {
      if (!path.empty()) {
        ::DeleteFileW(path.c_str());
      }
      return Mode::hardware;
    }
  }
  for (const auto& arg : args) {
    if (arg == "--software-graphics") {
      return Mode::software;
    }
  }
  if (!path.empty()) {
    const DWORD attrs = ::GetFileAttributesW(path.c_str());
    if (attrs != INVALID_FILE_ATTRIBUTES && (attrs & FILE_ATTRIBUTE_DIRECTORY) == 0) {
      return Mode::software;
    }
  }
  return Mode::hardware;
}

unsigned FlagsFor(unsigned flags, unsigned vendor_id, Cards cards) {
  if (cards == Cards::all || vendor_id == kAmd || vendor_id == kIntel) {
    return flags | D3D11_CREATE_DEVICE_PREVENT_INTERNAL_THREADING_OPTIMIZATIONS;
  }
  return flags;
}

bool Install(const wchar_t* module, Cards cards, Mode mode) {
  g_cards.store(static_cast<int>(cards));
  g_mode.store(static_cast<int>(mode));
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

Mode ActiveMode() { return static_cast<Mode>(g_mode.load()); }
int DevicesMade() { return g_made.load(); }
int DevicesChanged() { return g_changed.load(); }
int SoftwareDevicesMade() { return g_software_made.load(); }

LastDevice LastCreatedDevice() {
  ::AcquireSRWLockShared(&g_last_lock);
  LastDevice copy = g_last_device;
  ::ReleaseSRWLockShared(&g_last_lock);
  return copy;
}

std::string SummaryLine() {
  const auto mode = ActiveMode();
  const int made = DevicesMade();
  const int changed = DevicesChanged();
  const int sw = SoftwareDevicesMade();
  const LastDevice last = LastCreatedDevice();
  char buf[512];
  std::snprintf(buf, sizeof(buf),
                "D3D11: mode=%s, devices=%d, driver_threads_off=%d, warp=%d, "
                "driver=%s, vendor=0x%04x, flags=0x%x, adapter=%s",
                mode == Mode::software ? "software" : "hardware", made, changed, sw,
                made > 0 ? DriverTypeName(last.driver_type) : "none", last.vendor_id,
                last.creation_flags,
                last.adapter_name.empty() ? "none" : last.adapter_name.c_str());
  return std::string(buf);
}

void ResetStatsForTest() {
  g_made.store(0);
  g_changed.store(0);
  g_software_made.store(0);
  ::AcquireSRWLockExclusive(&g_last_lock);
  g_last_device = LastDevice{};
  ::ReleaseSRWLockExclusive(&g_last_lock);
}

}  // namespace d3d11_driver_threads
