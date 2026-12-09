#ifndef RUNNER_SCREEN_TEXTURE_H_
#define RUNNER_SCREEN_TEXTURE_H_

#include <flutter/flutter_engine.h>

// Remote screens (4.3): a remote picture drawn as one texture the engine keeps
// and updates in place, instead of an image per changed tile per frame.
//
// The app made hundreds of GPU textures a second for a screen that changes
// fast, and a graphics driver that fell over under that took the app with it
// (NVIDIA's, soaked against QEMU's VNC server). Here a texture is a pixel
// buffer texture whose callback is the Rust library's
// (zest_texture_pixel_buffer, given by Dart as an address with the texture's
// number): the engine copies the picture into its one texture when Dart says
// a frame is ready, and Dart says so straight through a C function of the
// runner's (screen_texture_marks.h: "mark", its address, with "registrar" a
// token for the engine's plugin, not the engine's registrar), not through a
// channel each frame. The token goes before the engine stops, so a frame
// marked after that reaches nothing.
//
// Channel "zestssh/screen_texture", one per engine (the main window's and
// each window of its own):
//   register {callback: int, data: int} -> {texture, registrar, mark} | null
//   unregister {texture: int} -> null
void RegisterScreenTexture(flutter::FlutterEngine* engine);

#endif  // RUNNER_SCREEN_TEXTURE_H_
