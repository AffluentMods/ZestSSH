//! The attended question on Windows, drawn by the helper in the person's session (question.rs says when it
//! is asked). A message box of Windows' own: Yes and No, No the default button, on top of everything, and
//! closed with No when nobody answers in time.
//!
//! Yes takes a deliberate click. The box comes up while the person may be typing or clicking elsewhere, so
//! no key can answer Yes (not Y, not Enter or Space on a button that has the focus, not Tab to it): the
//! keyboard can say No (N) and nothing else; and for the first [GRACE] no click counts at all, so that a
//! click meant for what was there before lands on nothing ([let_through], a message filter on the box's
//! own thread).
//!
//! The helper runs with UI access (windows_pipes.rs), above the integrity of what the person's own
//! programs run with, so Windows lets none of them click the box, type into it or send it a message; an
//! elevated program still can (an administrator's own, as with everything else on the computer).
//!
//! While a viewer the person let in is there, the helper shows a mark ([ScreenMark]): a bar at the top of
//! the screen, on top of everything, that says the screen is being viewed and stops the viewer when it is
//! clicked. Like the box, nothing the person's own programs run can hide it or click it for them.
//!
//! English only in the spike; the Host's own wording and languages come with it.

use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::time::{Duration, Instant};

use windows::core::{w, BOOL, HSTRING};
use windows::Win32::Foundation::{HWND, LPARAM, WPARAM};
use windows::Win32::System::Threading::GetCurrentThreadId;
use windows::Win32::Foundation::LRESULT;
use windows::Win32::UI::WindowsAndMessaging::{
    CallNextHookEx, CreateWindowExW, DestroyWindow, DispatchMessageW, EnumThreadWindows, GetClassNameW, GetMessageW,
    GetSystemMetrics, MessageBoxW, PostMessageW, PostThreadMessageW, SetWindowsHookExW, TranslateMessage,
    UnhookWindowsHookEx, IDNO, IDYES, MB_DEFBUTTON2, MB_ICONQUESTION, MB_SETFOREGROUND, MB_SYSTEMMODAL, MB_YESNO, MSG,
    MSGF_DIALOGBOX, SM_CXSCREEN, WH_MSGFILTER, WM_COMMAND, WM_LBUTTONUP, WM_QUIT, WS_BORDER, WS_EX_NOACTIVATE,
    WS_EX_TOOLWINDOW, WS_EX_TOPMOST, WS_POPUP, WS_VISIBLE,
};

use crate::question::{Mark, Shown};

/// The box's title (a test finds the box by it).
pub const TITLE: &str = "ZestSSH Host";

/// What the box asks, with the [seconds] it waits.
pub fn wording(seconds: u16) -> String {
    format!(
        "Someone signed in to this computer through SSH, as an administrator, asks to see and control this \
         screen with ZestSSH.\n\nAllow it? Only a click on Yes allows it.\n\nNo is chosen if this is not answered \
         within {seconds} seconds."
    )
}

/// How long after the box appears no click on it counts.
pub const GRACE: Duration = Duration::from_millis(1500);

/// Whether a message to the box goes through, [shown_for] after it appeared. [key] is the message's wParam
/// (a key's virtual key or character). Keys: only N (No) and Escape; mouse buttons: none during [GRACE];
/// everything else (painting, the pointer moving, the closer's No) goes through.
pub fn let_through(message: u32, key: usize, shown_for: Duration) -> bool {
    const KEYS: std::ops::RangeInclusive<u32> = 0x0100..=0x0109;
    const KEY_DOWN_UP: [u32; 4] = [0x0100, 0x0101, 0x0104, 0x0105];
    const CHARS: [u32; 3] = [0x0102, 0x0106, 0x0109];
    const VK_N: usize = 0x4E;
    const VK_ESCAPE: usize = 0x1B;
    let button = (0x0201..=0x0209).contains(&message)
        || (0x020B..=0x020D).contains(&message)
        || (0x00A1..=0x00A9).contains(&message)
        || (0x00AB..=0x00AD).contains(&message);
    if KEYS.contains(&message) {
        return (KEY_DOWN_UP.contains(&message) && (key == VK_N || key == VK_ESCAPE))
            || (CHARS.contains(&message) && [usize::from(b'n'), usize::from(b'N'), VK_ESCAPE].contains(&key));
    }
    !(button && shown_for < GRACE)
}

thread_local! {
    /// When the box on this thread appeared (the filter runs on the box's own thread).
    static SHOWN_AT: std::cell::Cell<Option<Instant>> = const { std::cell::Cell::new(None) };
}

/// The message filter of the box's thread: what [let_through] refuses is dropped before the box sees it.
unsafe extern "system" fn filter(code: i32, wparam: WPARAM, lparam: LPARAM) -> LRESULT {
    if code == MSGF_DIALOGBOX as i32 && lparam.0 != 0 {
        // SAFETY: for a message filter, lparam points to the message about to be handled.
        let message = unsafe { &*(lparam.0 as *const MSG) };
        let shown_for = SHOWN_AT.with(|at| at.get()).map(|at| at.elapsed()).unwrap_or_default();
        if !let_through(message.message, message.wParam.0, shown_for) {
            return LRESULT(1);
        }
    }
    // SAFETY: the next hook in the chain, with what this one was given.
    unsafe { CallNextHookEx(None, code, wparam, lparam) }
}

/// Tells a dialog box of the thread that is being looked through to end with No.
unsafe extern "system" fn say_no(window: HWND, _: LPARAM) -> BOOL {
    let mut class = [0u16; 16];
    // SAFETY: the window is one EnumThreadWindows handed over; the buffer is this function's.
    unsafe {
        let n = GetClassNameW(window, &mut class) as usize;
        // (A dialog box's class: the message box is the thread's only one.)
        if String::from_utf16_lossy(&class[..n.min(class.len())]) == "#32770" {
            let _ = PostMessageW(Some(window), WM_COMMAND, WPARAM(IDNO.0 as usize), LPARAM(0));
        }
    }
    true.into()
}

/// Asks the person, on this thread, and waits [seconds] for them.
pub fn ask_person(seconds: u16) -> Shown {
    let (text, title) = (HSTRING::from(wording(seconds)), HSTRING::from(TITLE));
    // SAFETY: no arguments; this thread's id.
    let thread = unsafe { GetCurrentThreadId() };
    let done = Arc::new(AtomicBool::new(false));
    let timed_out = Arc::new(AtomicBool::new(false));
    let closer = {
        let (done, timed_out) = (done.clone(), timed_out.clone());
        std::thread::spawn(move || {
            let until = Instant::now() + Duration::from_secs(u64::from(seconds));
            while Instant::now() < until {
                if done.load(Ordering::SeqCst) {
                    return;
                }
                std::thread::sleep(Duration::from_millis(100));
            }
            // Out of time: the answer is No whatever is clicked from here on, and the box is told to go.
            timed_out.store(true, Ordering::SeqCst);
            while !done.load(Ordering::SeqCst) {
                // SAFETY: the callback is this module's and takes nothing through its parameter.
                unsafe {
                    let _ = EnumThreadWindows(thread, Some(say_no), LPARAM(0));
                }
                std::thread::sleep(Duration::from_millis(200));
            }
        })
    };
    // The box's keys and clicks go through [filter] first. Where the filter cannot be set the box is not
    // shown: the answer is No.
    SHOWN_AT.with(|at| at.set(Some(Instant::now())));
    // SAFETY: a filter for this thread alone, removed once the box is gone.
    let hook = unsafe { SetWindowsHookExW(WH_MSGFILTER, Some(filter), None, thread) };
    let said = match &hook {
        // SAFETY: both strings live through the call; no owner window.
        Ok(_) => unsafe {
            MessageBoxW(None, &text, &title, MB_YESNO | MB_ICONQUESTION | MB_DEFBUTTON2 | MB_SYSTEMMODAL | MB_SETFOREGROUND)
        },
        Err(_) => IDNO,
    };
    if let Ok(hook) = hook {
        // SAFETY: the filter this function set.
        unsafe {
            let _ = UnhookWindowsHookEx(hook);
        }
    }
    SHOWN_AT.with(|at| at.set(None));
    done.store(true, Ordering::SeqCst);
    let _ = closer.join();
    if timed_out.load(Ordering::SeqCst) {
        Shown::NoAnswer
    } else if said == IDYES {
        Shown::Yes
    } else {
        // No, or a box that could not be shown (0).
        Shown::No
    }
}

/// What the mark says (a test finds the mark by it).
pub const MARK_TEXT: &str = "ZestSSH Host: this screen is being viewed and controlled through SSH. Click here to stop.";

/// The mark's size, in pixels: a bar at the top of the screen, in the middle.
const MARK_WIDTH: i32 = 660;
const MARK_HEIGHT: i32 = 30;

/// The mark on the person's screen while a viewer is there: one of Windows' own buttons as a window of its
/// own, on top of everything, that takes no focus. A click on it calls the Stop it was shown with.
pub struct ScreenMark {
    /// The thread the mark's window lives on, while it is shown.
    shown: Option<(u32, std::thread::JoinHandle<()>)>,
    said: fn(&str),
}

impl ScreenMark {
    /// [said] is told when the mark is clicked, for the helper's log.
    pub fn new(said: fn(&str)) -> Self {
        Self { shown: None, said }
    }
}

impl Mark for ScreenMark {
    fn show(&mut self, stop: Box<dyn FnOnce() + Send>) {
        self.hide();
        let said = self.said;
        let (tx, rx) = std::sync::mpsc::channel();
        let thread = std::thread::spawn(move || {
            // SAFETY: the window is made, used and destroyed on this thread; the strings live through the
            // call that takes them; the message is this thread's own.
            unsafe {
                let x = ((GetSystemMetrics(SM_CXSCREEN) - MARK_WIDTH) / 2).max(0);
                let window = CreateWindowExW(
                    WS_EX_TOPMOST | WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE,
                    w!("BUTTON"),
                    &HSTRING::from(MARK_TEXT),
                    WS_POPUP | WS_VISIBLE | WS_BORDER,
                    x,
                    0,
                    MARK_WIDTH,
                    MARK_HEIGHT,
                    None,
                    None,
                    None,
                    None,
                );
                // (Said once the window is made: the thread takes messages from here on.)
                let _ = tx.send(GetCurrentThreadId());
                let Ok(window) = window else {
                    said("the mark could not be shown");
                    return;
                };
                let mut clicked = false;
                let mut message = MSG::default();
                // Until the mark is taken away (WM_QUIT) or clicked.
                while GetMessageW(&mut message, None, 0, 0).0 > 0 {
                    if message.hwnd == window && message.message == WM_LBUTTONUP {
                        clicked = true;
                        break;
                    }
                    let _ = TranslateMessage(&message);
                    DispatchMessageW(&message);
                }
                let _ = DestroyWindow(window);
                if clicked {
                    said("the person clicked the mark: the viewer is stopped");
                    stop();
                }
            }
        });
        if let Ok(id) = rx.recv() {
            self.shown = Some((id, thread));
        }
    }

    fn hide(&mut self) {
        if let Some((id, thread)) = self.shown.take() {
            // SAFETY: a message with nothing in it, to a thread of this process (or one that has ended).
            unsafe {
                let _ = PostThreadMessageW(id, WM_QUIT, WPARAM(0), LPARAM(0));
            }
            let _ = thread.join();
        }
    }
}

impl Drop for ScreenMark {
    fn drop(&mut self) {
        self.hide();
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    // (The box and the mark are shown only on the test VM, tool/host/test_rdp_split_vm.ps1: never on this
    // PC.)
    #[test]
    fn the_question_says_what_is_asked_who_asks_and_what_no_answer_means() {
        let text = wording(60);
        for part in ["through SSH", "administrator", "see and control this screen", "Allow it?", "click on Yes", "No is chosen", "60 seconds"] {
            assert!(text.contains(part), "{part}: {text}");
        }
    }

    const WM_KEYDOWN: u32 = 0x0100;
    const WM_KEYUP: u32 = 0x0101;
    const WM_CHAR: u32 = 0x0102;
    const WM_SYSKEYDOWN: u32 = 0x0104;
    const WM_SYSCHAR: u32 = 0x0106;
    const WM_LBUTTONDOWN: u32 = 0x0201;
    const WM_LBUTTONUP_: u32 = 0x0202;
    const WM_LBUTTONDBLCLK: u32 = 0x0203;
    const WM_NCLBUTTONDOWN: u32 = 0x00A1;
    const WM_MOUSEMOVE: u32 = 0x0200;
    const WM_PAINT: u32 = 0x000F;
    const WM_TIMER: u32 = 0x0113;

    // A stray key never says Yes: before, a Y typed as the box came up (or Tab and Enter, or Space on a
    // button) let the viewer in. Every key that could reach Yes is dropped, at any time.
    #[test]
    fn no_key_can_say_yes() {
        let late = Duration::from_secs(30);
        // Y, Enter, Space, Tab, the arrows, Alt, another letter.
        let keys = [0x59usize, 0x0D, 0x20, 0x09, 0x25, 0x26, 0x27, 0x28, 0x12, 0x41];
        for message in [WM_KEYDOWN, WM_KEYUP, WM_SYSKEYDOWN] {
            for key in keys {
                assert!(!let_through(message, key, late), "key {key:#x} ({message:#x}) went through");
            }
        }
        for message in [WM_CHAR, WM_SYSCHAR] {
            for ch in ['y', 'Y', '\r', ' ', '\t'] {
                assert!(!let_through(message, ch as usize, late), "{ch:?} ({message:#x}) went through");
            }
        }
    }

    #[test]
    fn the_keyboard_can_still_say_no() {
        for at in [Duration::ZERO, Duration::from_secs(30)] {
            assert!(let_through(WM_KEYDOWN, 0x4E, at));
            assert!(let_through(WM_KEYUP, 0x4E, at));
            assert!(let_through(WM_CHAR, 'n' as usize, at));
            assert!(let_through(WM_SYSCHAR, 'n' as usize, at));
            assert!(let_through(WM_KEYDOWN, 0x1B, at));
        }
    }

    // A click meant for what was under the pointer as the box came up lands on nothing.
    #[test]
    fn a_click_counts_only_once_the_box_has_been_there_a_moment() {
        for message in [WM_LBUTTONDOWN, WM_LBUTTONUP_, WM_LBUTTONDBLCLK, WM_NCLBUTTONDOWN] {
            assert!(!let_through(message, 0, Duration::ZERO));
            assert!(!let_through(message, 0, GRACE - Duration::from_millis(1)));
            assert!(let_through(message, 0, GRACE));
        }
        // What is not a key or a click always goes through: the box must paint, and be closed with No.
        for message in [WM_MOUSEMOVE, WM_PAINT, WM_TIMER, WM_COMMAND] {
            assert!(let_through(message, 0, Duration::ZERO));
        }
    }
}
