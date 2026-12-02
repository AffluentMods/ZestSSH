//! Windows: the viewer's input put into this computer through SendInput, in the session of the person
//! whose screen it is (the per-session helper's). What is sent is made by the pure functions below,
//! tested without sending anything.

use core::mem::size_of;
use core::sync::atomic::{AtomicU32, AtomicU64, Ordering};

use windows::Win32::UI::Input::KeyboardAndMouse::{
    SendInput, INPUT, INPUT_0, INPUT_KEYBOARD, INPUT_MOUSE, KEYBDINPUT, KEYBD_EVENT_FLAGS, KEYEVENTF_EXTENDEDKEY,
    KEYEVENTF_KEYUP, KEYEVENTF_SCANCODE, KEYEVENTF_UNICODE, MOUSEEVENTF_ABSOLUTE, MOUSEEVENTF_HWHEEL,
    MOUSEEVENTF_LEFTDOWN, MOUSEEVENTF_LEFTUP, MOUSEEVENTF_MIDDLEDOWN, MOUSEEVENTF_MIDDLEUP, MOUSEEVENTF_MOVE,
    MOUSEEVENTF_RIGHTDOWN, MOUSEEVENTF_RIGHTUP, MOUSEEVENTF_WHEEL, MOUSEEVENTF_XDOWN, MOUSEEVENTF_XUP, MOUSEINPUT,
    MOUSE_EVENT_FLAGS, VIRTUAL_KEY,
};

use crate::input::{Button, Injector};

/// XBUTTON1 and XBUTTON2 (WinUser.h): the back and forward buttons' mouseData.
const XBUTTON1: i32 = 1;
const XBUTTON2: i32 = 2;

fn keyboard(scan: u16, unicode: bool, flags: KEYBD_EVENT_FLAGS) -> INPUT {
    INPUT {
        r#type: INPUT_KEYBOARD,
        Anonymous: INPUT_0 {
            ki: KEYBDINPUT {
                wVk: VIRTUAL_KEY(0),
                wScan: scan,
                dwFlags: flags | if unicode { KEYEVENTF_UNICODE } else { KEYEVENTF_SCANCODE },
                time: 0,
                dwExtraInfo: 0,
            },
        },
    }
}

fn mouse(dx: i32, dy: i32, data: i32, flags: MOUSE_EVENT_FLAGS) -> INPUT {
    INPUT {
        r#type: INPUT_MOUSE,
        Anonymous: INPUT_0 { mi: MOUSEINPUT { dx, dy, mouseData: data as _, dwFlags: flags, time: 0, dwExtraInfo: 0 } },
    }
}

/// A key by its scan code.
pub fn key_input(scan: u16, extended: bool, down: bool) -> INPUT {
    let mut flags = KEYBD_EVENT_FLAGS(0);
    if extended {
        flags |= KEYEVENTF_EXTENDEDKEY;
    }
    if !down {
        flags |= KEYEVENTF_KEYUP;
    }
    keyboard(scan, false, flags)
}

/// A character as itself.
pub fn unicode_input(unit: u16, down: bool) -> INPUT {
    keyboard(unit, true, if down { KEYBD_EVENT_FLAGS(0) } else { KEYEVENTF_KEYUP })
}

/// The pointer to ([x], [y]) on a screen [width] by [height]: SendInput's absolute places are 0 to 65535
/// across the primary screen.
pub fn move_input(x: u16, y: u16, width: u16, height: u16) -> INPUT {
    let scale = |v: u16, size: u16| -> i32 {
        let last = i64::from(size.max(2) - 1);
        (i64::from(v.min(size.saturating_sub(1))) * 65535 / last) as i32
    };
    mouse(scale(x, width), scale(y, height), 0, MOUSEEVENTF_MOVE | MOUSEEVENTF_ABSOLUTE)
}

pub fn button_input(button: Button, down: bool) -> INPUT {
    let (flags, data) = match (button, down) {
        (Button::Left, true) => (MOUSEEVENTF_LEFTDOWN, 0),
        (Button::Left, false) => (MOUSEEVENTF_LEFTUP, 0),
        (Button::Right, true) => (MOUSEEVENTF_RIGHTDOWN, 0),
        (Button::Right, false) => (MOUSEEVENTF_RIGHTUP, 0),
        (Button::Middle, true) => (MOUSEEVENTF_MIDDLEDOWN, 0),
        (Button::Middle, false) => (MOUSEEVENTF_MIDDLEUP, 0),
        (Button::Back, true) => (MOUSEEVENTF_XDOWN, XBUTTON1),
        (Button::Back, false) => (MOUSEEVENTF_XUP, XBUTTON1),
        (Button::Forward, true) => (MOUSEEVENTF_XDOWN, XBUTTON2),
        (Button::Forward, false) => (MOUSEEVENTF_XUP, XBUTTON2),
    };
    mouse(0, 0, data, flags)
}

/// A wheel turned: one input for each direction that moved.
pub fn wheel_inputs(vertical: i32, horizontal: i32) -> Vec<INPUT> {
    let mut out = Vec::new();
    if vertical != 0 {
        out.push(mouse(0, 0, vertical, MOUSEEVENTF_WHEEL));
    }
    if horizontal != 0 {
        out.push(mouse(0, 0, horizontal, MOUSEEVENTF_HWHEEL));
    }
    out
}

/// SendInput, for a screen [width] by [height].
pub struct SendInputInjector {
    pub width: u16,
    pub height: u16,
}

/// How many inputs Windows took, how many it refused, and the last refusal's error code: the helper says
/// them in its log as it ends (never what the inputs were).
static TAKEN: AtomicU64 = AtomicU64::new(0);
static REFUSED: AtomicU64 = AtomicU64::new(0);
static LAST_ERROR: AtomicU32 = AtomicU32::new(0);

/// (taken, refused, the last refusal's Windows error code) since the program started.
pub fn sent_so_far() -> (u64, u64, u32) {
    (TAKEN.load(Ordering::Relaxed), REFUSED.load(Ordering::Relaxed), LAST_ERROR.load(Ordering::Relaxed))
}

fn send(inputs: &[INPUT]) {
    if inputs.is_empty() {
        return;
    }
    // SAFETY: the inputs are whole INPUT values and the size is INPUT's own.
    let taken = unsafe { SendInput(inputs, size_of::<INPUT>() as i32) } as usize;
    TAKEN.fetch_add(taken as u64, Ordering::Relaxed);
    if taken < inputs.len() {
        // (Blocked by another thread's BlockInput, by UIPI, or sent from a desktop that is not the one
        // taking input.)
        LAST_ERROR.store(std::io::Error::last_os_error().raw_os_error().unwrap_or(0) as u32, Ordering::Relaxed);
        REFUSED.fetch_add((inputs.len() - taken) as u64, Ordering::Relaxed);
    }
}

impl Injector for SendInputInjector {
    fn key(&mut self, scan_code: u16, extended: bool, down: bool) {
        send(&[key_input(scan_code, extended, down)]);
    }
    fn unicode(&mut self, unit: u16, down: bool) {
        send(&[unicode_input(unit, down)]);
    }
    fn move_to(&mut self, x: u16, y: u16) {
        send(&[move_input(x, y, self.width, self.height)]);
    }
    fn button(&mut self, button: Button, down: bool) {
        send(&[button_input(button, down)]);
    }
    fn wheel(&mut self, vertical: i32, horizontal: i32) {
        send(&wheel_inputs(vertical, horizontal));
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn ki(i: &INPUT) -> KEYBDINPUT {
        assert_eq!(i.r#type, INPUT_KEYBOARD);
        // SAFETY: a keyboard input's union is its ki.
        unsafe { i.Anonymous.ki }
    }

    fn mi(i: &INPUT) -> MOUSEINPUT {
        assert_eq!(i.r#type, INPUT_MOUSE);
        // SAFETY: a mouse input's union is its mi.
        unsafe { i.Anonymous.mi }
    }

    #[test]
    fn a_key_goes_by_scan_code_and_its_release_and_extended_bit_are_kept() {
        let down = ki(&key_input(0x48, true, true));
        assert_eq!(down.wScan, 0x48);
        assert_eq!(down.wVk, VIRTUAL_KEY(0));
        assert_eq!(down.dwFlags, KEYEVENTF_SCANCODE | KEYEVENTF_EXTENDEDKEY);
        let up = ki(&key_input(0x1d, false, false));
        assert_eq!(up.dwFlags, KEYEVENTF_SCANCODE | KEYEVENTF_KEYUP);
        let ch = ki(&unicode_input(0xe9, true));
        assert_eq!((ch.wScan, ch.dwFlags), (0xe9, KEYEVENTF_UNICODE));
    }

    #[test]
    fn a_place_on_the_screen_is_scaled_to_sendinputs_0_to_65535() {
        let m = mi(&move_input(0, 0, 1920, 1080));
        assert_eq!((m.dx, m.dy), (0, 0));
        assert_eq!(m.dwFlags, MOUSEEVENTF_MOVE | MOUSEEVENTF_ABSOLUTE);
        let m = mi(&move_input(1919, 1079, 1920, 1080));
        assert_eq!((m.dx, m.dy), (65535, 65535));
        // Past the edge is the edge; a screen of one pixel does not divide by zero.
        let m = mi(&move_input(5000, 5000, 1920, 1080));
        assert_eq!((m.dx, m.dy), (65535, 65535));
        let m = mi(&move_input(0, 0, 1, 1));
        assert_eq!((m.dx, m.dy), (0, 0));
    }

    #[test]
    fn buttons_and_wheels() {
        assert_eq!(mi(&button_input(Button::Back, true)).dwFlags, MOUSEEVENTF_XDOWN);
        assert_eq!(mi(&button_input(Button::Forward, false)).mouseData as i32, XBUTTON2);
        let w = wheel_inputs(-120, 240);
        assert_eq!(w.len(), 2);
        assert_eq!((mi(&w[0]).dwFlags, mi(&w[0]).mouseData as i32), (MOUSEEVENTF_WHEEL, -120));
        assert_eq!((mi(&w[1]).dwFlags, mi(&w[1]).mouseData as i32), (MOUSEEVENTF_HWHEEL, 240));
        assert!(wheel_inputs(0, 0).is_empty());
    }
}
