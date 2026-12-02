//! The keyboard and the mouse of whoever sees the screen, put into this computer: what the server
//! decodes (KeyboardEvent, MouseEvent) turned into what an [Injector] does (SendInput on Windows).
//! Kept apart from Windows so that what reaches the computer is tested without touching anyone's.

use ironrdp_server::{KeyboardEvent, MouseEvent, RdpServerInputHandler};

/// A mouse button.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Button {
    Left,
    Right,
    Middle,
    Back,
    Forward,
}

/// What puts input into the computer.
pub trait Injector: Send + 'static {
    /// A key by its scan code ([extended]: the E0 keys, the arrows and the right-hand Ctrl and Alt).
    fn key(&mut self, scan_code: u16, extended: bool, down: bool);
    /// A character typed as itself (a UTF-16 unit), where the client sends one.
    fn unicode(&mut self, unit: u16, down: bool);
    /// The pointer to a place on the screen.
    fn move_to(&mut self, x: u16, y: u16);
    fn button(&mut self, button: Button, down: bool);
    /// A wheel turned: [vertical] up is positive, [horizontal] right is positive, in WHEEL_DELTA units.
    fn wheel(&mut self, vertical: i32, horizontal: i32);
}

/// The server's input, to an [Injector], for a screen [width] by [height].
pub struct InputBridge<I: Injector> {
    injector: I,
    width: u16,
    height: u16,
}

impl<I: Injector> InputBridge<I> {
    pub fn new(injector: I, width: u16, height: u16) -> Self {
        Self { injector, width, height }
    }

    pub fn injector(&self) -> &I {
        &self.injector
    }
}

/// The largest wheel turn taken in one event (a client could send any number).
pub const WHEEL_MAX: i32 = 120 * 20;

impl<I: Injector> RdpServerInputHandler for InputBridge<I> {
    fn keyboard(&mut self, event: KeyboardEvent) {
        match event {
            KeyboardEvent::Pressed { code, extended } => self.injector.key(u16::from(code), extended, true),
            KeyboardEvent::Released { code, extended } => self.injector.key(u16::from(code), extended, false),
            KeyboardEvent::UnicodePressed(unit) => self.injector.unicode(unit, true),
            KeyboardEvent::UnicodeReleased(unit) => self.injector.unicode(unit, false),
            // The locks' state as the client sees it: not forced on this computer's keyboard.
            KeyboardEvent::Synchronize(_) => {}
        }
    }

    fn mouse(&mut self, event: MouseEvent) {
        match event {
            // On the screen only: a place past its edge is its edge.
            MouseEvent::Move { x, y } => self
                .injector
                .move_to(x.min(self.width.saturating_sub(1)), y.min(self.height.saturating_sub(1))),
            MouseEvent::LeftPressed => self.injector.button(Button::Left, true),
            MouseEvent::LeftReleased => self.injector.button(Button::Left, false),
            MouseEvent::RightPressed => self.injector.button(Button::Right, true),
            MouseEvent::RightReleased => self.injector.button(Button::Right, false),
            MouseEvent::MiddlePressed => self.injector.button(Button::Middle, true),
            MouseEvent::MiddleReleased => self.injector.button(Button::Middle, false),
            MouseEvent::Button4Pressed => self.injector.button(Button::Back, true),
            MouseEvent::Button4Released => self.injector.button(Button::Back, false),
            MouseEvent::Button5Pressed => self.injector.button(Button::Forward, true),
            MouseEvent::Button5Released => self.injector.button(Button::Forward, false),
            MouseEvent::VerticalScroll { value } => {
                self.injector.wheel(i32::from(value).clamp(-WHEEL_MAX, WHEEL_MAX), 0)
            }
            MouseEvent::Scroll { x, y } => self
                .injector
                .wheel(y.clamp(-WHEEL_MAX, WHEEL_MAX), x.clamp(-WHEEL_MAX, WHEEL_MAX)),
            // Moves by so much, for games: not taken by version A's or B's first screen.
            MouseEvent::RelMove { .. } => {}
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[derive(Default)]
    struct Recorded(Vec<String>);

    impl Injector for Recorded {
        fn key(&mut self, scan_code: u16, extended: bool, down: bool) {
            self.0.push(format!("key {scan_code:#x}{} {}", if extended { " e0" } else { "" }, if down { "down" } else { "up" }));
        }
        fn unicode(&mut self, unit: u16, down: bool) {
            self.0.push(format!("char {unit:#x} {}", if down { "down" } else { "up" }));
        }
        fn move_to(&mut self, x: u16, y: u16) {
            self.0.push(format!("move {x},{y}"));
        }
        fn button(&mut self, button: Button, down: bool) {
            self.0.push(format!("{button:?} {}", if down { "down" } else { "up" }));
        }
        fn wheel(&mut self, vertical: i32, horizontal: i32) {
            self.0.push(format!("wheel {vertical},{horizontal}"));
        }
    }

    fn bridge() -> InputBridge<Recorded> {
        InputBridge::new(Recorded::default(), 1920, 1080)
    }

    #[test]
    fn keys_go_in_by_scan_code_with_their_extended_bit() {
        let mut b = bridge();
        b.keyboard(KeyboardEvent::Pressed { code: 0x1d, extended: false });
        b.keyboard(KeyboardEvent::Pressed { code: 0x48, extended: true });
        b.keyboard(KeyboardEvent::Released { code: 0x48, extended: true });
        b.keyboard(KeyboardEvent::UnicodePressed(0x00e9));
        b.keyboard(KeyboardEvent::UnicodeReleased(0x00e9));
        assert_eq!(b.injector().0, ["key 0x1d down", "key 0x48 e0 down", "key 0x48 e0 up", "char 0xe9 down", "char 0xe9 up"]);
    }

    #[test]
    fn the_pointer_stays_on_the_screen() {
        let mut b = bridge();
        b.mouse(MouseEvent::Move { x: 100, y: 200 });
        b.mouse(MouseEvent::Move { x: 65535, y: 65535 });
        assert_eq!(b.injector().0, ["move 100,200", "move 1919,1079"]);
    }

    #[test]
    fn buttons_and_wheels_and_nothing_else() {
        let mut b = bridge();
        b.mouse(MouseEvent::LeftPressed);
        b.mouse(MouseEvent::LeftReleased);
        b.mouse(MouseEvent::Button4Pressed);
        b.mouse(MouseEvent::VerticalScroll { value: -120 });
        b.mouse(MouseEvent::Scroll { x: 1_000_000, y: 0 });
        b.mouse(MouseEvent::RelMove { x: 5, y: 5 });
        assert_eq!(b.injector().0, ["Left down", "Left up", "Back down", "wheel -120,0", "wheel 0,2400"]);
    }
}
