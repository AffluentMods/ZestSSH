#include "screen_texture.h"

#include <stdint.h>
#include <string.h>

namespace {

constexpr char kChannel[] = "zestssh/screen_texture";

// What the Rust library lends (rust/src/screen/texture.rs PixelBuffer, the
// layout of Windows' FlutterDesktopPixelBuffer).
struct PixelBuffer {
  const uint8_t* buffer;
  size_t width;
  size_t height;
  void (*release_callback)(void* release_context);
  void* release_context;
};

typedef const PixelBuffer* (*LendFn)(size_t width, size_t height,
                                     void* user_data);

}  // namespace

G_DECLARE_FINAL_TYPE(ZestPictureTexture, zest_picture_texture, ZEST,
                     PICTURE_TEXTURE, FlPixelBufferTexture)

struct _ZestPictureTexture {
  FlPixelBufferTexture parent_instance;
  LendFn lend;
  void* data;
  // What was lent last, until the engine is done with it.
  void (*release)(void*);
  void* context;
};

G_DEFINE_TYPE(ZestPictureTexture, zest_picture_texture,
              fl_pixel_buffer_texture_get_type())

static void release_lent(ZestPictureTexture* self) {
  if (self->release != nullptr) {
    self->release(self->context);
  }
  self->release = nullptr;
  self->context = nullptr;
}

static gboolean zest_picture_texture_copy_pixels(FlPixelBufferTexture* texture,
                                                 const uint8_t** buffer,
                                                 uint32_t* width,
                                                 uint32_t* height,
                                                 GError** error) {
  ZestPictureTexture* self = ZEST_PICTURE_TEXTURE(texture);
  // The engine copied what was lent last before it asks again.
  release_lent(self);
  const PixelBuffer* lent = self->lend(*width, *height, self->data);
  if (lent == nullptr || lent->buffer == nullptr) {
    g_set_error_literal(error, G_IO_ERROR, G_IO_ERROR_NOT_FOUND, "no picture");
    return FALSE;
  }
  *buffer = lent->buffer;
  *width = static_cast<uint32_t>(lent->width);
  *height = static_cast<uint32_t>(lent->height);
  self->release = lent->release_callback;
  self->context = lent->release_context;
  return TRUE;
}

static void zest_picture_texture_finalize(GObject* object) {
  release_lent(ZEST_PICTURE_TEXTURE(object));
  G_OBJECT_CLASS(zest_picture_texture_parent_class)->finalize(object);
}

static void zest_picture_texture_class_init(ZestPictureTextureClass* klass) {
  FL_PIXEL_BUFFER_TEXTURE_CLASS(klass)->copy_pixels =
      zest_picture_texture_copy_pixels;
  G_OBJECT_CLASS(klass)->finalize = zest_picture_texture_finalize;
}

static void zest_picture_texture_init(ZestPictureTexture* self) {}

struct _ZestScreenTextures {
  FlMethodChannel* channel;
  FlTextureRegistrar* registrar;
  // The textures registered, by the engine's number for them (owned).
  GHashTable* textures;
};

// Called by Dart through FFI on the platform thread: a frame is ready.
static bool mark_frame(ZestScreenTextures* self, int64_t id) {
  if (self == nullptr) return false;
  gpointer texture = g_hash_table_lookup(self->textures, &id);
  return texture != nullptr &&
         fl_texture_registrar_mark_texture_frame_available(
             self->registrar, FL_TEXTURE(texture));
}

static int64_t int_arg(FlValue* args, const char* key) {
  if (args == nullptr || fl_value_get_type(args) != FL_VALUE_TYPE_MAP) return 0;
  FlValue* v = fl_value_lookup_string(args, key);
  return v != nullptr && fl_value_get_type(v) == FL_VALUE_TYPE_INT
             ? fl_value_get_int(v)
             : 0;
}

static void method_call_cb(FlMethodChannel* channel, FlMethodCall* call,
                           gpointer user_data) {
  ZestScreenTextures* self = static_cast<ZestScreenTextures*>(user_data);
  const gchar* method = fl_method_call_get_name(call);
  FlValue* args = fl_method_call_get_args(call);
  g_autoptr(FlValue) none = fl_value_new_null();
  if (strcmp(method, "register") == 0) {
    const int64_t callback = int_arg(args, "callback");
    const int64_t data = int_arg(args, "data");
    if (callback == 0 || data == 0) {
      fl_method_call_respond_success(call, none, nullptr);
      return;
    }
    ZestPictureTexture* texture = ZEST_PICTURE_TEXTURE(
        g_object_new(zest_picture_texture_get_type(), nullptr));
    texture->lend = reinterpret_cast<LendFn>(static_cast<intptr_t>(callback));
    texture->data = reinterpret_cast<void*>(static_cast<intptr_t>(data));
    if (!fl_texture_registrar_register_texture(self->registrar,
                                               FL_TEXTURE(texture))) {
      g_object_unref(texture);
      fl_method_call_respond_success(call, none, nullptr);
      return;
    }
    int64_t* id = g_new(int64_t, 1);
    *id = fl_texture_get_id(FL_TEXTURE(texture));
    g_hash_table_insert(self->textures, id, texture);
    g_autoptr(FlValue) answer = fl_value_new_map();
    fl_value_set_string_take(answer, "texture", fl_value_new_int(*id));
    fl_value_set_string_take(
        answer, "registrar",
        fl_value_new_int(static_cast<int64_t>(reinterpret_cast<intptr_t>(self))));
    fl_value_set_string_take(
        answer, "mark",
        fl_value_new_int(
            static_cast<int64_t>(reinterpret_cast<intptr_t>(&mark_frame))));
    fl_method_call_respond_success(call, answer, nullptr);
  } else if (strcmp(method, "unregister") == 0) {
    int64_t id = int_arg(args, "texture");
    gpointer texture = g_hash_table_lookup(self->textures, &id);
    if (texture != nullptr) {
      fl_texture_registrar_unregister_texture(self->registrar,
                                              FL_TEXTURE(texture));
      g_hash_table_remove(self->textures, &id);
    }
    fl_method_call_respond_success(call, none, nullptr);
  } else {
    fl_method_call_respond_not_implemented(call, nullptr);
  }
}

ZestScreenTextures* zest_screen_textures_new(FlBinaryMessenger* messenger,
                                             FlTextureRegistrar* registrar) {
  ZestScreenTextures* self = g_new0(ZestScreenTextures, 1);
  self->registrar = FL_TEXTURE_REGISTRAR(g_object_ref(registrar));
  self->textures =
      g_hash_table_new_full(g_int64_hash, g_int64_equal, g_free, g_object_unref);
  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  self->channel =
      fl_method_channel_new(messenger, kChannel, FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(self->channel, method_call_cb,
                                            self, nullptr);
  return self;
}

void zest_screen_textures_free(ZestScreenTextures* self) {
  if (self == nullptr) return;
  fl_method_channel_set_method_call_handler(self->channel, nullptr, nullptr,
                                            nullptr);
  g_clear_object(&self->channel);
  GHashTableIter it;
  gpointer texture;
  g_hash_table_iter_init(&it, self->textures);
  while (g_hash_table_iter_next(&it, nullptr, &texture)) {
    fl_texture_registrar_unregister_texture(self->registrar,
                                            FL_TEXTURE(texture));
  }
  g_hash_table_destroy(self->textures);
  g_clear_object(&self->registrar);
  g_free(self);
}
