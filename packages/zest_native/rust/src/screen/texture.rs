//! The picture kept whole for a Flutter engine to draw as one texture updated in place (4.3).
//!
//! The app made one image per changed tile per frame (a texture made on the GPU, drawn, and
//! thrown away a frame or two later), and a screen that changes fast made hundreds a second. A
//! graphics driver that falls over under that churn took the app with it: a remote screen soaked
//! against QEMU's VNC server ended in NVIDIA's driver after about 70 minutes, with Impeller and
//! with Skia. Where the engine takes a texture of its own (a Windows engine's pixel buffer
//! texture), the picture goes here instead: Dart copies each frame's tiles into [Shared], the
//! engine is told a frame is ready, and on its raster thread it asks [lend] for the pixels and
//! copies them into the one texture it keeps for this picture. No texture is made per frame.
//!
//! Two buffers, so that nothing waits on the other side: Dart writes [Shared] under a short lock,
//! and [lend] copies what changed since it last lent into [Lent], which only the engine's raster
//! thread touches and which stays as it is until the engine is done reading it (it lends again,
//! on the same thread, only after that). A texture lent is kept alive until the engine says it is
//! done with it, so freeing it meanwhile frees nothing the engine reads.

use std::cell::UnsafeCell;
use std::collections::HashMap;
use std::ffi::c_void;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex, OnceLock};

/// What a Windows engine's pixel buffer texture asks for (flutter_texture_registrar.h's
/// FlutterDesktopPixelBuffer): the pixels (RGBA, rows one after the other), their size, and what
/// to call once the engine has copied them.
#[repr(C)]
pub struct PixelBuffer {
    pub buffer: *const u8,
    pub width: usize,
    pub height: usize,
    pub release_callback: Option<unsafe extern "C" fn(*mut c_void)>,
    pub release_context: *mut c_void,
}

/// The side Dart writes.
struct Shared {
    rgba: Vec<u8>,
    width: u32,
    height: u32,
    /// What changed since the engine last copied: left, top, right, bottom (None: nothing).
    changed: Option<(u32, u32, u32, u32)>,
}

/// The side the engine reads, on its raster thread only.
struct Lent {
    rgba: Vec<u8>,
    width: u32,
    height: u32,
    out: PixelBuffer,
}

pub struct Texture {
    shared: Mutex<Shared>,
    lent: UnsafeCell<Lent>,
}

// SAFETY: [Shared] is behind its mutex. [Lent] is touched only by [lend], which a texture's
// engine calls on its one raster thread, and read by that engine between a lend and its release,
// before it lends again.
unsafe impl Sync for Texture {}
unsafe impl Send for Texture {}

/// Ours: the most pixels a side (as a picture's; a larger frame is refused).
const MAX_SIDE: u32 = 1 << 15;

impl Texture {
    fn new() -> Self {
        Self {
            shared: Mutex::new(Shared { rgba: Vec::new(), width: 0, height: 0, changed: None }),
            lent: UnsafeCell::new(Lent {
                rgba: Vec::new(),
                width: 0,
                height: 0,
                out: PixelBuffer {
                    buffer: std::ptr::null(),
                    width: 0,
                    height: 0,
                    release_callback: None,
                    release_context: std::ptr::null_mut(),
                },
            }),
        }
    }

    fn shared(&self) -> std::sync::MutexGuard<'_, Shared> {
        self.shared.lock().unwrap_or_else(|poisoned| poisoned.into_inner())
    }

    /// One tile of a frame of [width] by [height]: [w] by [h] pixels (RGBA, rows one after the
    /// other) at [x], [y]. A frame of another size first makes the picture that size, black.
    /// False where the tile is not inside such a frame or its pixels are too few.
    pub fn put(&self, width: u32, height: u32, x: u32, y: u32, w: u32, h: u32, pixels: &[u8]) -> bool {
        if width == 0 || height == 0 || width > MAX_SIDE || height > MAX_SIDE {
            return false;
        }
        if w == 0 || h == 0 || x.checked_add(w).is_none_or(|r| r > width) || y.checked_add(h).is_none_or(|b| b > height) {
            return false;
        }
        let row = w as usize * 4;
        if pixels.len() < row * h as usize {
            return false;
        }
        let mut s = self.shared();
        if s.width != width || s.height != height {
            let mut rgba = vec![0u8; width as usize * height as usize * 4];
            for px in rgba.chunks_exact_mut(4) {
                px[3] = 255;
            }
            *s = Shared { rgba, width, height, changed: Some((0, 0, width, height)) };
        }
        let stride = width as usize * 4;
        for r in 0..h as usize {
            let at = (y as usize + r) * stride + x as usize * 4;
            s.rgba[at..at + row].copy_from_slice(&pixels[r * row..(r + 1) * row]);
        }
        s.changed = Some(match s.changed {
            None => (x, y, x + w, y + h),
            Some((l, t, r, b)) => (l.min(x), t.min(y), r.max(x + w), b.max(y + h)),
        });
        true
    }

    /// No picture: the engine is lent nothing until a frame comes, and the memory goes.
    pub fn clear(&self) {
        *self.shared() = Shared { rgba: Vec::new(), width: 0, height: 0, changed: None };
    }

    /// The pixels for the engine, brought up to date; null where there is no picture. [keep] is
    /// this texture's own reference, handed back through the release callback.
    ///
    /// # Safety
    /// Called on one thread only (the engine's raster thread), and not again before the engine
    /// is done with what the last call returned.
    unsafe fn lend(&self, keep: Arc<Texture>) -> *const PixelBuffer {
        // SAFETY: as the caller promises, nothing else touches the lent side now.
        let lent = unsafe { &mut *self.lent.get() };
        {
            let mut s = self.shared();
            if s.width == 0 || s.height == 0 {
                return std::ptr::null();
            }
            if lent.width != s.width || lent.height != s.height {
                lent.rgba.clone_from(&s.rgba);
                lent.width = s.width;
                lent.height = s.height;
            } else if let Some((l, t, r, b)) = s.changed {
                let stride = s.width as usize * 4;
                let (from, to) = (l as usize * 4, r as usize * 4);
                for row in t as usize..b as usize {
                    let at = row * stride;
                    lent.rgba[at + from..at + to].copy_from_slice(&s.rgba[at + from..at + to]);
                }
            }
            s.changed = None;
        }
        lent.out = PixelBuffer {
            buffer: lent.rgba.as_ptr(),
            width: lent.width as usize,
            height: lent.height as usize,
            release_callback: Some(release),
            release_context: Arc::into_raw(keep).cast_mut().cast(),
        };
        &lent.out
    }

    /// The picture's size (tests).
    #[cfg(test)]
    pub fn size(&self) -> (u32, u32) {
        let s = self.shared();
        (s.width, s.height)
    }
}

/// The engine is done with what [lend] returned: the texture's reference it held goes.
unsafe extern "C" fn release(context: *mut c_void) {
    if !context.is_null() {
        // SAFETY: [lend] made [context] with Arc::into_raw, and the engine releases it once.
        drop(unsafe { Arc::from_raw(context.cast::<Texture>().cast_const()) });
    }
}

fn textures() -> &'static Mutex<HashMap<u64, Arc<Texture>>> {
    static TEXTURES: OnceLock<Mutex<HashMap<u64, Arc<Texture>>>> = OnceLock::new();
    TEXTURES.get_or_init(Default::default)
}

fn registry() -> std::sync::MutexGuard<'static, HashMap<u64, Arc<Texture>>> {
    textures().lock().unwrap_or_else(|poisoned| poisoned.into_inner())
}

static NEXT: AtomicU64 = AtomicU64::new(1);

/// Ours: the textures that may be open at once (a session's picture in a tab and in windows of
/// its own, several sessions).
pub const MAX_TEXTURES: usize = 64;

/// A new texture with no picture: its number (from 1), or 0 where [MAX_TEXTURES] are open.
pub fn open() -> u64 {
    let mut all = registry();
    if all.len() >= MAX_TEXTURES {
        return 0;
    }
    let id = NEXT.fetch_add(1, Ordering::Relaxed);
    all.insert(id, Arc::new(Texture::new()));
    id
}

/// Lets texture [id] go. An engine that is reading it keeps what it reads until it is done.
pub fn free(id: u64) {
    registry().remove(&id);
}

pub fn get(id: u64) -> Option<Arc<Texture>> {
    registry().get(&id).cloned()
}

/// What a Windows engine's pixel buffer texture calls on its raster thread, [user_data] the
/// texture's number (the size it is drawn at is not needed: the picture is lent at its own).
/// Null where there is no such texture or no picture in it: the engine then draws what it had.
///
/// # Safety
/// For one engine's raster thread, as [Texture::lend].
pub unsafe extern "C" fn pixel_buffer(_width: usize, _height: usize, user_data: *mut c_void) -> *const PixelBuffer {
    let Some(texture) = get(user_data as u64) else { return std::ptr::null() };
    // SAFETY: as the caller promises.
    unsafe { texture.lend(Arc::clone(&texture)) }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn lend(id: u64) -> Option<(Vec<u8>, usize, usize)> {
        // SAFETY: one thread, released before the next call.
        let p = unsafe { pixel_buffer(0, 0, id as *mut c_void) };
        if p.is_null() {
            return None;
        }
        // SAFETY: lent until released below.
        let b = unsafe { &*p };
        let pixels = unsafe { std::slice::from_raw_parts(b.buffer, b.width * b.height * 4) }.to_vec();
        let out = (pixels, b.width, b.height);
        // SAFETY: the engine's release, once.
        unsafe { (b.release_callback.unwrap())(b.release_context) };
        Some(out)
    }

    fn tile(w: u32, h: u32, v: u8) -> Vec<u8> {
        [v, v, v, 255].repeat((w * h) as usize)
    }

    #[test]
    fn nothing_is_lent_before_a_frame_and_after_clear() {
        let id = open();
        assert!(lend(id).is_none());
        let t = get(id).unwrap();
        assert!(t.put(4, 2, 0, 0, 4, 2, &tile(4, 2, 9)));
        assert!(lend(id).is_some());
        t.clear();
        assert!(lend(id).is_none());
        free(id);
        assert!(lend(id).is_none(), "a freed texture is lent nothing");
    }

    #[test]
    fn a_frame_of_a_new_size_starts_black_and_tiles_land_where_they_go() {
        let id = open();
        let t = get(id).unwrap();
        assert!(t.put(4, 3, 2, 1, 2, 2, &tile(2, 2, 7)));
        let (px, w, h) = lend(id).unwrap();
        assert_eq!((w, h), (4, 3));
        let at = |x: usize, y: usize| px[(y * 4 + x) * 4];
        assert_eq!(at(0, 0), 0, "the rest is black");
        assert_eq!(px[3], 255);
        assert_eq!((at(2, 1), at(3, 2), at(1, 1)), (7, 7, 0));
        free(id);
    }

    #[test]
    fn only_what_changed_is_copied_again_and_the_lent_pixels_stay_whole() {
        let id = open();
        let t = get(id).unwrap();
        assert!(t.put(4, 4, 0, 0, 4, 4, &tile(4, 4, 1)));
        lend(id).unwrap();
        assert!(t.put(4, 4, 1, 1, 1, 1, &tile(1, 1, 5)));
        let (px, ..) = lend(id).unwrap();
        let at = |x: usize, y: usize| px[(y * 4 + x) * 4];
        assert_eq!((at(1, 1), at(0, 0), at(3, 3)), (5, 1, 1));
        // Nothing changed: lent as it was.
        let (again, ..) = lend(id).unwrap();
        assert_eq!(again, px);
        free(id);
    }

    #[test]
    fn a_size_change_is_lent_whole() {
        let id = open();
        let t = get(id).unwrap();
        assert!(t.put(2, 2, 0, 0, 2, 2, &tile(2, 2, 3)));
        lend(id).unwrap();
        assert!(t.put(3, 1, 0, 0, 3, 1, &tile(3, 1, 4)));
        let (px, w, h) = lend(id).unwrap();
        assert_eq!((w, h, px.len()), (3, 1, 12));
        assert!(px.chunks(4).all(|p| p == [4, 4, 4, 255]));
        free(id);
    }

    #[test]
    fn a_tile_outside_its_frame_or_short_of_pixels_is_refused() {
        let id = open();
        let t = get(id).unwrap();
        assert!(!t.put(4, 4, 3, 0, 2, 1, &tile(2, 1, 1)), "past the right edge");
        assert!(!t.put(4, 4, 0, 3, 1, 2, &tile(1, 2, 1)), "past the bottom");
        assert!(!t.put(4, 4, 0, 0, 2, 2, &tile(1, 1, 1)), "too few pixels");
        assert!(!t.put(0, 4, 0, 0, 1, 1, &tile(1, 1, 1)), "no frame");
        assert!(!t.put(4, 4, u32::MAX, 0, 2, 1, &tile(2, 1, 1)), "a place that overflows");
        assert_eq!(t.size(), (0, 0), "nothing was made of them");
        free(id);
    }

    #[test]
    fn what_the_engine_reads_outlives_a_free_until_it_is_released() {
        let id = open();
        let t = get(id).unwrap();
        assert!(t.put(2, 1, 0, 0, 2, 1, &tile(2, 1, 6)));
        drop(t);
        // SAFETY: one thread; released below.
        let p = unsafe { pixel_buffer(0, 0, id as *mut c_void) };
        assert!(!p.is_null());
        free(id);
        assert!(get(id).is_none());
        // SAFETY: still lent: the texture is kept by the engine's reference.
        let b = unsafe { &*p };
        let px = unsafe { std::slice::from_raw_parts(b.buffer, 8) };
        assert_eq!(px, [6, 6, 6, 255, 6, 6, 6, 255]);
        unsafe { (b.release_callback.unwrap())(b.release_context) };
    }
}
