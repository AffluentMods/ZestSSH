//! Android (5.0): a remote screen's picture posted to the Surface of a texture the Flutter engine
//! made for it (a SurfaceProducer, android/app/.../screens/ScreenTextureChannel.kt), the way
//! Windows and Linux draw it as one texture updated in place (screen::texture).
//!
//! The app's Kotlin side hands the Surface over through [attach] (a JNI function), here made an
//! ANativeWindow. The texture's poster thread (screen::texture::Poster) then locks the window's
//! next buffer with the rectangle that changed since the last post; the surface copies back into
//! that buffer what it kept from the buffers before and says what must be drawn (all of it where
//! it can keep nothing), which is copied from the picture, and the buffer is posted. The engine
//! samples the buffer where it is (an AHardwareBuffer the GPU reads): no image is made per frame
//! and nothing is uploaded by Flutter. The engine is told by the surface itself: an image the
//! producer's ImageReader takes schedules a frame.

use std::ffi::c_void;

use super::texture::{Locked, PostTarget, Rect};

/// NDK's ANativeWindow_Buffer.
#[repr(C)]
struct NativeWindowBuffer {
    width: i32,
    height: i32,
    /// Pixels from one row to the next.
    stride: i32,
    format: i32,
    bits: *mut c_void,
    reserved: [u32; 6],
}

/// NDK's ARect.
#[repr(C)]
struct ARect {
    left: i32,
    top: i32,
    right: i32,
    bottom: i32,
}

/// AHARDWAREBUFFER_FORMAT_R8G8B8A8_UNORM (WINDOW_FORMAT_RGBA_8888), and its opaque twin.
const FORMAT_RGBA_8888: i32 = 1;
const FORMAT_RGBX_8888: i32 = 2;

#[link(name = "android")]
unsafe extern "C" {
    fn ANativeWindow_fromSurface(env: *mut c_void, surface: *mut c_void) -> *mut c_void;
    fn ANativeWindow_release(window: *mut c_void);
    fn ANativeWindow_setBuffersGeometry(window: *mut c_void, width: i32, height: i32, format: i32) -> i32;
    fn ANativeWindow_lock(window: *mut c_void, out: *mut NativeWindowBuffer, dirty: *mut ARect) -> i32;
    fn ANativeWindow_unlockAndPost(window: *mut c_void) -> i32;
}

/// An ANativeWindow this side holds a reference to, released when it goes.
struct Window(*mut c_void);

// SAFETY: an ANativeWindow may be used from any thread; only the poster's thread uses this one
// (it is moved there, never shared).
unsafe impl Send for Window {}

impl Drop for Window {
    fn drop(&mut self) {
        // SAFETY: the reference ANativeWindow_fromSurface gave, released once.
        unsafe { ANativeWindow_release(self.0) }
    }
}

impl PostTarget for Window {
    fn set_size(&mut self, width: u32, height: u32) -> bool {
        let (Ok(w), Ok(h)) = (i32::try_from(width), i32::try_from(height)) else { return false };
        // SAFETY: a window this side holds.
        unsafe { ANativeWindow_setBuffersGeometry(self.0, w, h, FORMAT_RGBA_8888) == 0 }
    }

    fn lock(&mut self, dirty: &mut Rect) -> Option<Locked> {
        let mut rect = ARect {
            left: dirty.0 as i32,
            top: dirty.1 as i32,
            right: dirty.2 as i32,
            bottom: dirty.3 as i32,
        };
        let mut out = NativeWindowBuffer { width: 0, height: 0, stride: 0, format: 0, bits: std::ptr::null_mut(), reserved: [0; 6] };
        // SAFETY: a window this side holds; [out] and [rect] live through the call.
        if unsafe { ANativeWindow_lock(self.0, &mut out, &mut rect) } != 0 {
            return None;
        }
        let usable = (out.format == FORMAT_RGBA_8888 || out.format == FORMAT_RGBX_8888)
            && out.width > 0
            && out.height > 0
            && out.stride >= out.width;
        if !usable {
            // Locked all the same: given back as it is (post_to posts whatever it locked).
            return Some(Locked { bits: std::ptr::null_mut(), stride: 0, width: 0, height: 0 });
        }
        *dirty = (
            rect.left.max(0) as u32,
            rect.top.max(0) as u32,
            rect.right.max(0) as u32,
            rect.bottom.max(0) as u32,
        );
        Some(Locked { bits: out.bits.cast(), stride: out.stride as usize * 4, width: out.width as u32, height: out.height as u32 })
    }

    fn post(&mut self) {
        // SAFETY: a window this side holds, locked by [lock].
        unsafe {
            ANativeWindow_unlockAndPost(self.0);
        }
    }
}

/// Texture [id]'s picture is posted to [surface] (an android.view.Surface) from now on, or
/// nowhere where it is null (the surface going). JNI's
/// `ScreenTextureNative.attach(long, Surface): boolean` of the app's Kotlin side: true where the
/// texture takes it.
///
/// # Safety
/// Called by the JVM with its JNIEnv, from a thread attached to it.
#[unsafe(no_mangle)]
pub unsafe extern "system" fn Java_com_affluentlabs_zestssh_screens_ScreenTextureNative_attach(
    env: *mut c_void,
    _class: *mut c_void,
    id: i64,
    surface: *mut c_void,
) -> u8 {
    let Some(texture) = super::texture::get(id as u64) else { return 0 };
    if surface.is_null() {
        texture.attach(None);
        return 1;
    }
    // SAFETY: as the caller promises; [surface] is a Surface the call holds.
    let window = unsafe { ANativeWindow_fromSurface(env, surface) };
    if window.is_null() {
        texture.attach(None);
        return 0;
    }
    u8::from(texture.attach(Some(Box::new(Window(window)))))
}

/// Lets texture [id] go, as the Dart side does when its view goes: for the engine ending with
/// the textures it registered still open (the activity destroyed under a running service), when
/// no Dart code is left to free them. JNI's `ScreenTextureNative.free(long)`. Twice is once.
///
/// # Safety
/// Called by the JVM with its JNIEnv.
#[unsafe(no_mangle)]
pub unsafe extern "system" fn Java_com_affluentlabs_zestssh_screens_ScreenTextureNative_free(
    _env: *mut c_void,
    _class: *mut c_void,
    id: i64,
) {
    super::texture::free(id as u64);
}

/// Ends every screen session (screen::close_all): the engine that opened them is going and the
/// process stays. JNI's `ScreenTextureNative.endSessions(): int`, how many it ended.
///
/// # Safety
/// Called by the JVM with its JNIEnv.
#[unsafe(no_mangle)]
pub unsafe extern "system" fn Java_com_affluentlabs_zestssh_screens_ScreenTextureNative_endSessions(
    _env: *mut c_void,
    _class: *mut c_void,
) -> i32 {
    i32::try_from(super::close_all()).unwrap_or(i32::MAX)
}
