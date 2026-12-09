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
//! and [lend] copies what changed since it last lent into [Lent], which stays as it is until the
//! engine is done reading it: a lend while it is out gives nothing (the engine draws what it had),
//! so a second engine, a release that comes late or a texture registered twice never writes what
//! an engine reads. A texture lent is kept alive until the engine says it is done with it, so
//! freeing it meanwhile frees nothing the engine reads.
//!
//! Phones and Macs (5.0) draw the same picture another way each, from the same [Shared] side.
//! Android's engine shows what is posted to the Surface of a texture it made (a SurfaceProducer):
//! a thread of the texture's own ([Poster]) locks that surface's next buffer with the rectangle
//! that changed since the last post, copies what the surface says must be drawn, and posts it
//! (screen/texture_android.rs). iOS's and macOS's engines copy a pixel buffer on their raster
//! thread: the runner keeps a few buffers that take turns, and [Texture::write] copies into the
//! one asked for only what it lacks since it was last written, its red and blue swapped (BGRA).
//! Each consumer has its own record of what changed ([Shared]); a tile put marks it in all.

use std::cell::UnsafeCell;
use std::collections::HashMap;
use std::ffi::c_void;
use std::sync::atomic::{AtomicBool, AtomicU32, AtomicU64, Ordering};
use std::sync::{Arc, Condvar, Mutex, OnceLock};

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

/// A rectangle of the picture: left, top, right, bottom (the right and bottom edges not in it).
pub type Rect = (u32, u32, u32, u32);

/// The smallest rectangle holding [a] (None: nothing) and [b].
pub fn union(a: Option<Rect>, b: Rect) -> Rect {
    match a {
        None => b,
        Some((l, t, r, bo)) => (l.min(b.0), t.min(b.1), r.max(b.2), bo.max(b.3)),
    }
}

/// Whether [outer] holds all of [inner].
pub fn contains(outer: Rect, inner: Rect) -> bool {
    outer.0 <= inner.0 && outer.1 <= inner.1 && outer.2 >= inner.2 && outer.3 >= inner.3
}

/// [r] cut to a picture of [width] by [height]; None where nothing of it is left.
pub fn clip(r: Rect, width: u32, height: u32) -> Option<Rect> {
    let (l, t, rr, b) = (r.0.min(width), r.1.min(height), r.2.min(width), r.3.min(height));
    (l < rr && t < b).then_some((l, t, rr, b))
}

/// Copies rectangle [r] of [src] (RGBA, [width] pixels a row, rows one after the other) to the
/// same place in [dst], whose rows are [stride] bytes apart. [bgra] swaps red and blue as it goes
/// (a CVPixelBuffer's order). Rows [dst] is too short for are left out.
pub fn copy_rect(src: &[u8], width: u32, r: Rect, dst: &mut [u8], stride: usize, bgra: bool) {
    let (l, t, rr, b) = r;
    let src_stride = width as usize * 4;
    let (from, to) = (l as usize * 4, rr as usize * 4);
    for row in t as usize..b as usize {
        let (s_at, d_at) = (row * src_stride, row * stride);
        if d_at + to > dst.len() || s_at + to > src.len() {
            break;
        }
        let (s_row, d_row) = (&src[s_at + from..s_at + to], &mut dst[d_at + from..d_at + to]);
        if bgra {
            for (d, s) in d_row.chunks_exact_mut(4).zip(s_row.chunks_exact(4)) {
                d.copy_from_slice(&[s[2], s[1], s[0], s[3]]);
            }
        } else {
            d_row.copy_from_slice(s_row);
        }
    }
}

/// The most buffers a runner that copies the picture into buffers of its own lets take turns
/// (iOS and macOS take three: one shown, one the GPU may still read, one written).
pub const SLOTS: usize = 4;

/// The side Dart writes.
struct Shared {
    rgba: Vec<u8>,
    width: u32,
    height: u32,
    /// What changed since the engine last copied (None: nothing): Windows' and Linux's lend.
    changed: Option<Rect>,
    /// What changed since the last post: Android's surface.
    posted: Option<Rect>,
    /// What each of the runner's buffers lacks since it was last written: iOS and macOS.
    stale: [Option<Rect>; SLOTS],
}

impl Shared {
    fn empty() -> Self {
        Self { rgba: Vec::new(), width: 0, height: 0, changed: None, posted: None, stale: [None; SLOTS] }
    }

    /// [r] changed, for every consumer.
    fn mark(&mut self, r: Rect) {
        self.changed = Some(union(self.changed, r));
        self.posted = Some(union(self.posted, r));
        for s in &mut self.stale {
            *s = Some(union(*s, r));
        }
    }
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
    poster: Poster,
    /// The times the picture went into what the engine draws: a lend, a buffer written, a post.
    shown: AtomicU64,
    /// Why it last could not ([fault]).
    fault: AtomicU32,
    /// A runner asked for the picture's size to write a buffer, and has written none since.
    asked: AtomicBool,
    /// [Lent] is out: [Texture::lend] returned it and the engine has not released it yet. While
    /// set, another lend gives nothing (the engine draws what it had), so the buffer an engine
    /// reads is never written or moved under it, whoever asks.
    lending: AtomicBool,
}

/// Why a texture last could not give its picture to what the engine draws ([Texture::fault]).
pub mod fault {
    pub const NONE: u32 = 0;
    /// The surface took no buffers of the picture's size.
    pub const SIZE: u32 = 1;
    /// The surface gave no buffer to draw into.
    pub const LOCK: u32 = 2;
    /// The surface's buffer was of another size or shape than asked for.
    pub const BUFFER: u32 = 3;
    /// The runner's buffer was refused (no such slot, too small for the picture).
    pub const REFUSED: u32 = 4;
    /// The runner asked for the picture's size and wrote no buffer (it could make or lock none).
    pub const NOT_WRITTEN: u32 = 5;
    /// The thread that posts to the surface could not be started.
    pub const THREAD: u32 = 6;
}

// SAFETY: [Shared] is behind its mutex. [Lent] is touched only by [Texture::lend], and only by
// the one call that set [Texture::lending]; the engine it was lent to reads it until the release
// callback clears that flag. A lend meanwhile (a second engine, a release that comes late, the
// texture registered twice) gives nothing and touches nothing.
unsafe impl Sync for Texture {}
unsafe impl Send for Texture {}

/// Ours: the most pixels a side (as a picture's; a larger frame is refused).
const MAX_SIDE: u32 = 1 << 15;

/// Ours: the most pixels a picture (256 MiB of them; the engines stop far below, at four displays
/// of 8,294,400 pixels). A larger frame is refused whatever its sides.
const MAX_PIXELS: u64 = 1 << 26;

impl Texture {
    fn new() -> Self {
        Self {
            shared: Mutex::new(Shared::empty()),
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
            poster: Poster::default(),
            shown: AtomicU64::new(0),
            fault: AtomicU32::new(fault::NONE),
            asked: AtomicBool::new(false),
            lending: AtomicBool::new(false),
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
        if u64::from(width) * u64::from(height) > MAX_PIXELS {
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
            *s = Shared { rgba, width, height, ..Shared::empty() };
            s.mark((0, 0, width, height));
        }
        let stride = width as usize * 4;
        for r in 0..h as usize {
            let at = (y as usize + r) * stride + x as usize * 4;
            s.rgba[at..at + row].copy_from_slice(&pixels[r * row..(r + 1) * row]);
        }
        s.mark((x, y, x + w, y + h));
        true
    }

    /// No picture: the engine is lent nothing until a frame comes, and the memory goes.
    pub fn clear(&self) {
        *self.shared() = Shared::empty();
    }

    /// The picture's size (0 by 0: none).
    pub fn size(&self) -> (u32, u32) {
        let s = self.shared();
        (s.width, s.height)
    }

    /// The picture's size for a runner about to write one of its buffers (iOS and macOS, on the
    /// engine's raster thread; [Self::write] follows). Where there is a picture the ask is
    /// remembered until a buffer is written: a runner that asks and writes none could make or
    /// lock no buffer, which [Self::waiting] then says.
    pub fn size_to_write(&self) -> (u32, u32) {
        let size = self.size();
        if size.0 > 0 && size.1 > 0 && self.asked.swap(true, Ordering::AcqRel) {
            self.fault.store(fault::NOT_WRITTEN, Ordering::Release);
        }
        size
    }

    /// The times the picture went into what the engine draws so far: a lend to a pixel buffer
    /// texture, a runner's buffer written, a post to a surface.
    pub fn shown(&self) -> u64 {
        self.shown.load(Ordering::Acquire)
    }

    /// Why the picture last could not go into what the engine draws ([fault]; 0: it always
    /// could).
    pub fn fault(&self) -> u32 {
        self.fault.load(Ordering::Acquire)
    }

    /// Whether something of the picture was tried to be taken and is still owed: a surface is
    /// attached and not all that changed was posted to it, or a runner asked for the size and
    /// has written no buffer since. For a moment that is every frame's way; while [Self::shown]
    /// stands still it is a picture that does not reach the screen. A texture nothing asks for
    /// (its view is not drawn) is never waiting.
    pub fn waiting(&self) -> bool {
        if self.asked.load(Ordering::Acquire) {
            return true;
        }
        if !self.poster().attached {
            return false;
        }
        let s = self.shared();
        s.width > 0 && s.height > 0 && s.posted.is_some()
    }

    /// Into the runner's buffer [slot] (one of [SLOTS]; iOS's and macOS's pixel buffers), of
    /// [width] by [height] pixels, rows [stride] bytes apart, BGRA: what it lacks since it was
    /// last written, or all of it where it is [fresh] (just made). Called on the engine's raster
    /// thread, the buffer locked for the CPU.
    pub fn write(&self, slot: usize, dst: &mut [u8], stride: usize, width: u32, height: u32, fresh: bool) -> Wrote {
        let mut s = self.shared();
        if s.width == 0 || s.height == 0 {
            self.asked.store(false, Ordering::Release);
            return Wrote::NoPicture;
        }
        if (width, height) != (s.width, s.height) {
            // The runner asks for the size again: nothing is owed for this ask.
            self.asked.store(false, Ordering::Release);
            return Wrote::OtherSize;
        }
        let row = width as usize * 4;
        if slot >= SLOTS || stride < row || dst.len() < stride * (height as usize - 1) + row {
            // Still owed: the ask stays.
            self.fault.store(fault::REFUSED, Ordering::Release);
            return Wrote::Refused;
        }
        let lacks = if fresh { Some((0, 0, width, height)) } else { s.stale[slot] };
        if let Some(r) = lacks {
            copy_rect(&s.rgba, width, r, dst, stride, true);
        }
        s.stale[slot] = None;
        self.asked.store(false, Ordering::Release);
        self.shown.fetch_add(1, Ordering::AcqRel);
        Wrote::Written
    }

    /// One post to [target] (Android's surface): what changed since the last, into its next
    /// buffer, at the picture's size ([size] is what the target was last told; 0 by 0 for
    /// nothing). Nothing where nothing changed.
    pub fn post_to(&self, target: &mut dyn PostTarget, size: &mut (u32, u32)) -> Posted {
        let (w, h, want) = {
            let s = self.shared();
            match s.posted {
                Some(r) if s.width > 0 && s.height > 0 => (s.width, s.height, r),
                _ => return Posted::Nothing,
            }
        };
        if *size != (w, h) {
            if !target.set_size(w, h) {
                *size = (0, 0);
                self.fault.store(fault::SIZE, Ordering::Release);
                return Posted::Failed;
            }
            *size = (w, h);
        }
        let mut dirty = want;
        let Some(buffer) = target.lock(&mut dirty) else {
            self.fault.store(fault::LOCK, Ordering::Release);
            return Posted::Failed;
        };
        let mut drawn = false;
        {
            let mut s = self.shared();
            let row = w as usize * 4;
            let fits = (s.width, s.height) == (w, h) && (buffer.width, buffer.height) == (w, h);
            if fits && buffer.stride >= row && !buffer.bits.is_null() {
                if let Some(d) = clip(dirty, w, h) {
                    // SAFETY: the target lent this buffer, [buffer.stride] bytes a row for its
                    // rows, until it is posted below; nothing else writes it meanwhile.
                    let dst = unsafe { std::slice::from_raw_parts_mut(buffer.bits, buffer.stride * (h as usize - 1) + row) };
                    copy_rect(&s.rgba, w, d, dst, buffer.stride, false);
                    if s.posted.is_some_and(|p| contains(d, p)) {
                        s.posted = None;
                    }
                }
                drawn = true;
            }
        }
        // A buffer locked is posted whatever happened: the surface wants it back.
        target.post();
        if drawn {
            self.shown.fetch_add(1, Ordering::AcqRel);
            Posted::Posted
        } else {
            // Another size came meanwhile, or the buffer was not the one asked for: the size is
            // told again, and all of it posted, next time.
            *size = (0, 0);
            self.fault.store(fault::BUFFER, Ordering::Release);
            Posted::Failed
        }
    }

    /// The pixels for the engine, brought up to date; null where there is no picture, or where
    /// what was lent before is still out (not released yet): the engine then draws what it had.
    /// [keep] is this texture's own reference, handed back through the release callback.
    fn lend(&self, keep: Arc<Texture>) -> *const PixelBuffer {
        if self.lending.swap(true, Ordering::AcqRel) {
            // Still out: nothing of it may be written while it is read.
            return std::ptr::null();
        }
        // SAFETY: [lending] was clear and this call set it: nothing else touches the lent side
        // until the release callback clears it.
        let lent = unsafe { &mut *self.lent.get() };
        {
            let mut s = self.shared();
            if s.width == 0 || s.height == 0 {
                self.lending.store(false, Ordering::Release);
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
        self.shown.fetch_add(1, Ordering::AcqRel);
        &lent.out
    }

}

/// The engine is done with what [Texture::lend] returned: it may be lent again, and the
/// texture's reference the engine held goes.
unsafe extern "C" fn release(context: *mut c_void) {
    if !context.is_null() {
        // SAFETY: [Texture::lend] made [context] with Arc::into_raw, and the engine releases it
        // once.
        let texture = unsafe { Arc::from_raw(context.cast::<Texture>().cast_const()) };
        texture.lending.store(false, Ordering::Release);
        drop(texture);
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
    let gone = registry().remove(&id);
    if let Some(t) = gone {
        t.stop_posting();
    }
}

pub fn get(id: u64) -> Option<Arc<Texture>> {
    registry().get(&id).cloned()
}

/// What a Windows engine's pixel buffer texture calls on its raster thread, [user_data] the
/// texture's number (the size it is drawn at is not needed: the picture is lent at its own).
/// Null where there is no such texture, no picture in it, or what it lent last is not released
/// yet: the engine then draws what it had.
///
/// # Safety
/// What it returns is read only until its release callback is called, once.
pub unsafe extern "C" fn pixel_buffer(_width: usize, _height: usize, user_data: *mut c_void) -> *const PixelBuffer {
    let Some(texture) = get(user_data as u64) else { return std::ptr::null() };
    texture.lend(Arc::clone(&texture))
}

/// What [Texture::write] did.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Wrote {
    /// The buffer has the picture.
    Written,
    /// There is no picture (none yet, or cleared): the engine draws what it had.
    NoPicture,
    /// The picture is of another size than the buffer: the runner makes buffers of its size.
    OtherSize,
    /// No such slot, or a buffer too small for its size.
    Refused,
}

/// What [Texture::post_to] did.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Posted {
    Posted,
    /// Nothing changed since the last post, or there is no picture.
    Nothing,
    /// The target took no size or gave no buffer: tried again later.
    Failed,
}

/// A buffer of a [PostTarget], locked for the CPU until it is posted.
pub struct Locked {
    pub bits: *mut u8,
    /// Bytes from one row to the next.
    pub stride: usize,
    pub width: u32,
    pub height: u32,
}

/// A surface the picture is posted to buffer by buffer (Android's ANativeWindow over a Flutter
/// SurfaceProducer's Surface, screen/texture_android.rs; one played in tests).
pub trait PostTarget: Send {
    /// Buffers of [width] by [height] RGBA pixels from the next one on. False where refused.
    fn set_size(&mut self, width: u32, height: u32) -> bool;

    /// The next buffer, [dirty] what will be drawn in it, which comes back as what must be (all
    /// of it where the surface keeps nothing of the buffers before). None where there is none.
    fn lock(&mut self, dirty: &mut Rect) -> Option<Locked>;

    /// The buffer locked is drawn: shown.
    fn post(&mut self);
}

/// A texture's posts (Android): the target, and a thread of its own that posts what changed
/// each time it is asked to, so the Dart thread never waits on the surface. Made when a target
/// is first attached; it ends when the texture is freed.
#[derive(Default)]
struct Poster {
    state: Mutex<PostState>,
    wake: Condvar,
}

#[derive(Default)]
struct PostState {
    /// Where posts go; taken out while a post is under way.
    target: Option<Box<dyn PostTarget>>,
    /// Raised each time the target is replaced or taken away: a post under way on the one
    /// before then lets it go, not back.
    generation: u64,
    /// The size the target was last told (0 by 0: not yet).
    size: (u32, u32),
    /// Whether posts have somewhere to go: a target was given and not taken away since (it is
    /// out of [target] while a post is under way).
    attached: bool,
    want: bool,
    stop: bool,
    running: bool,
    /// Posts done (tests and measurements).
    posts: u64,
}

/// A post that failed (no buffer, a size refused) is tried again this often, this many times,
/// before it waits for the next frame: a surface that is going away is not asked forever.
const RETRY: std::time::Duration = std::time::Duration::from_millis(20);
const RETRIES: u32 = 25;

impl Texture {
    fn poster(&self) -> std::sync::MutexGuard<'_, PostState> {
        self.poster.state.lock().unwrap_or_else(|poisoned| poisoned.into_inner())
    }

    /// Posts go to [target] from now on (None: nowhere, the surface going), and the next one is
    /// all of the picture: a new surface has nothing of it. False where a target was given and
    /// will not be posted to: the texture is freed, or its poster's thread could not be started.
    pub fn attach(self: &Arc<Self>, target: Option<Box<dyn PostTarget>>) -> bool {
        {
            let mut s = self.shared();
            if s.width > 0 && s.height > 0 {
                s.posted = Some((0, 0, s.width, s.height));
            }
        }
        let given = target.is_some();
        // What goes (the target before, or the one given where it is not taken), let go outside
        // the lock: an ANativeWindow's release.
        let (gone, refused, taken) = {
            let mut p = self.poster();
            if p.stop {
                (target, None, !given)
            } else {
                let old = std::mem::replace(&mut p.target, target);
                let mut refused = None;
                p.generation += 1;
                p.size = (0, 0);
                if p.target.is_some() {
                    p.want = true;
                    if !p.running {
                        p.running = true;
                        let texture = Arc::clone(self);
                        let started = std::thread::Builder::new().name("zest-texture-post".into()).spawn(move || run_poster(&texture));
                        if started.is_err() {
                            p.running = false;
                            refused = p.target.take();
                            self.fault.store(fault::THREAD, Ordering::Release);
                        }
                    }
                }
                p.attached = p.target.is_some();
                (old, refused, p.attached == given)
            }
        };
        drop(gone);
        drop(refused);
        self.poster.wake.notify_all();
        taken
    }

    /// A frame is in: the poster posts what changed. False where there is nowhere to post.
    pub fn request_post(&self) -> bool {
        let mut p = self.poster();
        if p.target.is_none() && !p.running {
            return false;
        }
        p.want = true;
        drop(p);
        self.poster.wake.notify_all();
        true
    }

    /// Posts done so far.
    pub fn posts(&self) -> u64 {
        self.poster().posts
    }

    /// The texture is freed: its poster ends, and its target goes.
    fn stop_posting(&self) {
        let old = {
            let mut p = self.poster();
            p.stop = true;
            p.attached = false;
            p.target.take()
        };
        drop(old);
        self.poster.wake.notify_all();
    }
}

/// The poster's thread: waits to be asked, posts, and ends once the texture is freed.
fn run_poster(texture: &Arc<Texture>) {
    let mut failures = 0u32;
    loop {
        let (mut target, generation, mut size) = {
            let mut p = texture.poster();
            loop {
                if p.stop {
                    p.running = false;
                    return;
                }
                if p.want && p.target.is_some() {
                    break;
                }
                p = texture.poster.wake.wait(p).unwrap_or_else(|poisoned| poisoned.into_inner());
            }
            p.want = false;
            let Some(target) = p.target.take() else { continue };
            (target, p.generation, p.size)
        };
        let outcome = texture.post_to(target.as_mut(), &mut size);
        let mut p = texture.poster();
        let gone = if p.generation == generation && !p.stop {
            p.target = Some(target);
            p.size = size;
            None
        } else {
            Some(target)
        };
        match outcome {
            Posted::Posted => {
                failures = 0;
                p.posts += 1;
            }
            Posted::Nothing => failures = 0,
            Posted::Failed => {
                failures += 1;
                if failures < RETRIES && gone.is_none() {
                    let (q, _) = texture.poster.wake.wait_timeout(p, RETRY).unwrap_or_else(|poisoned| poisoned.into_inner());
                    p = q;
                    p.want = true;
                } else {
                    failures = 0;
                }
            }
        }
        drop(p);
        drop(gone);
    }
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

    #[test]
    fn nothing_is_lent_again_while_what_was_lent_is_out() {
        let id = open();
        let t = get(id).unwrap();
        assert!(t.put(2, 1, 0, 0, 2, 1, &tile(2, 1, 6)));
        // SAFETY: released below.
        let first = unsafe { pixel_buffer(0, 0, id as *mut c_void) };
        assert!(!first.is_null());
        // A second engine (or the texture registered twice) asks before the first released.
        assert!(t.put(2, 1, 0, 0, 1, 1, &tile(1, 1, 9)));
        // SAFETY: as above; nothing is lent, so nothing is released.
        let second = unsafe { pixel_buffer(0, 0, id as *mut c_void) };
        assert!(second.is_null(), "lent twice: the second lend writes the buffer the first engine reads");
        // SAFETY: lent until released below.
        let b = unsafe { &*first };
        let px = unsafe { std::slice::from_raw_parts(b.buffer, 8) };
        assert_eq!(px, [6, 6, 6, 255, 6, 6, 6, 255], "untouched while out");
        unsafe { (b.release_callback.unwrap())(b.release_context) };
        // Released: lent again, brought up to date.
        let (px, ..) = lend(id).unwrap();
        assert_eq!(&px[..4], [9, 9, 9, 255]);
        // No picture: nothing is lent, and nothing is left out.
        t.clear();
        assert!(lend(id).is_none());
        assert!(t.put(2, 1, 0, 0, 2, 1, &tile(2, 1, 3)));
        assert!(lend(id).is_some());
        free(id);
    }

    #[test]
    fn rectangles_join_hold_and_are_cut_to_the_picture() {
        assert_eq!(union(None, (1, 2, 3, 4)), (1, 2, 3, 4));
        assert_eq!(union(Some((5, 5, 6, 6)), (1, 2, 3, 4)), (1, 2, 6, 6));
        assert!(contains((0, 0, 4, 4), (1, 1, 4, 4)));
        assert!(!contains((0, 0, 4, 4), (1, 1, 5, 4)));
        assert_eq!(clip((2, 2, 9, 9), 4, 3), Some((2, 2, 4, 3)));
        assert_eq!(clip((4, 0, 9, 9), 4, 3), None, "nothing of it inside");
        assert_eq!(clip((1, 1, 1, 2), 4, 3), None, "no width");
    }

    /// A picture whose every pixel says where it is: red its x, green its y, blue 7.
    fn placed(w: u32, h: u32) -> Vec<u8> {
        (0..w * h).flat_map(|i| [(i % w) as u8, (i / w) as u8, 7, 255]).collect()
    }

    #[test]
    fn a_rectangle_is_copied_to_its_place_in_rows_of_another_stride_and_swapped_for_bgra() {
        let src = placed(4, 3);
        let stride = 4 * 4 + 8;
        let mut dst = vec![0u8; stride * 3];
        copy_rect(&src, 4, (1, 1, 3, 3), &mut dst, stride, false);
        let px = |d: &[u8], x: usize, y: usize| <[u8; 4]>::try_from(&d[y * stride + x * 4..y * stride + x * 4 + 4]).unwrap();
        assert_eq!(px(&dst, 1, 1), [1, 1, 7, 255]);
        assert_eq!(px(&dst, 2, 2), [2, 2, 7, 255]);
        assert_eq!(px(&dst, 0, 1), [0; 4], "outside the rectangle: untouched");
        assert_eq!(px(&dst, 3, 2), [0; 4]);
        assert!(dst[16..24].iter().all(|b| *b == 0), "the padding past a row is never written");

        let mut bgra = vec![0u8; stride * 3];
        copy_rect(&src, 4, (0, 0, 4, 3), &mut bgra, stride, true);
        assert_eq!(px(&bgra, 3, 2), [7, 2, 3, 255], "blue, green, red, alpha");

        let mut short = vec![0u8; stride];
        copy_rect(&src, 4, (0, 0, 4, 3), &mut short, stride, false);
        assert_eq!(px(&short, 3, 0), [3, 0, 7, 255], "what fits is copied, the rest left out");
    }

    #[test]
    fn each_buffer_written_gets_what_it_lacks_since_it_was_last_written() {
        let id = open();
        let t = get(id).unwrap();
        let (w, h) = (4u32, 4u32);
        let stride = 16;
        let mut a = vec![0u8; 64];
        let mut b = vec![0u8; 64];
        assert_eq!(t.write(0, &mut a, stride, w, h, true), Wrote::NoPicture);
        assert!(t.put(w, h, 0, 0, w, h, &tile(w, h, 1)));
        assert_eq!(t.write(0, &mut a, stride, w, h, true), Wrote::Written);
        assert_eq!(t.write(1, &mut b, stride, w, h, true), Wrote::Written);
        assert!(a.chunks(4).all(|p| p == [1, 1, 1, 255]));

        // One pixel changes: buffer 0 is written that pixel only; buffer 1 later the same.
        assert!(t.put(w, h, 2, 1, 1, 1, &tile(1, 1, 9)));
        a.fill(0);
        assert_eq!(t.write(0, &mut a, stride, w, h, false), Wrote::Written);
        let written: Vec<usize> = a.chunks(4).enumerate().filter(|(_, p)| p[3] != 0).map(|(i, _)| i).collect();
        assert_eq!(written, vec![4 + 2], "only what changed");
        assert_eq!(&a[24..28], &[9, 9, 9, 255]);
        a.fill(0);
        assert_eq!(t.write(0, &mut a, stride, w, h, false), Wrote::Written);
        assert!(a.iter().all(|x| *x == 0), "written again with nothing changed: nothing copied");

        assert!(t.put(w, h, 0, 3, 1, 1, &tile(1, 1, 5)));
        b.fill(0);
        assert_eq!(t.write(1, &mut b, stride, w, h, false), Wrote::Written);
        let lacked: Vec<usize> = b.chunks(4).enumerate().filter(|(_, p)| p[3] != 0).map(|(i, _)| i).collect();
        assert_eq!(lacked.first(), Some(&4), "both changes since buffer 1 was written: their rectangle");
        assert_eq!(lacked.last(), Some(&(3 * 4 + 2)));

        // Swapped, as a CVPixelBuffer takes it.
        assert!(t.put(w, h, 0, 0, 1, 1, &[10, 20, 30, 255]));
        assert_eq!(t.write(2, &mut a, stride, w, h, true), Wrote::Written);
        assert_eq!(&a[0..4], &[30, 20, 10, 255]);

        assert_eq!(t.write(0, &mut a, stride, 8, 4, false), Wrote::OtherSize);
        assert_eq!(t.write(SLOTS, &mut a, stride, w, h, false), Wrote::Refused);
        assert_eq!(t.write(0, &mut a[..40], stride, w, h, false), Wrote::Refused, "a buffer too small");
        assert_eq!(t.write(0, &mut a, 8, w, h, false), Wrote::Refused, "rows shorter than the picture's");
        free(id);
    }

    /// A surface played: one buffer it keeps between posts (as a surface that copies back what
    /// was not drawn), or a new one each time ([keeps] false: all of it to draw).
    #[derive(Default)]
    struct Surface {
        keeps: bool,
        refuse: bool,
        refuse_size: bool,
        size: (u32, u32),
        stride: usize,
        buffer: Vec<u8>,
        locked: bool,
        asked: Vec<Rect>,
        sizes: Vec<(u32, u32)>,
        posts: usize,
    }

    #[derive(Clone, Default)]
    struct Played(Arc<Mutex<Surface>>);

    impl Played {
        fn with<R>(&self, f: impl FnOnce(&mut Surface) -> R) -> R {
            f(&mut self.0.lock().unwrap())
        }
    }

    impl PostTarget for Played {
        fn set_size(&mut self, width: u32, height: u32) -> bool {
            self.with(|s| {
                s.sizes.push((width, height));
                if s.refuse_size {
                    return false;
                }
                if s.size != (width, height) {
                    s.size = (width, height);
                    s.stride = width as usize * 4 + 8;
                    s.buffer = vec![0; s.stride * height as usize];
                }
                true
            })
        }

        fn lock(&mut self, dirty: &mut Rect) -> Option<Locked> {
            self.with(|s| {
                if s.refuse {
                    return None;
                }
                s.asked.push(*dirty);
                if !s.keeps {
                    *dirty = (0, 0, s.size.0, s.size.1);
                    s.buffer.fill(0xEE);
                }
                s.locked = true;
                Some(Locked { bits: s.buffer.as_mut_ptr(), stride: s.stride, width: s.size.0, height: s.size.1 })
            })
        }

        fn post(&mut self) {
            self.with(|s| {
                assert!(s.locked, "posted without a lock");
                s.locked = false;
                s.posts += 1;
            });
        }
    }

    fn pixel(s: &Surface, x: usize, y: usize) -> [u8; 4] {
        let at = y * s.stride + x * 4;
        s.buffer[at..at + 4].try_into().unwrap()
    }

    #[test]
    fn a_post_asks_for_what_changed_and_draws_what_the_surface_says_must_be() {
        let id = open();
        let t = get(id).unwrap();
        let surface = Played::default();
        surface.with(|s| s.keeps = true);
        let mut target = surface.clone();
        let mut size = (0, 0);
        assert_eq!(t.post_to(&mut target, &mut size), Posted::Nothing, "no picture yet");

        assert!(t.put(6, 4, 0, 0, 6, 4, &tile(6, 4, 3)));
        assert_eq!(t.post_to(&mut target, &mut size), Posted::Posted);
        assert_eq!(size, (6, 4));
        assert!(t.put(6, 4, 4, 2, 1, 1, &tile(1, 1, 8)));
        assert!(t.put(6, 4, 1, 1, 1, 1, &tile(1, 1, 9)));
        assert_eq!(t.post_to(&mut target, &mut size), Posted::Posted);
        assert_eq!(t.post_to(&mut target, &mut size), Posted::Nothing, "nothing changed since");
        surface.with(|s| {
            assert_eq!(s.sizes, vec![(6, 4)], "the size told once");
            assert_eq!(s.asked, vec![(0, 0, 6, 4), (1, 1, 5, 3)], "all of it, then the rectangle both changes are in");
            assert_eq!((pixel(s, 4, 2), pixel(s, 1, 1), pixel(s, 0, 0)), ([8, 8, 8, 255], [9, 9, 9, 255], [3, 3, 3, 255]));
            assert_eq!(s.posts, 2);
        });

        // A surface that keeps nothing: all of it drawn, not only what changed.
        surface.with(|s| s.keeps = false);
        assert!(t.put(6, 4, 0, 0, 1, 1, &tile(1, 1, 4)));
        assert_eq!(t.post_to(&mut target, &mut size), Posted::Posted);
        surface.with(|s| {
            assert_eq!(pixel(s, 5, 3), [3, 3, 3, 255], "redrawn though it did not change");
            assert_eq!(pixel(s, 0, 0), [4, 4, 4, 255]);
        });

        // Another size: told, and all of it posted.
        assert!(t.put(3, 2, 0, 0, 3, 2, &tile(3, 2, 6)));
        assert_eq!(t.post_to(&mut target, &mut size), Posted::Posted);
        surface.with(|s| {
            assert_eq!(s.sizes.last(), Some(&(3, 2)));
            assert_eq!(pixel(s, 2, 1), [6, 6, 6, 255]);
        });

        // No buffer: failed, and what changed waits for the next post.
        surface.with(|s| s.refuse = true);
        assert!(t.put(3, 2, 0, 0, 1, 1, &tile(1, 1, 1)));
        assert_eq!(t.post_to(&mut target, &mut size), Posted::Failed);
        surface.with(|s| s.refuse = false);
        assert_eq!(t.post_to(&mut target, &mut size), Posted::Posted);
        surface.with(|s| assert_eq!(pixel(s, 0, 0), [1, 1, 1, 255]));
        free(id);
    }

    fn until(what: &str, ok: impl Fn() -> bool) {
        let start = std::time::Instant::now();
        while !ok() {
            assert!(start.elapsed() < std::time::Duration::from_secs(5), "waited for {what}");
            std::thread::sleep(std::time::Duration::from_millis(1));
        }
    }

    #[test]
    fn the_poster_posts_on_its_own_thread_a_new_surface_gets_all_of_it_and_it_ends_with_the_texture() {
        let id = open();
        let t = get(id).unwrap();
        assert!(!t.request_post(), "nowhere to post yet");
        assert!(t.put(4, 4, 0, 0, 4, 4, &tile(4, 4, 2)));
        let first = Played::default();
        first.with(|s| s.keeps = true);
        t.attach(Some(Box::new(first.clone())));
        until("the first post", || t.posts() == 1);
        first.with(|s| assert_eq!(pixel(s, 3, 3), [2, 2, 2, 255]));

        assert!(t.put(4, 4, 1, 1, 1, 1, &tile(1, 1, 7)));
        assert!(t.request_post());
        until("the second post", || t.posts() == 2);
        first.with(|s| {
            assert_eq!(s.asked.last(), Some(&(1, 1, 2, 2)));
            assert_eq!(pixel(s, 1, 1), [7, 7, 7, 255]);
        });

        // The surface goes (the app in the background), and another comes: all of it again.
        t.attach(None);
        let second = Played::default();
        second.with(|s| s.keeps = true);
        t.attach(Some(Box::new(second.clone())));
        until("the post to the new surface", || t.posts() == 3);
        second.with(|s| {
            assert_eq!(s.asked, vec![(0, 0, 4, 4)]);
            assert_eq!(pixel(s, 1, 1), [7, 7, 7, 255]);
        });

        // Freed: the thread ends and lets the texture go; the surface is let go too.
        let weak = Arc::downgrade(&t);
        drop(t);
        free(id);
        until("the poster to end", || weak.strong_count() == 0);
        until("the surface to be let go", || Arc::strong_count(&second.0) == 1);
        assert_eq!(Arc::strong_count(&first.0), 1);
    }

    #[test]
    fn what_reached_the_engine_is_counted_whichever_way_it_draws() {
        // A pixel buffer texture: each lend.
        let id = open();
        let t = get(id).unwrap();
        assert_eq!((t.shown(), t.fault(), t.waiting()), (0, fault::NONE, false));
        assert!(lend(id).is_none());
        assert_eq!(t.shown(), 0, "nothing lent, nothing shown");
        assert!(t.put(4, 2, 0, 0, 4, 2, &tile(4, 2, 9)));
        assert!(!t.waiting(), "a picture nobody asked for is owed to nobody");
        lend(id).unwrap();
        lend(id).unwrap();
        assert_eq!(t.shown(), 2);
        free(id);

        // A runner's buffers: each one written.
        let id = open();
        let t = get(id).unwrap();
        let mut buffer = vec![0u8; 32];
        assert!(t.put(4, 2, 0, 0, 4, 2, &tile(4, 2, 9)));
        assert_eq!(t.size_to_write(), (4, 2));
        assert_eq!(t.write(0, &mut buffer, 16, 4, 2, true), Wrote::Written);
        assert_eq!((t.shown(), t.waiting(), t.fault()), (1, false, fault::NONE));
        free(id);

        // A surface: each post.
        let id = open();
        let t = get(id).unwrap();
        let mut surface = Played::default();
        let mut size = (0, 0);
        assert!(t.put(4, 2, 0, 0, 4, 2, &tile(4, 2, 9)));
        assert_eq!(t.post_to(&mut surface, &mut size), Posted::Posted);
        assert_eq!(t.post_to(&mut surface, &mut size), Posted::Nothing);
        assert_eq!((t.shown(), t.fault()), (1, fault::NONE));
        free(id);
    }

    #[test]
    fn a_runner_that_asks_for_the_size_and_writes_no_buffer_is_owed_the_picture_until_one_is_written() {
        let id = open();
        let t = get(id).unwrap();
        assert_eq!(t.size_to_write(), (0, 0));
        assert!(!t.waiting(), "no picture: nothing to owe");
        assert!(t.put(4, 2, 0, 0, 4, 2, &tile(4, 2, 9)));

        // It asked, and could make no buffer: nothing is written.
        assert_eq!(t.size_to_write(), (4, 2));
        assert!(t.waiting());
        assert_eq!(t.fault(), fault::NONE, "one ask may still be under way");
        assert_eq!(t.size_to_write(), (4, 2));
        assert_eq!((t.waiting(), t.fault(), t.shown()), (true, fault::NOT_WRITTEN, 0));

        // A buffer too small for the picture: refused, and still owed.
        let mut small = vec![0u8; 8];
        assert_eq!(t.write(0, &mut small, 16, 4, 2, true), Wrote::Refused);
        assert_eq!((t.waiting(), t.fault(), t.shown()), (true, fault::REFUSED, 0));

        // A buffer of the size before: the runner asks again, and nothing is owed for that ask.
        let mut other = vec![0u8; 64];
        assert_eq!(t.write(0, &mut other, 32, 8, 2, true), Wrote::OtherSize);
        assert!(!t.waiting());

        let mut buffer = vec![0u8; 32];
        assert_eq!(t.size_to_write(), (4, 2));
        assert_eq!(t.write(0, &mut buffer, 16, 4, 2, true), Wrote::Written);
        assert_eq!((t.waiting(), t.shown()), (false, 1));

        // Cleared while asked for: there is no picture to owe.
        assert_eq!(t.size_to_write(), (4, 2));
        t.clear();
        assert_eq!(t.write(0, &mut buffer, 16, 4, 2, false), Wrote::NoPicture);
        assert!(!t.waiting());
        free(id);
    }

    #[test]
    fn a_surface_that_takes_no_picture_is_owed_it_with_the_reason_and_nothing_counts_as_shown() {
        let id = open();
        let t = get(id).unwrap();
        assert!(t.put(4, 4, 0, 0, 4, 4, &tile(4, 4, 2)));
        assert!(!t.waiting(), "no surface yet: nothing was tried");

        // It gives no buffer.
        let surface = Played::default();
        surface.with(|s| {
            s.keeps = true;
            s.refuse = true;
        });
        assert!(t.attach(Some(Box::new(surface.clone()))));
        until("the post to fail", || t.fault() == fault::LOCK);
        assert!(t.waiting());
        assert_eq!((t.shown(), t.posts()), (0, 0));

        // It takes no buffers of the picture's size.
        let sizeless = Played::default();
        sizeless.with(|s| s.refuse_size = true);
        assert!(t.attach(Some(Box::new(sizeless.clone()))));
        until("the size to be refused", || t.fault() == fault::SIZE);
        assert!(t.waiting());
        assert_eq!(t.shown(), 0);

        // The surface goes: nothing is tried, so nothing is owed.
        assert!(t.attach(None));
        assert!(!t.waiting());

        // One that works: shown, and nothing owed.
        let good = Played::default();
        good.with(|s| s.keeps = true);
        assert!(t.attach(Some(Box::new(good.clone()))));
        until("the post", || t.shown() == 1);
        until("nothing to be owed", || !t.waiting());

        // Freed: a surface given after that is not taken, and is let go.
        let late = Played::default();
        free(id);
        assert!(!t.attach(Some(Box::new(late.clone()))), "a freed texture takes no surface");
        assert_eq!(Arc::strong_count(&late.0), 1);
        assert!(t.attach(None));
        assert!(!t.waiting());
    }

    #[test]
    fn a_frame_of_more_pixels_than_a_picture_may_have_is_refused_before_anything_is_made() {
        let id = open();
        let t = get(id).unwrap();
        // Each side is one a picture may have; together they are 4 GiB of pixels.
        assert!(!t.put(MAX_SIDE, MAX_SIDE, 0, 0, 1, 1, &tile(1, 1, 1)));
        assert!(!t.put(16384, 4097, 0, 0, 1, 1, &tile(1, 1, 1)), "one row over the most");
        assert_eq!(t.size(), (0, 0));
        assert!(t.put(16384, 2, 0, 0, 1, 1, &tile(1, 1, 1)), "a wide picture of few pixels is one");
        free(id);
    }
}
