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
  // What was lent last, until the engine is done with it. The raster thread
  // releases it at its next copy and whichever thread drops the last
  // reference releases it in finalize, so |context| is taken out in one
  // atomic step and only the thread that got it calls |release|: never both.
  // |release| is the library's one function for every lend, set before the
  // context it goes with.
  gpointer release;
  gpointer context;
};

G_DEFINE_TYPE(ZestPictureTexture, zest_picture_texture,
              fl_pixel_buffer_texture_get_type())

static void release_lent(ZestPictureTexture* self) {
  gpointer context;
  do {
    context = g_atomic_pointer_get(&self->context);
  } while (context != nullptr &&
           !g_atomic_pointer_compare_and_exchange(&self->context, context,
                                                  nullptr));
  if (context == nullptr) return;
  auto release = reinterpret_cast<void (*)(void*)>(
      g_atomic_pointer_get(&self->release));
  if (release != nullptr) release(context);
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
  g_atomic_pointer_set(&self->release,
                       reinterpret_cast<gpointer>(lent->release_callback));
  g_atomic_pointer_set(&self->context, lent->release_context);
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

// A texture that is unregistered is kept for a while before its last
// reference goes. The engine's raster thread gets a texture from the
// registrar with no reference of its own and may be inside its populate
// (copying the lent pixels to the GPU, reading the object) while the platform
// thread unregisters it; the embedder tells nobody when the raster thread is
// done with it. Unregistering queues the engine's own removal behind whatever
// the raster thread is doing, so a populate under way or already queued is
// the last one: it only has to find the object and the lent pixels alive.
namespace {

constexpr guint kKeptTurnMs = 1000;
// Two turns of the timer, not one: a process stopped and continued finds the
// first one due at once, and the raster thread still gets a full turn.
constexpr int kKeptTurns = 2;

struct Kept {
  FlTexture* texture;
  int turns;
};

gboolean let_go_cb(gpointer user_data) {
  Kept* kept = static_cast<Kept*>(user_data);
  if (++kept->turns < kKeptTurns) return G_SOURCE_CONTINUE;
  // Finalize releases what was lent last.
  g_object_unref(kept->texture);
  g_free(kept);
  return G_SOURCE_REMOVE;
}

// Takes a reference on |texture| that goes after the raster thread had time
// to finish with it. Called before it is unregistered.
void keep_past_unregister(FlTexture* texture) {
  Kept* kept = g_new0(Kept, 1);
  kept->texture = FL_TEXTURE(g_object_ref(texture));
  g_timeout_add(kKeptTurnMs, let_go_cb, kept);
}

}  // namespace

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
      keep_past_unregister(FL_TEXTURE(texture));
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
    keep_past_unregister(FL_TEXTURE(texture));
    fl_texture_registrar_unregister_texture(self->registrar,
                                            FL_TEXTURE(texture));
  }
  g_hash_table_destroy(self->textures);
  g_clear_object(&self->registrar);
  g_free(self);
}
