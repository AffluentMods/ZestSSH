// Remote screens (4.0): the C functions of rust/src/lib.rs's zest_screen_* family, used through
// RustScreenNative (screen_native.dart). They are in the library only when it is built with the
// feature "vnc" or "rdp" (hook/build.dart, cargo_features from the app's pubspec); a @Native
// function is looked up on its first call, so a build without them fails only if one is called.
@DefaultAsset('package:zest_native/src/bindings.dart')
library;

import 'dart:ffi';

import 'package:ffi/ffi.dart';

/// The callback Rust calls from the session's thread: (session, kind, a, data, len).
typedef ScreenCallbackC = Void Function(Uint64, Uint32, Int64, Pointer<Uint8>, Size);

@Native<Uint64 Function(Pointer<Utf8>, Pointer<NativeFunction<ScreenCallbackC>>)>(symbol: 'zest_screen_open')
external int zestScreenOpenC(Pointer<Utf8> request, Pointer<NativeFunction<ScreenCallbackC>> callback);

@Native<Uint64 Function(Uint64, Pointer<Uint8>, Size)>(symbol: 'zest_screen_feed', isLeaf: true)
external int zestScreenFeedC(int handle, Pointer<Uint8> data, int len);

@Native<Void Function(Uint64)>(symbol: 'zest_screen_feed_end', isLeaf: true)
external void zestScreenFeedEndC(int handle);

/// The channel failed: reason 1 (the SSH connection or channel) or 2 (the network), a UTF-8 message.
@Native<Void Function(Uint64, Uint32, Pointer<Uint8>, Size)>(symbol: 'zest_screen_feed_fail', isLeaf: true)
external void zestScreenFeedFailC(int handle, int reason, Pointer<Uint8> message, int len);

@Native<Void Function(Uint64)>(symbol: 'zest_screen_pause', isLeaf: true)
external void zestScreenPauseC(int handle);

@Native<Void Function(Uint64)>(symbol: 'zest_screen_resume', isLeaf: true)
external void zestScreenResumeC(int handle);

@Native<Void Function(Uint64, Uint32, Uint32, Uint32)>(symbol: 'zest_screen_pointer', isLeaf: true)
external void zestScreenPointerC(int handle, int x, int y, int buttons);

/// The mouse moved by (dx, dy) with these buttons down: relative mouse (4.0).
@Native<Void Function(Uint64, Int32, Int32, Uint32)>(symbol: 'zest_screen_pointer_relative', isLeaf: true)
external void zestScreenPointerRelativeC(int handle, int dx, int dy, int buttons);

@Native<Void Function(Uint64, Uint32, Uint32, Uint32)>(symbol: 'zest_screen_key', isLeaf: true)
external void zestScreenKeyC(int handle, int keysym, int scancode, int down);

/// Text for the remote clipboard (UTF-8).
@Native<Void Function(Uint64, Pointer<Uint8>, Size)>(symbol: 'zest_screen_clipboard', isLeaf: true)
external void zestScreenClipboardC(int handle, Pointer<Uint8> text, int len);

/// Whether the clipboard is shared with the remote from now on (RDP's clipboard channel).
@Native<Void Function(Uint64, Int32)>(symbol: 'zest_screen_clipboard_share', isLeaf: true)
external void zestScreenClipboardShareC(int handle, int on);

/// Whether the remote's sound is played from now on (RDP's sound channel).
@Native<Void Function(Uint64, Int32)>(symbol: 'zest_screen_sound', isLeaf: true)
external void zestScreenSoundC(int handle, int on);

@Native<Void Function(Uint64, Uint32, Uint32)>(symbol: 'zest_screen_resize', isLeaf: true)
external void zestScreenResizeC(int handle, int width, int height);

/// The remote's displays from now on: UTF-8 JSON, a list of displays (4.0). 0, or -1
/// where the JSON is not such a list.
@Native<Int32 Function(Uint64, Pointer<Uint8>, Size)>(symbol: 'zest_screen_displays', isLeaf: true)
external int zestScreenDisplaysC(int handle, Pointer<Uint8> json, int len);

/// What the session's own reader takes from now on: a rectangle of the picture, or all of it
/// (a width or height of 0).
@Native<Void Function(Uint64, Uint32, Uint32, Uint32, Uint32)>(symbol: 'zest_screen_show', isLeaf: true)
external void zestScreenShowC(int handle, int x, int y, int width, int height);

/// A view on a rectangle of a session's picture: its number, or 0.
@Native<Uint32 Function(Uint64, Uint32, Uint32, Uint32, Uint32, Uint32)>(symbol: 'zest_screen_view_open', isLeaf: true)
external int zestScreenViewOpenC(int handle, int x, int y, int width, int height, int divide);

@Native<Pointer<ScreenFramePacketC> Function(Uint64, Uint32)>(symbol: 'zest_screen_view_take_frame', isLeaf: true)
external Pointer<ScreenFramePacketC> zestScreenViewTakeFrameC(int handle, int view);

@Native<Int32 Function(Uint64, Uint32)>(symbol: 'zest_screen_view_alive', isLeaf: true)
external int zestScreenViewAliveC(int handle, int view);

@Native<Void Function(Uint64, Uint32)>(symbol: 'zest_screen_view_close', isLeaf: true)
external void zestScreenViewCloseC(int handle, int view);

/// A view that is [owner]'s (a number other than 0 its opener picks, a window's): its number, or 0.
@Native<Uint32 Function(Uint64, Uint64, Uint32, Uint32, Uint32, Uint32, Uint32)>(symbol: 'zest_screen_view_open_owned', isLeaf: true)
external int zestScreenViewOpenOwnedC(int handle, int owner, int x, int y, int width, int height, int divide);

/// Closes a view where it is [owner]'s; nothing where that number is another's now.
@Native<Void Function(Uint64, Uint32, Uint64)>(symbol: 'zest_screen_view_close_owned', isLeaf: true)
external void zestScreenViewCloseOwnedC(int handle, int view, int owner);

/// Closes every view of the session that [owner] opened: how many.
@Native<Uint32 Function(Uint64, Uint64)>(symbol: 'zest_screen_views_close', isLeaf: true)
external int zestScreenViewsCloseC(int handle, int owner);

/// How many views the session has open.
@Native<Uint32 Function(Uint64)>(symbol: 'zest_screen_views_open', isLeaf: true)
external int zestScreenViewsOpenC(int handle);

@Native<Void Function(Uint64)>(symbol: 'zest_screen_full_refresh', isLeaf: true)
external void zestScreenFullRefreshC(int handle);

@Native<Pointer<ScreenFramePacketC> Function(Uint64)>(symbol: 'zest_screen_take_frame', isLeaf: true)
external Pointer<ScreenFramePacketC> zestScreenTakeFrameC(int handle);

@Native<Void Function(Pointer<ScreenFramePacketC>)>(symbol: 'zest_screen_free_frame', isLeaf: true)
external void zestScreenFreeFrameC(Pointer<ScreenFramePacketC> packet);

@Native<Void Function(Pointer<Uint8>, Size)>(symbol: 'zest_screen_free_bytes', isLeaf: true)
external void zestScreenFreeBytesC(Pointer<Uint8> data, int len);

@Native<Int64 Function()>(symbol: 'zest_screen_now_us', isLeaf: true)
external int zestScreenNowUsC();

/// Joins the session's thread: can wait for it to finish its last step.
@Native<Void Function(Uint64)>(symbol: 'zest_screen_close')
external void zestScreenCloseC(int handle);

/// Nothing calls the session's callback from now on: returns once no call to it is under way
/// (rust/src/callback.rs), so the callable may then be closed.
@Native<Void Function(Uint64)>(symbol: 'zest_screen_release')
external void zestScreenReleaseC(int handle);

/// A NativeFinalizer's: the isolate that made the session's callback is gone ([token] is its
/// handle). Nothing calls the callback again, and the session ends.
@Native<Void Function(Pointer<Void>)>(symbol: 'zest_screen_forget')
external void zestScreenForgetC(Pointer<Void> token);

/// A texture a Flutter engine draws a picture from, updated in place (4.3, rust/src/screen/texture.rs):
/// its number, or 0.
@Native<Uint64 Function()>(symbol: 'zest_texture_open', isLeaf: true)
external int zestTextureOpenC();

/// One tile of a frame into a texture: 1 where it was taken.
@Native<Int32 Function(Uint64, Uint32, Uint32, Uint32, Uint32, Uint32, Uint32, Pointer<Uint8>, Size)>(
  symbol: 'zest_texture_put',
  isLeaf: true,
)
external int zestTexturePutC(int id, int width, int height, int x, int y, int w, int h, Pointer<Uint8> pixels, int len);

@Native<Void Function(Uint64)>(symbol: 'zest_texture_clear', isLeaf: true)
external void zestTextureClearC(int id);

@Native<Void Function(Uint64)>(symbol: 'zest_texture_free', isLeaf: true)
external void zestTextureFreeC(int id);

/// A Windows engine's pixel buffer texture callback (size_t width, size_t height, void* user_data).
typedef TexturePixelBufferC = Pointer<Void> Function(Size, Size, Pointer<Void>);

@Native<TexturePixelBufferC>(symbol: 'zest_texture_pixel_buffer')
external Pointer<Void> zestTexturePixelBufferC(int width, int height, Pointer<Void> userData);

/// The times a texture's picture went into what the engine draws (a lend, a buffer written, a post).
@Native<Uint64 Function(Uint64)>(symbol: 'zest_texture_shown', isLeaf: true)
external int zestTextureShownC(int id);

/// 1 where something of a texture's picture was tried to be taken and is still owed.
@Native<Int32 Function(Uint64)>(symbol: 'zest_texture_waiting', isLeaf: true)
external int zestTextureWaitingC(int id);

/// Why a texture's picture last could not go into what the engine draws (0: it always could).
@Native<Uint32 Function(Uint64)>(symbol: 'zest_texture_fault', isLeaf: true)
external int zestTextureFaultC(int id);

/// A frame is in: posted to the texture's surface (Android, 5.0). 1 where it will be.
@Native<Int32 Function(Uint64)>(symbol: 'zest_texture_post', isLeaf: true)
external int zestTexturePostC(int id);

/// The picture's size (iOS's and macOS's runners): (id, width out, height out), 1 where there is one.
typedef TextureSizeC = Int32 Function(Uint64, Pointer<Uint32>, Pointer<Uint32>);

@Native<TextureSizeC>(symbol: 'zest_texture_size')
external int zestTextureSizeC(int id, Pointer<Uint32> width, Pointer<Uint32> height);

/// The picture into a runner's buffer (iOS and macOS): (id, slot, pixels, stride, width, height,
/// fresh), 1 written, 0 no picture, -1 another size, -2 refused.
typedef TextureWriteC = Int32 Function(Uint64, Uint32, Pointer<Uint8>, Size, Uint32, Uint32, Uint8);

@Native<TextureWriteC>(symbol: 'zest_texture_write')
external int zestTextureWriteC(int id, int slot, Pointer<Uint8> dst, int stride, int width, int height, int fresh);

/// rust/src/screen/framebuffer.rs FrameTile.
final class ScreenFrameTileC extends Struct {
  @Uint32()
  external int x;
  @Uint32()
  external int y;
  @Uint32()
  external int width;
  @Uint32()
  external int height;
  @Uint64()
  external int offset;
}

/// rust/src/screen/framebuffer.rs FramePacket.
final class ScreenFramePacketC extends Struct {
  @Uint64()
  external int seq;
  @Uint32()
  external int width;
  @Uint32()
  external int height;
  @Uint32()
  external int tileCount;
  @Uint32()
  external int updates;
  external Pointer<ScreenFrameTileC> tiles;
  external Pointer<Uint8> pixels;
  @Uint64()
  external int pixelsLen;
  @Int64()
  external int firstChangeUs;
  @Int64()
  external int lastDoneUs;
  @Int64()
  external int takenUs;
}
