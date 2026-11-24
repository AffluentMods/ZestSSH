#include "screen_texture.h"

#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>
#include <flutter_plugin_registrar.h>
#include <flutter_texture_registrar.h>

#include <cstdint>
#include <map>
#include <memory>
#include <optional>
#include <set>
#include <string>
#include <variant>

namespace {

constexpr char kChannel[] = "zestssh/screen_texture";
constexpr char kPluginName[] = "ZestScreenTexture";

using flutter::EncodableMap;
using flutter::EncodableValue;

std::optional<int64_t> IntArg(const EncodableMap& map, const char* key) {
  auto it = map.find(EncodableValue(key));
  if (it == map.end()) return std::nullopt;
  if (const int64_t* l = std::get_if<int64_t>(&it->second)) return *l;
  if (const int32_t* i = std::get_if<int32_t>(&it->second)) return *i;
  return std::nullopt;
}

// One per engine, deleted when the engine's registrar is (the engine going):
// the textures it registered go with the engine.
class ScreenTexturePlugin {
 public:
  ScreenTexturePlugin(flutter::BinaryMessenger* messenger,
                      FlutterDesktopPluginRegistrarRef raw)
      : textures_(FlutterDesktopRegistrarGetTextureRegistrar(raw)) {
    channel_ = std::make_unique<flutter::MethodChannel<EncodableValue>>(
        messenger, kChannel, &flutter::StandardMethodCodec::GetInstance());
    channel_->SetMethodCallHandler(
        [this](const flutter::MethodCall<EncodableValue>& call,
               std::unique_ptr<flutter::MethodResult<EncodableValue>> result) {
          OnCall(call, std::move(result));
        });
  }


 private:
  void OnCall(const flutter::MethodCall<EncodableValue>& call,
              std::unique_ptr<flutter::MethodResult<EncodableValue>> result) {
    const auto* args = std::get_if<EncodableMap>(call.arguments());
    if (call.method_name() == "register") {
      std::optional<int64_t> callback =
          args ? IntArg(*args, "callback") : std::nullopt;
      std::optional<int64_t> data = args ? IntArg(*args, "data") : std::nullopt;
      if (textures_ == nullptr || !callback || *callback == 0 || !data) {
        result->Success();
        return;
      }
      FlutterDesktopTextureInfo info = {};
      info.type = kFlutterDesktopPixelBufferTexture;
      info.pixel_buffer_config.callback =
          reinterpret_cast<FlutterDesktopPixelBufferTextureCallback>(
              static_cast<intptr_t>(*callback));
      info.pixel_buffer_config.user_data =
          reinterpret_cast<void*>(static_cast<intptr_t>(*data));
      const int64_t id =
          FlutterDesktopTextureRegistrarRegisterExternalTexture(textures_,
                                                                &info);
      if (id < 0) {
        result->Success();
        return;
      }
      registered_.insert(id);
      result->Success(EncodableValue(EncodableMap{
          {EncodableValue("texture"), EncodableValue(id)},
          {EncodableValue("registrar"),
           EncodableValue(static_cast<int64_t>(
               reinterpret_cast<intptr_t>(textures_)))},
          {EncodableValue("mark"),
           EncodableValue(static_cast<int64_t>(reinterpret_cast<intptr_t>(
               &FlutterDesktopTextureRegistrarMarkExternalTextureFrameAvailable)))},
      }));
    } else if (call.method_name() == "unregister") {
      std::optional<int64_t> id = args ? IntArg(*args, "texture") : std::nullopt;
      if (id && registered_.erase(*id) > 0) {
        // The engine stops drawing it; what it reads meanwhile is kept by
        // the Rust library until it is done.
        FlutterDesktopTextureRegistrarUnregisterExternalTexture(
            textures_, *id, nullptr, nullptr);
      }
      result->Success();
    } else {
      result->NotImplemented();
    }
  }

  FlutterDesktopTextureRegistrarRef textures_;
  std::unique_ptr<flutter::MethodChannel<EncodableValue>> channel_;
  std::set<int64_t> registered_;
};

// Each engine's, by its registrar (the UI thread's only).
std::map<FlutterDesktopPluginRegistrarRef, std::unique_ptr<ScreenTexturePlugin>>&
Plugins() {
  static auto* plugins = new std::map<FlutterDesktopPluginRegistrarRef,
                                      std::unique_ptr<ScreenTexturePlugin>>();
  return *plugins;
}

}  // namespace

void RegisterScreenTexture(flutter::FlutterEngine* engine) {
  if (engine == nullptr) return;
  FlutterDesktopPluginRegistrarRef raw =
      engine->GetRegistrarForPlugin(kPluginName);
  if (raw == nullptr || Plugins().count(raw) > 0) return;
  Plugins()[raw] =
      std::make_unique<ScreenTexturePlugin>(engine->messenger(), raw);
  // The engine is going: its channel and its textures go with it (a channel
  // going asks nothing of the engine).
  FlutterDesktopPluginRegistrarSetDestructionHandler(
      raw, [](FlutterDesktopPluginRegistrarRef gone) { Plugins().erase(gone); });
}
