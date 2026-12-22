//! ZestSSH's native library (3.4): Rust code the app loads through Dart's build hooks
//! (packages/zest_native/hook/build.dart). Its version, and FTPS (suppaftp with rustls, the
//! `ftps` module) behind a small C interface of JSON in and JSON out.

use std::ffi::{CStr, CString, c_char};

pub mod callback;
pub mod crash;
pub mod ftps;
#[cfg(feature = "mosh")]
pub mod mosh;
#[cfg(feature = "rdp")]
pub mod rdp;
#[cfg(any(feature = "vnc", feature = "rdp"))]
pub mod screen;
#[cfg(feature = "script")]
pub mod script;
#[cfg(any(feature = "vnc", feature = "rdp", feature = "mosh"))]
pub mod secret;
pub mod serial;
#[cfg(feature = "vnc")]
pub mod vnc;

/// The library's name and version, NUL-terminated.
const VERSION: &str = concat!("zest_native ", env!("CARGO_PKG_VERSION"), "\0");

/// The library's name and version ("zest_native 0.1.0"): a NUL-terminated string the library
/// owns for the life of the process. The caller reads it and never frees it.
#[unsafe(no_mangle)]
pub extern "C" fn zest_native_version() -> *const c_char {
    VERSION.as_ptr().cast()
}

/// Local crash reports (crash.rs, docs/crash-reports.md): the library's panics are written from
/// now on to [folder], naming the app as [app] ("5.0.1+327") and the system as [os]. 1 when set
/// up, 0 when a string is missing or not UTF-8. Nothing is sent anywhere.
///
/// # Safety
/// Each pointer is null or a valid NUL-terminated string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn zest_crash_reports_install(folder: *const c_char, app: *const c_char, os: *const c_char) -> i32 {
    // SAFETY: the caller's promise, passed on.
    unsafe { crash::install_c(folder, app, os) }
}

/// A new FTPS handle, not connected yet: a number other than 0.
#[unsafe(no_mangle)]
pub extern "C" fn zest_ftps_open() -> u64 {
    ftps::open()
}

/// Runs one FTPS request (JSON, NUL-terminated) on [handle] and returns the answer (JSON), which
/// the caller frees with [zest_string_free]. Blocks until the request is done: call it off the UI
/// thread. Requests on one handle wait for each other.
///
/// # Safety
/// [request] must be a valid NUL-terminated string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn zest_ftps_call(handle: u64, request: *const c_char) -> *mut c_char {
    let answer = if request.is_null() {
        r#"{"error":{"kind":"request","message":"no request"}}"#.to_string()
    } else {
        // SAFETY: the caller hands a valid NUL-terminated string.
        let request = unsafe { CStr::from_ptr(request) }.to_string_lossy();
        ftps::call(handle, &request)
    };
    // serde_json escapes a NUL inside a string, so the answer holds none.
    CString::new(answer).unwrap_or_default().into_raw()
}

/// Asks the transfer running on [handle] to stop. Returns at once.
#[unsafe(no_mangle)]
pub extern "C" fn zest_ftps_cancel(handle: u64) {
    ftps::cancel(handle)
}

/// Bytes the transfer running on [handle] has moved so far. Returns at once.
#[unsafe(no_mangle)]
pub extern "C" fn zest_ftps_progress(handle: u64) -> u64 {
    ftps::progress(handle)
}

/// Ends [handle]: QUIT and TLS close_notify on its connection (which can wait for the server up
/// to the connection's time limit: call it off the UI thread).
#[unsafe(no_mangle)]
pub extern "C" fn zest_ftps_close(handle: u64) {
    ftps::close(handle)
}

/// RDP probe (developer builds only: features "rdp" and "probes", never the app's): a JSON
/// request in (rdp::ProbeRequest), JSON out, which the caller frees with [zest_string_free].
/// Blocks until the first screen update or the request's time limit.
///
/// # Safety
/// [request] must be a valid NUL-terminated string.
#[cfg(all(feature = "rdp", feature = "probes"))]
#[unsafe(no_mangle)]
pub unsafe extern "C" fn zest_rdp_probe(request: *const c_char) -> *mut c_char {
    let answer = if request.is_null() {
        r#"{"error":"no request"}"#.to_string()
    } else {
        // SAFETY: the caller hands a valid NUL-terminated string.
        rdp::probe_json(&unsafe { CStr::from_ptr(request) }.to_string_lossy())
    };
    CString::new(answer).unwrap_or_default().into_raw()
}

/// VNC probe (developer builds only: features "vnc" and "probes", never the app's): a JSON
/// request in (vnc::ProbeRequest), JSON out, which the caller frees with [zest_string_free].
/// Blocks until the first framebuffer update or the request's time limit.
///
/// # Safety
/// [request] must be a valid NUL-terminated string.
#[cfg(all(feature = "vnc", feature = "probes"))]
#[unsafe(no_mangle)]
pub unsafe extern "C" fn zest_vnc_probe(request: *const c_char) -> *mut c_char {
    let answer = if request.is_null() {
        r#"{"error":"no request"}"#.to_string()
    } else {
        // SAFETY: the caller hands a valid NUL-terminated string.
        vnc::probe_json(&unsafe { CStr::from_ptr(request) }.to_string_lossy())
    };
    CString::new(answer).unwrap_or_default().into_raw()
}

/// Remote screens (4.0, feature "vnc" or "rdp"): starts a session from a JSON request
/// (screen::OpenRequest) whose engine reads what [zest_screen_feed] gets and writes through
/// [callback] (kind SEND). Returns its handle, or 0 when the request is wrong. Every session ends
/// with a CLOSED callback, its last; [zest_screen_close] must be called, and CLOSED have come or
/// [zest_screen_release] have returned, before [callback] goes. The request holds the password:
/// the caller wipes its copy once this returns.
///
/// # Safety
/// [request] must be a valid NUL-terminated string; [callback] must stay callable from any thread
/// until the session's CLOSED callback came or [zest_screen_release] returned.
#[cfg(any(feature = "vnc", feature = "rdp"))]
#[unsafe(no_mangle)]
pub unsafe extern "C" fn zest_screen_open(request: *const c_char, callback: screen::Callback) -> u64 {
    if request.is_null() {
        return 0;
    }
    // SAFETY: the caller hands a valid NUL-terminated string.
    let request = unsafe { CStr::from_ptr(request) }.to_string_lossy();
    screen::open(&request, callback).unwrap_or(0)
}

/// Bytes the session's channel received, for its engine. Returns how many bytes wait unread
/// (pause the channel above 4 MiB; a DRAINED callback says when to resume). Returns at once.
///
/// # Safety
/// [data] must point at [len] readable bytes (or be null with 0).
#[cfg(any(feature = "vnc", feature = "rdp"))]
#[unsafe(no_mangle)]
pub unsafe extern "C" fn zest_screen_feed(handle: u64, data: *const u8, len: usize) -> u64 {
    let Some(s) = screen::session(handle) else { return 0 };
    let bytes = if data.is_null() || len == 0 {
        &[][..]
    } else {
        // SAFETY: the caller hands len readable bytes.
        unsafe { std::slice::from_raw_parts(data, len) }
    };
    s.pipe.feed(bytes) as u64
}

/// The session's channel ended.
#[cfg(any(feature = "vnc", feature = "rdp"))]
#[unsafe(no_mangle)]
pub extern "C" fn zest_screen_feed_end(handle: u64) {
    if let Some(s) = screen::session(handle) {
        s.pipe.end();
    }
}

/// The pointer at (x, y) in remote pixels, with these buttons down (bit 0 left, 1 middle, 2
/// right, 3 wheel up, 4 wheel down). Returns at once.
#[cfg(any(feature = "vnc", feature = "rdp"))]
#[unsafe(no_mangle)]
pub extern "C" fn zest_screen_pointer(handle: u64, x: u32, y: u32, buttons: u32) {
    if let Some(s) = screen::session(handle) {
        let c = |v: u32| v.min(u32::from(u16::MAX)) as u16;
        s.commands.push(screen::Command::Pointer { x: c(x), y: c(y), buttons: buttons as u8 });
    }
}

/// The mouse moved by (`dx`, `dy`) with `buttons` down (as [zest_screen_pointer]'s): relative
/// mouse (4.0), for a session that asked for it and whose server takes it (CONNECTED's
/// `relative_mouse`). Nothing otherwise, and nothing for VNC. Returns at once.
#[cfg(any(feature = "vnc", feature = "rdp"))]
#[unsafe(no_mangle)]
pub extern "C" fn zest_screen_pointer_relative(handle: u64, dx: i32, dy: i32, buttons: u32) {
    if let Some(s) = screen::session(handle) {
        s.commands.push(screen::Command::PointerRelative { dx, dy, buttons: buttons as u8 });
    }
}

/// A key: its X keysym, its XT scancode (0 when not known), down or up. Returns at once.
#[cfg(any(feature = "vnc", feature = "rdp"))]
#[unsafe(no_mangle)]
pub extern "C" fn zest_screen_key(handle: u64, keysym: u32, scancode: u32, down: u32) {
    if let Some(s) = screen::session(handle) {
        s.commands.push(screen::Command::Key { keysym, scancode, down: down != 0 });
    }
}

/// The view's size in remote pixels: RDP asks the server to resize the desktop to it (display
/// control channel) when the server allows; VNC ignores it for now. Returns at once.
#[cfg(any(feature = "vnc", feature = "rdp"))]
#[unsafe(no_mangle)]
pub extern "C" fn zest_screen_resize(handle: u64, width: u32, height: u32) {
    if let Some(s) = screen::session(handle) {
        s.commands.push(screen::Command::Resize { width, height });
    }
}

/// What the session's own reader takes from now on (4.0): the rectangle `x`, `y`,
/// `width`, `height` of the picture, one of the remote's displays, or all of it (a `width` or
/// `height` of 0). [zest_screen_take_frame] then gives that part only, its tiles' places from
/// the part's corner and the packet's size the part's, starting with all of it; the app takes
/// a frame after this call without waiting to be told. Pointer places are still the whole
/// picture's.
#[cfg(any(feature = "vnc", feature = "rdp"))]
#[unsafe(no_mangle)]
pub extern "C" fn zest_screen_show(handle: u64, x: u32, y: u32, width: u32, height: u32) {
    use screen::LockAnyway as _;
    if let Some(s) = screen::session(handle) {
        s.frame.held().show(x, y, width, height);
    }
}

/// Opens a view on a part of a session's picture (4.0): the rectangle `x`, `y`, `width`,
/// `height` in the picture's pixels, read with [zest_screen_view_take_frame], its own picture
/// `divide` times smaller a side (1: as it is; up to 16: a small picture). For a window that
/// shows one of the remote's displays, in whatever engine of this process: a view is never
/// called back, its reader asks when it draws. The rectangle may reach past the picture; the
/// view shows what of it is inside, from the start again whenever the picture's size changes.
/// Returns the view's number (from 1), or 0: no such session, sixteen views open already, an
/// empty rectangle, or a `divide` that is not 1 to 16.
#[cfg(any(feature = "vnc", feature = "rdp"))]
#[unsafe(no_mangle)]
pub extern "C" fn zest_screen_view_open(handle: u64, x: u32, y: u32, width: u32, height: u32, divide: u32) -> u32 {
    use screen::LockAnyway as _;
    screen::session(handle).and_then(|s| s.frame.held().view_open(x, y, width, height, divide)).unwrap_or(0)
}

/// As [zest_screen_view_open], for a view that belongs to [owner] (a number other than 0 its
/// opener picks: a window's). Whoever knows that number can close every view of that owner with
/// [zest_screen_views_close], which is how a window's views go when the window's engine ended
/// without closing them.
#[cfg(any(feature = "vnc", feature = "rdp"))]
#[unsafe(no_mangle)]
pub extern "C" fn zest_screen_view_open_owned(
    handle: u64,
    owner: u64,
    x: u32,
    y: u32,
    width: u32,
    height: u32,
    divide: u32,
) -> u32 {
    use screen::LockAnyway as _;
    screen::session(handle).and_then(|s| s.frame.held().view_open_for(owner, x, y, width, height, divide)).unwrap_or(0)
}

/// Closes view [view] of the session where it is [owner]'s ([zest_screen_view_open_owned]):
/// how an owner closes a view of its own. Nothing where the view of that number is not that
/// owner's: its views may have been closed for it ([zest_screen_views_close]) and the number
/// given to another view since.
#[cfg(any(feature = "vnc", feature = "rdp"))]
#[unsafe(no_mangle)]
pub extern "C" fn zest_screen_view_close_owned(handle: u64, view: u32, owner: u64) {
    use screen::LockAnyway as _;
    if let Some(s) = screen::session(handle) {
        s.frame.held().view_close_of(owner, view);
    }
}

/// Closes every view of the session that [owner] opened ([zest_screen_view_open_owned]; an
/// [owner] of 0 closes none). Returns how many it closed; 0 where the session is gone (it took
/// its views with it).
#[cfg(any(feature = "vnc", feature = "rdp"))]
#[unsafe(no_mangle)]
pub extern "C" fn zest_screen_views_close(handle: u64, owner: u64) -> u32 {
    use screen::LockAnyway as _;
    screen::session(handle).map_or(0, |s| s.frame.held().views_close_of(owner) as u32)
}

/// How many views the session has open (0 where it is gone).
#[cfg(any(feature = "vnc", feature = "rdp"))]
#[unsafe(no_mangle)]
pub extern "C" fn zest_screen_views_open(handle: u64) -> u32 {
    use screen::LockAnyway as _;
    screen::session(handle).map_or(0, |s| s.frame.held().views_open() as u32)
}

/// A view's changed tiles, as [zest_screen_take_frame] gives the picture's: their places from
/// the view's own corner, the packet's size the view's (free it with `zest_screen_free_frame`).
/// Null when nothing in it changed, or when the session or the view is gone
/// ([zest_screen_view_alive] tells which).
#[cfg(any(feature = "vnc", feature = "rdp"))]
#[unsafe(no_mangle)]
pub extern "C" fn zest_screen_view_take_frame(handle: u64, view: u32) -> *mut screen::FramePacket {
    use screen::LockAnyway as _;
    screen::session(handle)
        .and_then(|s| s.frame.held().view_take(view, screen::now_us()))
        .unwrap_or(std::ptr::null_mut())
}

/// 1 while the session is there and the view is open, else 0: a window reading a view stops
/// when its session has ended.
#[cfg(any(feature = "vnc", feature = "rdp"))]
#[unsafe(no_mangle)]
pub extern "C" fn zest_screen_view_alive(handle: u64, view: u32) -> i32 {
    use screen::LockAnyway as _;
    i32::from(screen::session(handle).is_some_and(|s| s.frame.held().view_is_open(view)))
}

/// Closes a view. Nothing where the session or the view is gone already (a session that ends
/// takes its views with it).
#[cfg(any(feature = "vnc", feature = "rdp"))]
#[unsafe(no_mangle)]
pub extern "C" fn zest_screen_view_close(handle: u64, view: u32) {
    use screen::LockAnyway as _;
    if let Some(s) = screen::session(handle) {
        s.frame.held().view_close(view);
    }
}

/// The displays the remote should have from now on (4.0): JSON (UTF-8, `len` bytes), a
/// list of `{"x", "y", "width", "height", "scale", "primary"}` as the open request's `displays`.
/// RDP asks the server for them on the display control channel where it has one; a layout a
/// server does not take is not asked for, and the app is told why (INFO, `layout_refused`).
/// VNC ignores it. Returns 0, or -1 where the JSON is not such a list (nothing is asked then).
///
/// # Safety
/// [json] must be null or point at [len] readable bytes for the duration of the call.
#[cfg(any(feature = "vnc", feature = "rdp"))]
#[unsafe(no_mangle)]
pub unsafe extern "C" fn zest_screen_displays(handle: u64, json: *const u8, len: usize) -> i32 {
    if json.is_null() || len == 0 {
        return -1;
    }
    // SAFETY: as the caller promises.
    let bytes = unsafe { std::slice::from_raw_parts(json, len) };
    let Ok(displays) = serde_json::from_slice::<Vec<screen::DisplaySpec>>(bytes) else { return -1 };
    if let Some(s) = screen::session(handle) {
        s.commands.push(screen::Command::Layout(displays));
    }
    0
}

/// The channel failed (`reason` 1: the SSH connection or channel, 2: the network under it), with
/// a message (UTF-8, `len` bytes): the engine reads an error after what was fed, and the session
/// closes with that reason. `zest_screen_feed_end` is the clean end (the server closed it).
///
/// # Safety
/// [message] must be null or point at [len] readable bytes for the duration of the call.
#[cfg(any(feature = "vnc", feature = "rdp"))]
#[unsafe(no_mangle)]
pub unsafe extern "C" fn zest_screen_feed_fail(handle: u64, reason: u32, message: *const u8, len: usize) {
    let Some(s) = screen::session(handle) else { return };
    let text = if message.is_null() || len == 0 {
        String::from("the connection failed")
    } else {
        // SAFETY: as the caller promises.
        String::from_utf8_lossy(unsafe { std::slice::from_raw_parts(message, len) }).into_owned()
    };
    let reason = if reason == 2 { screen::CloseReason::Network } else { screen::CloseReason::Ssh };
    s.pipe.end_with(screen::TransportEnd::Failed { reason, message: text });
}

/// Text for the remote clipboard (UTF-8, `len` bytes; anything not UTF-8 is replaced, and text
/// over 1 MiB is cut there). VNC sends it as the extended clipboard's UTF-8 when the server has
/// it, else as Latin-1 (RFC 6143). Returns at once.
///
/// # Safety
/// [text] must be null or point at [len] readable bytes for the duration of the call.
#[cfg(any(feature = "vnc", feature = "rdp"))]
#[unsafe(no_mangle)]
pub unsafe extern "C" fn zest_screen_clipboard(handle: u64, text: *const u8, len: usize) {
    let Some(s) = screen::session(handle) else { return };
    let text = if text.is_null() || len == 0 {
        String::new()
    } else {
        // SAFETY: as the caller promises.
        String::from_utf8_lossy(unsafe { std::slice::from_raw_parts(text, len) }).into_owned()
    };
    s.commands.push(screen::Command::Clipboard(text));
}

/// Whether the clipboard is shared with the remote from now on (`on` not 0) or no longer (0).
/// Off wipes the text given by [zest_screen_clipboard] in the engine, tells the server there is
/// none, answers its requests for it with no text, and keeps none that is given meanwhile. For an
/// RDP session that has the clipboard's channel (the open request's `rdp_clipboard`) off also
/// takes none of the server's, and on asks for the server's text where it has some; an RDP
/// session without the channel has nothing to do. A VNC session shares until it is told
/// otherwise. Returns at once.
#[cfg(any(feature = "vnc", feature = "rdp"))]
#[unsafe(no_mangle)]
pub extern "C" fn zest_screen_clipboard_share(handle: u64, on: i32) {
    let Some(s) = screen::session(handle) else { return };
    s.commands.push(screen::Command::ClipboardShare(on != 0));
}

/// Whether the remote's sound is played from now on (`on` not 0) or not (0): for an RDP session
/// whose open request asked for sound (`rdp_sound`) on a device with an output. Off empties what
/// waits to be played. Nothing otherwise. Returns at once.
#[cfg(any(feature = "vnc", feature = "rdp"))]
#[unsafe(no_mangle)]
pub extern "C" fn zest_screen_sound(handle: u64, on: i32) {
    let Some(s) = screen::session(handle) else { return };
    s.commands.push(screen::Command::Sound(on != 0));
}

/// The app is hidden: the server stops sending (VNC: no update requests, continuous updates off;
/// RDP: Suppress Output). Returns at once.
#[cfg(any(feature = "vnc", feature = "rdp"))]
#[unsafe(no_mangle)]
pub extern "C" fn zest_screen_pause(handle: u64) {
    if let Some(s) = screen::session(handle) {
        s.commands.push(screen::Command::Pause);
    }
}

/// Back from [zest_screen_pause]: updates again, the whole screen first. Returns at once.
#[cfg(any(feature = "vnc", feature = "rdp"))]
#[unsafe(no_mangle)]
pub extern "C" fn zest_screen_resume(handle: u64) {
    if let Some(s) = screen::session(handle) {
        s.commands.push(screen::Command::Resume);
    }
}

/// Asks the server for the whole screen again. Returns at once.
#[cfg(any(feature = "vnc", feature = "rdp"))]
#[unsafe(no_mangle)]
pub extern "C" fn zest_screen_full_refresh(handle: u64) {
    if let Some(s) = screen::session(handle) {
        s.commands.push(screen::Command::FullRefresh);
    }
}

/// The tiles that changed since the last call, packed (free with [zest_screen_free_frame]), or
/// null when none did. Returns at once (a copy of the changed pixels under the picture's lock).
#[cfg(any(feature = "vnc", feature = "rdp"))]
#[unsafe(no_mangle)]
pub extern "C" fn zest_screen_take_frame(handle: u64) -> *mut screen::FramePacket {
    let Some(s) = screen::session(handle) else { return std::ptr::null_mut() };
    let now = screen::now_us();
    screen::LockAnyway::held(&*s.frame).take(now).unwrap_or(std::ptr::null_mut())
}

/// Frees a packet of [zest_screen_take_frame].
///
/// # Safety
/// [packet] must be null or a packet [zest_screen_take_frame] returned, freed once.
#[cfg(any(feature = "vnc", feature = "rdp"))]
#[unsafe(no_mangle)]
pub unsafe extern "C" fn zest_screen_free_frame(packet: *mut screen::FramePacket) {
    // SAFETY: as the caller promises.
    unsafe { screen::free_packet(packet) }
}

/// A texture for a Flutter engine to draw a picture from, updated in place (4.3,
/// screen::texture): its number, or 0 where too many are open.
#[cfg(any(feature = "vnc", feature = "rdp"))]
#[unsafe(no_mangle)]
pub extern "C" fn zest_texture_open() -> u64 {
    screen::texture::open()
}

/// One tile of a frame of [width] by [height] into texture [id]: [w] by [h] RGBA pixels at [x],
/// [y] ([len] bytes at [pixels]). A frame of another size makes the picture that size first.
/// 1 where it was taken, 0 where not (no such texture, a tile outside its frame, too few bytes).
///
/// # Safety
/// [pixels] must hold [len] readable bytes.
#[cfg(any(feature = "vnc", feature = "rdp"))]
#[unsafe(no_mangle)]
#[allow(clippy::too_many_arguments)]
pub unsafe extern "C" fn zest_texture_put(
    id: u64,
    width: u32,
    height: u32,
    x: u32,
    y: u32,
    w: u32,
    h: u32,
    pixels: *const u8,
    len: usize,
) -> i32 {
    let Some(texture) = screen::texture::get(id) else { return 0 };
    if pixels.is_null() {
        return 0;
    }
    // SAFETY: as the caller promises.
    let pixels = unsafe { std::slice::from_raw_parts(pixels, len) };
    i32::from(texture.put(width, height, x, y, w, h, pixels))
}

/// No picture in texture [id] until its next frame.
#[cfg(any(feature = "vnc", feature = "rdp"))]
#[unsafe(no_mangle)]
pub extern "C" fn zest_texture_clear(id: u64) {
    if let Some(texture) = screen::texture::get(id) {
        texture.clear();
    }
}

/// Lets texture [id] go (an engine reading it keeps what it reads until it is done).
#[cfg(any(feature = "vnc", feature = "rdp"))]
#[unsafe(no_mangle)]
pub extern "C" fn zest_texture_free(id: u64) {
    screen::texture::free(id)
}

/// What a Windows engine's pixel buffer texture calls (FlutterDesktopPixelBufferTextureCallback),
/// its user data a texture's number: the app's runner registers it with that number.
///
/// # Safety
/// What it returns is read only until its release callback is called, once, as an engine does
/// with such a callback. A call while what it lent last is still out returns null.
#[cfg(any(feature = "vnc", feature = "rdp"))]
#[unsafe(no_mangle)]
pub unsafe extern "C" fn zest_texture_pixel_buffer(
    width: usize,
    height: usize,
    user_data: *mut std::ffi::c_void,
) -> *const screen::texture::PixelBuffer {
    // SAFETY: as the caller promises.
    unsafe { screen::texture::pixel_buffer(width, height, user_data) }
}

/// A frame is in texture [id]: what changed is posted to the surface it was given (Android, 5.0;
/// screen::texture::Poster, on a thread of the texture's own). 1 where it will be, 0 where the
/// texture has no surface (none yet, or none on this platform).
#[cfg(any(feature = "vnc", feature = "rdp"))]
#[unsafe(no_mangle)]
pub extern "C" fn zest_texture_post(id: u64) -> i32 {
    screen::texture::get(id).map_or(0, |t| i32::from(t.request_post()))
}

/// The times texture [id]'s picture went into what the engine draws so far (a lend to a pixel
/// buffer texture, a runner's buffer written, a post to a surface); 0 where there is no such
/// texture. With [zest_texture_waiting] it tells a picture that does not reach the screen.
#[cfg(any(feature = "vnc", feature = "rdp"))]
#[unsafe(no_mangle)]
pub extern "C" fn zest_texture_shown(id: u64) -> u64 {
    screen::texture::get(id).map_or(0, |t| t.shown())
}

/// 1 where something of texture [id]'s picture was tried to be taken and is still owed: its
/// surface was not posted all that changed, or its runner asked for the size and has written no
/// buffer since. 0 otherwise (also for a texture nothing draws, and where there is none).
#[cfg(any(feature = "vnc", feature = "rdp"))]
#[unsafe(no_mangle)]
pub extern "C" fn zest_texture_waiting(id: u64) -> i32 {
    screen::texture::get(id).map_or(0, |t| i32::from(t.waiting()))
}

/// Why texture [id]'s picture last could not go into what the engine draws
/// (screen::texture::fault): 0 it always could, 1 the surface took no buffers of its size, 2 the
/// surface gave no buffer, 3 a buffer of another shape, 4 the runner's buffer was refused, 5 the
/// runner wrote no buffer, 6 no thread to post from.
#[cfg(any(feature = "vnc", feature = "rdp"))]
#[unsafe(no_mangle)]
pub extern "C" fn zest_texture_fault(id: u64) -> u32 {
    screen::texture::get(id).map_or(0, |t| t.fault())
}

/// The size of texture [id]'s picture into [width] and [height]: 1, or 0 where there is no such
/// texture or no picture in it (iOS's and macOS's runners, on the engine's raster thread, before
/// they write a buffer with [zest_texture_write]: an ask no write follows is remembered, see
/// [zest_texture_waiting]).
///
/// # Safety
/// [width] and [height] must be null or writable.
#[cfg(any(feature = "vnc", feature = "rdp"))]
#[unsafe(no_mangle)]
pub unsafe extern "C" fn zest_texture_size(id: u64, width: *mut u32, height: *mut u32) -> i32 {
    let (w, h) = screen::texture::get(id).map_or((0, 0), |t| t.size_to_write());
    // SAFETY: as the caller promises.
    unsafe {
        if !width.is_null() {
            *width = w;
        }
        if !height.is_null() {
            *height = h;
        }
    }
    i32::from(w > 0 && h > 0)
}

/// Texture [id]'s picture into the runner's buffer [slot] (iOS's and macOS's pixel buffers, 5.0):
/// [width] by [height] BGRA pixels at [dst], rows [stride] bytes apart, locked for the CPU. Only
/// what that buffer lacks since it was last written is copied, all of it where [fresh] is not 0.
/// 1 written; 0 no picture (the engine draws what it had); -1 the picture is of another size
/// (ask its size again); -2 refused (no such texture or slot, a buffer too small).
///
/// # Safety
/// [dst] must be null or hold `stride * height` writable bytes, called on one thread for a
/// texture (the engine's raster thread).
#[cfg(any(feature = "vnc", feature = "rdp"))]
#[unsafe(no_mangle)]
pub unsafe extern "C" fn zest_texture_write(
    id: u64,
    slot: u32,
    dst: *mut u8,
    stride: usize,
    width: u32,
    height: u32,
    fresh: u8,
) -> i32 {
    use screen::texture::Wrote;
    let Some(texture) = screen::texture::get(id) else { return -2 };
    if dst.is_null() || width == 0 || height == 0 {
        return -2;
    }
    let Some(len) = stride.checked_mul(height as usize) else { return -2 };
    // SAFETY: as the caller promises.
    let dst = unsafe { std::slice::from_raw_parts_mut(dst, len) };
    match texture.write(slot as usize, dst, stride, width, height, fresh != 0) {
        Wrote::Written => 1,
        Wrote::NoPicture => 0,
        Wrote::OtherSize => -1,
        Wrote::Refused => -2,
    }
}

/// Frees bytes a callback handed over.
///
/// # Safety
/// [data] and [len] must be a pair a callback gave, freed once.
#[cfg(any(feature = "vnc", feature = "rdp"))]
#[unsafe(no_mangle)]
pub unsafe extern "C" fn zest_screen_free_bytes(data: *mut u8, len: usize) {
    // SAFETY: as the caller promises.
    unsafe { screen::free_bytes(data, len) }
}

/// Microseconds on the clock frames are stamped with (for latency figures).
#[cfg(any(feature = "vnc", feature = "rdp"))]
#[unsafe(no_mangle)]
pub extern "C" fn zest_screen_now_us() -> i64 {
    screen::now_us()
}

/// Ends the session. Returns within a few milliseconds whatever the session is busy with; its
/// last callback, CLOSED, may come after this returns (keep the callback until then).
#[cfg(any(feature = "vnc", feature = "rdp"))]
#[unsafe(no_mangle)]
pub extern "C" fn zest_screen_close(handle: u64) {
    screen::close(handle)
}

/// The caller is done with session [handle]'s callback: nothing calls it from now on. Returns once
/// no call to it is under way; the callback may go then.
#[cfg(any(feature = "vnc", feature = "rdp"))]
#[unsafe(no_mangle)]
pub extern "C" fn zest_screen_release(handle: u64) {
    screen::release(handle)
}

/// A Dart `NativeFinalizer`'s: the isolate that made session [token]'s callback (its handle, as a
/// pointer's address) is gone. Nothing calls the callback again, and the session ends.
#[cfg(any(feature = "vnc", feature = "rdp"))]
#[unsafe(no_mangle)]
pub extern "C" fn zest_screen_forget(token: *mut std::ffi::c_void) {
    screen::forget(token as usize as u64)
}

/// Ends every screen session there is, as [zest_screen_close] ends one: for a runner whose
/// engine is going while the process stays (Android's activity destroyed under a running
/// service), when nothing is left that could end them one by one. Returns how many it ended.
#[cfg(any(feature = "vnc", feature = "rdp"))]
#[unsafe(no_mangle)]
pub extern "C" fn zest_screen_close_all() -> u32 {
    screen::close_all() as u32
}

/// Mosh (4.0, feature "mosh"): starts a session from a JSON request (mosh::OpenRequest: the
/// server's addresses, the port and key mosh-server printed, the terminal's size) on a thread of
/// its own. Returns its handle, or 0 when the request is wrong. Everything later comes through
/// [callback] (mosh::event), CLOSED last; [zest_mosh_close] must be called, and CLOSED have come
/// (or [zest_mosh_release] have returned),
/// before [callback] goes. The request holds the session key: the caller wipes its copy once
/// this returns.
///
/// # Safety
/// [request] must be a valid NUL-terminated string; [callback] must stay callable from any thread
/// until the session's CLOSED callback came.
#[cfg(feature = "mosh")]
#[unsafe(no_mangle)]
pub unsafe extern "C" fn zest_mosh_open(request: *const c_char, callback: mosh::Callback) -> u64 {
    if request.is_null() {
        return 0;
    }
    // SAFETY: the caller hands a valid NUL-terminated string.
    // Read in place: a request that is not UTF-8 is refused, never mended (to_string_lossy would
    // make a copy of the text, the session key in it, that nothing wipes).
    let Ok(request) = unsafe { CStr::from_ptr(request) }.to_str() else { return 0 };
    mosh::open(request, callback).unwrap_or(0)
}

/// What was typed (bytes as the terminal sends them), for the server. Returns at once.
///
/// # Safety
/// [data] must point at [len] readable bytes (or be null with 0).
#[cfg(feature = "mosh")]
#[unsafe(no_mangle)]
pub unsafe extern "C" fn zest_mosh_keys(handle: u64, data: *const u8, len: usize) {
    if data.is_null() || len == 0 {
        return;
    }
    // SAFETY: the caller hands len readable bytes.
    mosh::keys(handle, unsafe { std::slice::from_raw_parts(data, len) });
}

/// The terminal's size in characters. Returns at once.
#[cfg(feature = "mosh")]
#[unsafe(no_mangle)]
pub extern "C" fn zest_mosh_resize(handle: u64, cols: u32, rows: u32) {
    let c = |v: u32| v.clamp(1, u32::from(u16::MAX)) as u16;
    mosh::resize(handle, c(cols), c(rows));
}

/// Ends the session: the server is told (the shell on the host ends) and its acknowledgement
/// waited for up to two seconds on the session's thread. Returns at once; CLOSED comes last.
#[cfg(feature = "mosh")]
#[unsafe(no_mangle)]
pub extern "C" fn zest_mosh_close(handle: u64) {
    mosh::close(handle)
}

/// The caller is done with Mosh session [handle]'s callback: nothing calls it from now on.
/// Returns once no call to it is under way; the callback may go then.
#[cfg(feature = "mosh")]
#[unsafe(no_mangle)]
pub extern "C" fn zest_mosh_release(handle: u64) {
    mosh::release(handle)
}

/// A Dart `NativeFinalizer`'s: the isolate that made Mosh session [token]'s callback (its handle,
/// as a pointer's address) is gone. Nothing calls the callback again, and the session ends.
#[cfg(feature = "mosh")]
#[unsafe(no_mangle)]
pub extern "C" fn zest_mosh_forget(token: *mut std::ffi::c_void) {
    mosh::forget(token as usize as u64)
}

/// Frees bytes a Mosh callback handed over.
///
/// # Safety
/// [data] and [len] must be a pair a callback gave, freed once.
#[cfg(feature = "mosh")]
#[unsafe(no_mangle)]
pub unsafe extern "C" fn zest_mosh_free_bytes(data: *mut u8, len: usize) {
    // SAFETY: as the caller promises.
    unsafe { mosh::free_bytes(data, len) }
}

/// Scripting (5.0, feature "script"): starts a run from a JSON request (script::OpenRequest: the
/// script, the app's API layer, the time limit) on a thread of its own. Returns its handle, or 0
/// when the request is not one. Everything later comes through [callback] (script::event): the
/// script's calls to the app, its output, DONE last; [callback] must stay callable until DONE.
///
/// # Safety
/// [request] must be a valid NUL-terminated string; [callback] must stay callable from any thread
/// until the run's DONE callback came.
#[cfg(feature = "script")]
#[unsafe(no_mangle)]
pub unsafe extern "C" fn zest_script_open(request: *const c_char, callback: script::Callback) -> u64 {
    if request.is_null() {
        return 0;
    }
    // SAFETY: the caller hands a valid NUL-terminated string.
    let Ok(request) = unsafe { CStr::from_ptr(request) }.to_str() else { return 0 };
    script::open(request, callback).unwrap_or(0)
}

/// The app's answer to call [id] of run [handle]: [data] is [len] bytes of JSON, the call's value
/// where [ok] is not 0, else an error (`{"message": ..., "code": ...}`). Returns at once; an
/// answer to a run that ended, or to a call already answered, is dropped.
///
/// # Safety
/// [data] must point at [len] readable bytes (or be null with 0).
#[cfg(feature = "script")]
#[unsafe(no_mangle)]
pub unsafe extern "C" fn zest_script_answer(handle: u64, id: u64, ok: u8, data: *const u8, len: usize) {
    let bytes: &[u8] = if data.is_null() || len == 0 {
        &[]
    } else {
        // SAFETY: the caller hands len readable bytes.
        unsafe { std::slice::from_raw_parts(data, len) }
    };
    let json = String::from_utf8_lossy(bytes).into_owned();
    script::answer(handle, id, ok != 0, json)
}

/// Stops run [handle]. Returns at once; the run ends within ~100 ms, DONE last.
#[cfg(feature = "script")]
#[unsafe(no_mangle)]
pub extern "C" fn zest_script_stop(handle: u64) {
    script::stop(handle)
}

/// The app ends run [handle] without the engine, which did not end in time after Stop or its time
/// limit (script::abandon): its place among the runs going at once is given back, and its thread
/// goes on to its end (DONE still comes, last). Returns how many such threads are going now, or -1
/// where the run keeps its place (too many of them already, or the run has ended).
#[cfg(feature = "script")]
#[unsafe(no_mangle)]
pub extern "C" fn zest_script_abandon(handle: u64) -> i32 {
    script::abandon(handle).map_or(-1, |n| n.min(i32::MAX as usize) as i32)
}

/// The caller is done with run [handle]'s callback: nothing calls it from now on. Returns once no
/// call to it is under way; the callback may go then.
#[cfg(feature = "script")]
#[unsafe(no_mangle)]
pub extern "C" fn zest_script_release(handle: u64) {
    script::release(handle)
}

/// A Dart `NativeFinalizer`'s: the isolate that made run [token]'s callback (its handle, as a
/// pointer's address) is gone. Nothing calls the callback again, and the run is stopped.
#[cfg(feature = "script")]
#[unsafe(no_mangle)]
pub extern "C" fn zest_script_forget(token: *mut std::ffi::c_void) {
    script::forget(token as usize as u64)
}

/// Frees bytes a script callback handed over.
///
/// # Safety
/// [data] and [len] must be a pair a callback gave, freed once.
#[cfg(feature = "script")]
#[unsafe(no_mangle)]
pub unsafe extern "C" fn zest_script_free_bytes(data: *mut u8, len: usize) {
    // SAFETY: as the caller promises.
    unsafe { script::free_bytes(data, len) }
}

/// Lists available local serial ports as JSON (`{"ports":[...]}`), freed with [zest_string_free].
#[unsafe(no_mangle)]
pub extern "C" fn zest_serial_list_ports() -> *mut c_char {
    CString::new(serial::list_ports_json()).unwrap_or_default().into_raw()
}

/// Opens a local serial port from a JSON [serial::SerialOpenConfig] on a thread of its own. Returns
/// its handle at once, or 0 where no thread could start. Everything later comes through [callback]
/// (serial::event), why it did not open included; CLOSED last.
///
/// # Safety
/// [config_json] must be a valid NUL-terminated string; [callback] must stay callable from any
/// thread until CLOSED came or [zest_serial_release] returned.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn zest_serial_start(config_json: *const c_char, callback: callback::Callback) -> u64 {
    if config_json.is_null() {
        return 0;
    }
    // SAFETY: the caller hands a valid NUL-terminated string.
    serial::start(&unsafe { CStr::from_ptr(config_json) }.to_string_lossy(), callback)
}

/// Queues [len] bytes for serial port [handle] and returns at once: 1, or 0 where the port is
/// closed or far too much waits already.
///
/// # Safety
/// [data] must point at [len] readable bytes (or be null with 0).
#[unsafe(no_mangle)]
pub unsafe extern "C" fn zest_serial_write(handle: u64, data: *const u8, len: usize) -> i32 {
    if data.is_null() || len == 0 {
        return 1;
    }
    // SAFETY: the caller hands len readable bytes.
    i32::from(serial::write(handle, unsafe { std::slice::from_raw_parts(data, len) }))
}

/// Closes serial port [handle]. Returns at once; CLOSED comes last, when the system has it back.
#[unsafe(no_mangle)]
pub extern "C" fn zest_serial_close(handle: u64) {
    serial::close(handle);
}

/// The caller is done with serial port [handle]'s callback: nothing calls it from now on. Returns
/// once no call to it is under way; the callback may go then.
#[unsafe(no_mangle)]
pub extern "C" fn zest_serial_release(handle: u64) {
    serial::release(handle);
}

/// A Dart `NativeFinalizer`'s: the isolate that made serial port [token]'s callback (its handle, as
/// a pointer's address) is gone. Nothing calls the callback again, and the port is closed.
#[unsafe(no_mangle)]
pub extern "C" fn zest_serial_forget(token: *mut std::ffi::c_void) {
    serial::forget(token as usize as u64);
}

/// Frees bytes a serial callback handed over.
///
/// # Safety
/// [data] and [len] must be a pair a callback gave, freed once.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn zest_serial_free_bytes(data: *mut u8, len: usize) {
    // SAFETY: as the caller promises.
    unsafe { serial::free_bytes(data, len) }
}

/// Frees a string this library returned.
///
/// # Safety
/// [s] must be null or a string [zest_ftps_call] returned, freed once.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn zest_string_free(s: *mut c_char) {
    if !s.is_null() {
        // SAFETY: made by CString::into_raw above, and freed once.
        drop(unsafe { CString::from_raw(s) });
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn version_is_a_c_string() {
        let s = unsafe { CStr::from_ptr(zest_native_version()) };
        assert_eq!(s.to_str().unwrap(), concat!("zest_native ", env!("CARGO_PKG_VERSION")));
    }

    #[test]
    fn a_call_round_trips_through_c_strings() {
        let id = zest_ftps_open();
        let req = CString::new(r#"{"op":"pwd"}"#).unwrap();
        let out = unsafe { zest_ftps_call(id, req.as_ptr()) };
        let text = unsafe { CStr::from_ptr(out) }.to_str().unwrap().to_string();
        unsafe { zest_string_free(out) };
        zest_ftps_close(id);
        assert!(text.contains("\"closed\""), "{text}");
    }
}
