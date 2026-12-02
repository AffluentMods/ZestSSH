#ifndef RUNNER_SCREEN_TEXTURE_H_
#define RUNNER_SCREEN_TEXTURE_H_

#include <flutter_linux/flutter_linux.h>

// Remote screens (4.3): a remote picture drawn as one texture the engine keeps
// and updates in place, instead of an image per changed tile per frame, as
// windows/runner/screen_texture.h is on Windows (the same channel and the
// same answers, so Dart is the same).
//
// A texture is a pixel buffer texture that asks the Rust library for the
// picture (zest_texture_pixel_buffer, given by Dart as an address with the
// texture's number). The library lends it with a release callback; GTK's
// engine has none, and reads the pixels after the texture's copy_pixels
// returns, so what was lent is released at the next copy (on the same raster
// thread), or when the texture goes. A texture that is unregistered goes a
// little later, not at once: the raster thread may still be reading it.
//
// Channel "zestssh/screen_texture":
//   register {callback: int, data: int} -> {texture, registrar, mark} | null
//   unregister {texture: int} -> null
// |mark| is the address of a function (registrar, texture) -> bool that tells
// the engine a frame is ready, |registrar| what it is called with.
typedef struct _ZestScreenTextures ZestScreenTextures;

ZestScreenTextures* zest_screen_textures_new(FlBinaryMessenger* messenger,
                                             FlTextureRegistrar* registrar);

void zest_screen_textures_free(ZestScreenTextures* self);

#endif  // RUNNER_SCREEN_TEXTURE_H_
