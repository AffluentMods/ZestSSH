#include "flutter_window.h"

#include <commctrl.h>

#include <flutter/event_stream_handler_functions.h>
#include <flutter/standard_method_codec.h>

#include <cstdint>
#include <optional>

#include "d3d11_driver_threads.h"
#include "flutter/generated_plugin_registrant.h"
#include "injected_key_fix.h"
#include "screen_texture.h"
#include "single_instance.h"
#include "starting_window.h"
#include <desktop_multi_window/desktop_multi_window_plugin.h>

namespace {
constexpr UINT_PTR kInjectedKeySubclassId = 1;

// The deep link channel's name, as DeepLinkService names it.
constexpr char kDeepLinkChannel[] = "com.affluentlabs.zestssh/deeplink";

// Links kept before Dart listens: a few, as Dart keeps (a page firing links
// by the hundred gets no more answered than these).
constexpr size_t kMaxPendingLinks = 8;

// Relative mouse's channels, as screen_pointer_hold.dart names them.
constexpr char kPointerCaptureChannel[] = "zestssh/pointer_capture";
constexpr char kPointerCaptureEvents[] = "zestssh/pointer_capture/events";
// System keys' channels, as screen_key_grab.dart names them.
constexpr char kKeyGrabChannel[] = "zestssh/key_grab";
constexpr char kKeyGrabEvents[] = "zestssh/key_grab/events";
// Full screen on all monitors' channel, as screen_span.dart names it.
constexpr char kMonitorSpanChannel[] = "zestssh/monitor_span";
// The starting window's steps, as lib/services/starting_window.dart names it.
constexpr char kStartingChannel[] = "zestssh/starting";
// Windows D3D11 graphics mode and actual device summary (lib/services/windows_graphics.dart).
constexpr char kGraphicsChannel[] = "zestssh/windows_graphics";
// A copied secret's channel, as lib/utils/secret_clipboard.dart names it.
constexpr char kSecretClipboardChannel[] = "zestssh/secret_clipboard";

std::wstring WideFromUtf8(const std::string& text) {
  if (text.empty()) return std::wstring();
  const int size = ::MultiByteToWideChar(CP_UTF8, 0, text.data(), static_cast<int>(text.size()), nullptr, 0);
  if (size <= 0) return std::wstring();
  std::wstring wide(size, L'\0');
  ::MultiByteToWideChar(CP_UTF8, 0, text.data(), static_cast<int>(text.size()), wide.data(), size);
  return wide;
}

// One clipboard format's bytes; the clipboard owns them once it took them.
bool SetClipboardBytes(UINT format, const void* data, size_t size) {
  if (format == 0) return false;
  HGLOBAL memory = ::GlobalAlloc(GMEM_MOVEABLE, size);
  if (memory == nullptr) return false;
  void* locked = ::GlobalLock(memory);
  if (locked == nullptr) {
    ::GlobalFree(memory);
    return false;
  }
  ::memcpy(locked, data, size);
  ::GlobalUnlock(memory);
  if (::SetClipboardData(format, memory) == nullptr) {
    ::GlobalFree(memory);
    return false;
  }
  return true;
}

// Puts |text| on the clipboard and, before it, the marks that keep it out of
// the clipboard history (Win+V), the cloud clipboard and clipboard managers.
// Where a mark does not go, neither does the text: the app copies it itself.
bool CopySecret(HWND window, const std::string& text) {
  const std::wstring wide = WideFromUtf8(text);
  if (wide.empty() || !::OpenClipboard(window)) return false;
  const DWORD no = 0;
  const bool done =
      ::EmptyClipboard() &&
      SetClipboardBytes(::RegisterClipboardFormatW(
                            L"ExcludeClipboardContentFromMonitorProcessing"),
                        &no, sizeof(no)) &&
      SetClipboardBytes(
          ::RegisterClipboardFormatW(L"CanIncludeInClipboardHistory"), &no,
          sizeof(no)) &&
      SetClipboardBytes(
          ::RegisterClipboardFormatW(L"CanUploadToCloudClipboard"), &no,
          sizeof(no)) &&
      SetClipboardBytes(CF_UNICODETEXT, wide.c_str(),
                        (wide.size() + 1) * sizeof(wchar_t));
  ::CloseClipboard();
  return done;
}
}  // namespace

LRESULT CALLBACK FlutterWindow::InjectedKeySubclassProc(
    HWND hwnd, UINT message, WPARAM wparam, LPARAM lparam,
    UINT_PTR subclass_id, DWORD_PTR ref_data) {
  // One repairer for the process: every Flutter view's messages arrive on
  // the UI thread, and the burst state (was there an injected key press
  // just now) is the same question whichever view is focused.
  static injected_key_fix::InjectedKeyRepairer repairer;
  if (message == WM_NCDESTROY) {
    RemoveWindowSubclass(hwnd, &FlutterWindow::InjectedKeySubclassProc,
                         subclass_id);
  }
  return DefSubclassProc(
      hwnd, message, wparam,
      repairer.Repair(message, wparam, lparam, GetTickCount64()));
}

void FlutterWindow::RepairInjectedKeys(HWND flutter_view) {
  if (flutter_view == nullptr) {
    return;
  }
  SetWindowSubclass(flutter_view, &FlutterWindow::InjectedKeySubclassProc,
                    kInjectedKeySubclassId, 0);
}

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

// The window torn down while this object is whole. Quitting through
// windowManager.destroy() only posts WM_QUIT: the message loop in main.cpp
// ends with the window still open, and this object goes out of scope. With an
// empty destructor the flutter_controller_ member was then deleted by its own
// destructor, which keeps the pointer set while it deletes; deleting it
// destroys Flutter's child window, Windows sends this window a message, and
// MessageHandler handed it to the controller being deleted: a null read in
// flutter_windows.dll (0xc0000005, then 0xc000041d) on every exit, and a crash
// dump written each time (found 28 October 2026). Destroy() runs OnDestroy,
// which clears the pointer before the controller goes, then destroys the
// window.
FlutterWindow::~FlutterWindow() { Destroy(); }

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  RECT frame = GetClientArea();

  // The size here must match the window dimensions to avoid unnecessary surface
  // creation / destruction in the startup path.
  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  // Ensure that basic setup of the controller was successful.
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());
  RegisterScreenTexture(flutter_controller_->engine());

  // The main window, for a second start to find and hand its link to. Only
  // this one: windows desktop_multi_window opens have their own class and
  // engines, and no deep link channel.
  single_instance::MarkMainWindow(GetHandle());
  deep_link_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), kDeepLinkChannel,
          &flutter::StandardMethodCodec::GetInstance());
  deep_link_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) {
        if (call.method_name() == "getInitialLink") {
          // The link this start was opened with comes to Dart on its
          // command line (lib/main.dart); none here. Dart listens from now
          // on: what was handed over meanwhile goes to it now.
          dart_listening_ = true;
          result->Success();
          std::vector<std::string> pending;
          pending.swap(pending_links_);
          for (const auto& link : pending) {
            OnHandedLink(link);
          }
          return;
        }
        result->NotImplemented();
      });

  // The starting window (main.cpp) hears each step of the start from Dart,
  // in the person's language, and "done" where no window follows.
  starting_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), kStartingChannel,
          &flutter::StandardMethodCodec::GetInstance());
  starting_channel_->SetMethodCallHandler(
      [](const flutter::MethodCall<flutter::EncodableValue>& call,
         std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
             result) {
        if (call.method_name() == "step") {
          const auto* text = std::get_if<std::string>(call.arguments());
          if (text != nullptr) starting_window::Step(WideFromUtf8(*text));
          result->Success();
        } else if (call.method_name() == "done") {
          starting_window::End();
          result->Success();
        } else {
          result->NotImplemented();
        }
      });

  // A copied secret (lib/utils/secret_clipboard.dart).
  secret_clipboard_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), kSecretClipboardChannel,
          &flutter::StandardMethodCodec::GetInstance());
  secret_clipboard_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) {
        if (call.method_name() != "copy") {
          result->NotImplemented();
          return;
        }
        const auto* args = std::get_if<flutter::EncodableMap>(call.arguments());
        const std::string* text = nullptr;
        if (args != nullptr) {
          const auto it = args->find(flutter::EncodableValue("text"));
          if (it != args->end()) text = std::get_if<std::string>(&it->second);
        }
        result->Success(flutter::EncodableValue(
            text != nullptr && CopySecret(GetHandle(), *text)));
      });

  // Local diagnostics for the Windows D3D11 hook (actual created adapter,
  // creation flags, and hardware vs WARP software mode).
  graphics_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), kGraphicsChannel,
          &flutter::StandardMethodCodec::GetInstance());
  graphics_channel_->SetMethodCallHandler(
      [](const flutter::MethodCall<flutter::EncodableValue>& call,
         std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
             result) {
        if (call.method_name() == "summary") {
          const auto last = d3d11_driver_threads::LastCreatedDevice();
          flutter::EncodableMap map{
              {flutter::EncodableValue("mode"),
               flutter::EncodableValue(
                   d3d11_driver_threads::ActiveMode() ==
                           d3d11_driver_threads::Mode::software
                       ? "software"
                       : "hardware")},
              {flutter::EncodableValue("devices"),
               flutter::EncodableValue(d3d11_driver_threads::DevicesMade())},
              {flutter::EncodableValue("changed"),
               flutter::EncodableValue(d3d11_driver_threads::DevicesChanged())},
              {flutter::EncodableValue("softwareDevices"),
               flutter::EncodableValue(
                   d3d11_driver_threads::SoftwareDevicesMade())},
              {flutter::EncodableValue("vendorId"),
               flutter::EncodableValue(static_cast<int32_t>(last.vendor_id))},
              {flutter::EncodableValue("creationFlags"),
               flutter::EncodableValue(
                   static_cast<int32_t>(last.creation_flags))},
              {flutter::EncodableValue("adapter"),
               flutter::EncodableValue(last.adapter_name)},
              {flutter::EncodableValue("line"),
               flutter::EncodableValue(d3d11_driver_threads::SummaryLine())},
          };
          result->Success(flutter::EncodableValue(std::move(map)));
        } else {
          result->NotImplemented();
        }
      });

  SetUpPointerCapture();
  SetUpKeyGrab();
  SetUpMonitorSpan();
  view_windows_ = std::make_unique<ViewWindows>(flutter_controller_.get());

  // Register plugin re-initialization for secondary (detached) windows.
  // desktop_multi_window creates child windows with their own Flutter engines;
  // this callback ensures those engines get all plugins registered.
  DesktopMultiWindowSetWindowCreatedCallback(
      [](void *flutter_view_controller) {
        auto *controller =
            reinterpret_cast<flutter::FlutterViewController *>(
                flutter_view_controller);
        RegisterPlugins(controller->engine());
        // A screen in a window of its own draws its picture as the tab does.
        RegisterScreenTexture(controller->engine());
        // Detached terminal windows paste too.
        FlutterWindow::RepairInjectedKeys(
            controller->view()->GetNativeWindow());
      });

  SetChildContent(flutter_controller_->view()->GetNativeWindow());
  // Keyboard messages go to the view window, not to this one, so the
  // clipboard-history repair has to sit on the view.
  RepairInjectedKeys(flutter_controller_->view()->GetNativeWindow());

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    this->shown_ = true;
    this->Show();
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::OnHandedLink(const std::string& link) {
  if (dart_listening_ && deep_link_channel_) {
    deep_link_channel_->InvokeMethod(
        "onDeepLink", std::make_unique<flutter::EncodableValue>(link));
  } else if (pending_links_.size() < kMaxPendingLinks) {
    pending_links_.push_back(link);
  }
}

void FlutterWindow::SetUpPointerCapture() {
  using flutter::EncodableList;
  using flutter::EncodableValue;

  pointer_hold_ = std::make_unique<pointer_hold::PointerHold>(
      pointer_hold::SystemOs(),
      [this](long dx, long dy) {
        if (pointer_sink_) {
          pointer_sink_->Success(EncodableValue(EncodableList{
              EncodableValue(static_cast<int32_t>(dx)),
              EncodableValue(static_cast<int32_t>(dy)),
          }));
        }
      },
      [this]() {
        if (pointer_sink_) {
          pointer_sink_->Success(EncodableValue(std::string("lost")));
        }
      });

  pointer_channel_ = std::make_unique<flutter::MethodChannel<EncodableValue>>(
      flutter_controller_->engine()->messenger(), kPointerCaptureChannel,
      &flutter::StandardMethodCodec::GetInstance());
  pointer_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<EncodableValue>> result) {
        const std::string& method = call.method_name();
        if (method == "available") {
          result->Success(EncodableValue(true));
        } else if (method == "start") {
          result->Success(EncodableValue(
              pointer_hold_ != nullptr && pointer_hold_->Start(GetHandle())));
        } else if (method == "stop") {
          if (pointer_hold_) {
            pointer_hold_->Stop();
          }
          result->Success();
        } else if (method == "renew") {
          if (pointer_hold_) {
            pointer_hold_->Renew();
          }
          result->Success();
        } else {
          result->NotImplemented();
        }
      });

  pointer_events_ = std::make_unique<flutter::EventChannel<EncodableValue>>(
      flutter_controller_->engine()->messenger(), kPointerCaptureEvents,
      &flutter::StandardMethodCodec::GetInstance());
  pointer_events_->SetStreamHandler(
      std::make_unique<flutter::StreamHandlerFunctions<EncodableValue>>(
          [this](const EncodableValue* arguments,
                 std::unique_ptr<flutter::EventSink<EncodableValue>>&& events)
              -> std::unique_ptr<flutter::StreamHandlerError<EncodableValue>> {
            pointer_sink_ = std::move(events);
            return nullptr;
          },
          [this](const EncodableValue* arguments)
              -> std::unique_ptr<flutter::StreamHandlerError<EncodableValue>> {
            // Nobody listens any more (the app let go, or its code started
            // over): a pointer nobody listens to is not held.
            if (pointer_hold_) {
              pointer_hold_->Stop();
            }
            pointer_sink_ = nullptr;
            return nullptr;
          }));
}

void FlutterWindow::SetUpKeyGrab() {
  using flutter::EncodableList;
  using flutter::EncodableValue;

  key_grab_ = std::make_unique<key_grab::KeyGrab>(
      key_grab::SystemOs(), [this](int vk, int scan, bool extended, bool down) {
        if (key_sink_) {
          key_sink_->Success(EncodableValue(EncodableList{
              EncodableValue(static_cast<int32_t>(vk)),
              EncodableValue(static_cast<int32_t>(scan)),
              EncodableValue(extended),
              EncodableValue(down),
          }));
        }
      });

  key_channel_ = std::make_unique<flutter::MethodChannel<EncodableValue>>(
      flutter_controller_->engine()->messenger(), kKeyGrabChannel,
      &flutter::StandardMethodCodec::GetInstance());
  key_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<EncodableValue>> result) {
        const std::string& method = call.method_name();
        if (method == "available") {
          result->Success(EncodableValue(true));
        } else if (method == "start") {
          result->Success(EncodableValue(
              key_grab_ != nullptr && key_grab_->Start(GetHandle())));
        } else if (method == "stop") {
          if (key_grab_) {
            key_grab_->Stop();
          }
          result->Success();
        } else if (method == "renew") {
          if (key_grab_) {
            key_grab_->Renew();
          }
          result->Success();
        } else {
          result->NotImplemented();
        }
      });

  key_events_ = std::make_unique<flutter::EventChannel<EncodableValue>>(
      flutter_controller_->engine()->messenger(), kKeyGrabEvents,
      &flutter::StandardMethodCodec::GetInstance());
  key_events_->SetStreamHandler(
      std::make_unique<flutter::StreamHandlerFunctions<EncodableValue>>(
          [this](const EncodableValue* arguments,
                 std::unique_ptr<flutter::EventSink<EncodableValue>>&& events)
              -> std::unique_ptr<flutter::StreamHandlerError<EncodableValue>> {
            key_sink_ = std::move(events);
            return nullptr;
          },
          [this](const EncodableValue* arguments)
              -> std::unique_ptr<flutter::StreamHandlerError<EncodableValue>> {
            // Nobody listens any more: nothing is taken.
            if (key_grab_) {
              key_grab_->Stop();
            }
            key_sink_ = nullptr;
            return nullptr;
          }));
}

void FlutterWindow::SetUpMonitorSpan() {
  using flutter::EncodableList;
  using flutter::EncodableValue;

  span_channel_ = std::make_unique<flutter::MethodChannel<EncodableValue>>(
      flutter_controller_->engine()->messenger(), kMonitorSpanChannel,
      &flutter::StandardMethodCodec::GetInstance());
  span_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<EncodableValue>> result) {
        const std::string& method = call.method_name();
        if (method == "monitors") {
          // [left, top, width, height, dpi, primary] each, the primary first.
          EncodableList list;
          for (const monitor_span::Monitor& m : monitor_span::ListMonitors()) {
            list.push_back(EncodableValue(EncodableList{
                EncodableValue(static_cast<int32_t>(m.rect.left)),
                EncodableValue(static_cast<int32_t>(m.rect.top)),
                EncodableValue(static_cast<int32_t>(m.rect.right - m.rect.left)),
                EncodableValue(static_cast<int32_t>(m.rect.bottom - m.rect.top)),
                EncodableValue(static_cast<int32_t>(m.dpi)),
                EncodableValue(m.primary),
            }));
          }
          result->Success(EncodableValue(list));
        } else if (method == "span") {
          // [left, top, width, height] of the area to cover.
          const auto* args = std::get_if<EncodableList>(call.arguments());
          if (args == nullptr || args->size() != 4) {
            result->Success(EncodableValue(false));
            return;
          }
          int32_t v[4];
          for (size_t i = 0; i < 4; ++i) {
            const auto* n = std::get_if<int32_t>(&(*args)[i]);
            if (n == nullptr) {
              result->Success(EncodableValue(false));
              return;
            }
            v[i] = *n;
          }
          const RECT area{v[0], v[1], v[0] + v[2], v[1] + v[3]};
          result->Success(EncodableValue(span_.Enter(GetHandle(), area)));
        } else if (method == "unspan") {
          span_.Leave(GetHandle());
          result->Success();
        } else {
          result->NotImplemented();
        }
      });
}

void FlutterWindow::OnDestroy() {
  single_instance::UnmarkMainWindow(GetHandle());
  // The windows drawn by this window's engine go before the engine does.
  view_windows_ = nullptr;
  // The pointer first: given back before anything it reports to is gone.
  pointer_hold_ = nullptr;
  pointer_sink_ = nullptr;
  pointer_events_ = nullptr;
  pointer_channel_ = nullptr;
  span_channel_ = nullptr;
  // The keyboard hook goes with the grab.
  key_grab_ = nullptr;
  key_sink_ = nullptr;
  key_events_ = nullptr;
  key_channel_ = nullptr;
  deep_link_channel_ = nullptr;
  starting_channel_ = nullptr;
  graphics_channel_ = nullptr;
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  // The app's window on screen: the starting window's work is done.
  if (message == WM_SHOWWINDOW && wparam) {
    starting_window::End();
  }

  // A second start of the app handing over its link (single_instance.h):
  // this window to the front, and the link to Dart.
  if (message == WM_COPYDATA) {
    if (std::optional<std::string> link =
            single_instance::LinkFromCopyData(lparam)) {
      if (shown_) {
        single_instance::BringToFront(hwnd);
      }
      if (!link->empty()) {
        OnHandedLink(*link);
      }
      return TRUE;
    }
  }

  // A held pointer (relative mouse) sees the window's messages first: the
  // mouse's raw movement, and every reason to give the pointer back.
  if (pointer_hold_ &&
      pointer_hold_->OnMessage(hwnd, message, wparam, lparam)) {
    return 0;
  }

  // A system key the keyboard hook took for a full-screen remote screen.
  if (key_grab_ && key_grab_->OnMessage(hwnd, message, wparam, lparam)) {
    return 0;
  }

  // Stretched over the monitors (monitor_span.h): Windows' suggested size for
  // a change of DPI (the window's largest share moving to a monitor with
  // other scaling) is not taken, or the window would stop covering them. A
  // monitor added, taken away or changed: Dart is told, and leaves the span
  // (the area it covers may be on no monitor now).
  if (span_.active()) {
    if (message == WM_DPICHANGED) {
      if (flutter_controller_) {
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam, lparam);
      }
      return 0;
    }
    if (message == WM_DISPLAYCHANGE && span_channel_) {
      span_channel_->InvokeMethod("displaysChanged", nullptr);
    }
  }

  // Give Flutter, including plugins, an opportunity to handle window messages.
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  switch (message) {
    case WM_FONTCHANGE:
      // (A message can still come once the controller is gone, OnDestroy.)
      if (flutter_controller_) {
        flutter_controller_->engine()->ReloadSystemFonts();
      }
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
