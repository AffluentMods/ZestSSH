#ifndef RUNNER_SCREEN_TEXTURE_MARKS_H_
#define RUNNER_SCREEN_TEXTURE_MARKS_H_

#include <cstdint>

// What Dart tells the engine a screen's frame is ready through
// (screen_texture.cpp): a token for one engine's texture plugin and a function
// of the runner's, handed to Dart in place of the engine's texture registrar
// and the engine's own function. Dart calls the function on its own thread,
// many times a second, with no channel.
//
// A token is never reused, and it goes when its plugin does: the engine's
// registrar is destroyed (its destruction handler) before the engine stops,
// so a frame marked after that, or for a texture the plugin let go, reaches
// nothing and the function says false. Before, Dart held the registrar's own
// address, and a mark after the engine stopped reached freed memory.
namespace screen_texture_marks {

// The engine's own mark of [texture] on [textures] (its texture registrar).
using EngineMark = bool (*)(void* textures, int64_t texture);

// A new token for one engine's [textures], marked through [mark].
int64_t Open(void* textures, EngineMark mark);

// The token goes: no mark through it reaches the engine from now on, and a
// mark under way finishes before this returns.
void Close(int64_t token);

// Whether frames of [texture] may be marked through [token]: yes once it is
// registered with the engine, no before it is unregistered.
void Allow(int64_t token, int64_t texture, bool allowed);

// The function Dart is handed ("mark", with the token as "registrar"): the
// signature of FlutterDesktopTextureRegistrarMarkExternalTextureFrameAvailable.
// False where the token is gone or the texture is not allowed through it.
bool Mark(void* token, int64_t texture);

}  // namespace screen_texture_marks

#endif  // RUNNER_SCREEN_TEXTURE_MARKS_H_
