//! Version B's split: what the service (SYSTEM) reads from the helper in a person's session, and what
//! the helper reads from the service. The fuzz input is the bytes a helper sends, read as the service
//! reads them (its Hello, then its pictures), and the same bytes as the service's input to a helper. A
//! panic, an oversized allocation or a hang is a find; so is a part the service takes that is not on the
//! screen the helper said, or that does not carry exactly its own pixels. The same bytes are also read as
//! the attended question's two messages (question.rs).
#![no_main]
#[path = "../harness.rs"]
mod harness;
extern crate sancov_bounds;

use std::io::Cursor;

use libfuzzer_sys::fuzz_target;
use zestssh_host_rdp::frames::{PartSource, WAIT};
use zestssh_host_rdp::input::{Button, Injector};
use zestssh_host_rdp::link::{read_to_helper, serve_input, LinkSource, MAX_PARTS};
use zestssh_host_rdp::question::{
    read_from_helper, read_from_service, serve_questions, FromHelper, FromService, Mark, Shown, LEAST_SECONDS, MOST_SECONDS,
};

/// Input that goes nowhere, checked against the helper's screen.
struct OnScreen;

impl Injector for OnScreen {
    fn key(&mut self, _: u16, _: bool, _: bool) {}
    fn unicode(&mut self, _: u16, _: bool) {}
    fn move_to(&mut self, x: u16, y: u16) {
        assert!(x < 64 && y < 48, "the pointer put off the helper's screen: {x},{y}");
    }
    fn button(&mut self, _: Button, _: bool) {}
    fn wheel(&mut self, vertical: i32, horizontal: i32) {
        assert!(vertical.abs() <= 2400 && horizontal.abs() <= 2400, "a wheel turn past the most: {vertical},{horizontal}");
    }
}

fuzz_target!(|data: &[u8]| {
    harness::init();

    // The service's side.
    if let Ok(mut source) = LinkSource::open(Cursor::new(data.to_vec())) {
        let (width, height) = source.screen_size();
        assert!(width > 0 && height > 0);
        while let Ok(next) = source.next_parts(WAIT) {
            let Some(parts) = next else { continue };
            assert!(!parts.is_empty() && parts.len() <= MAX_PARTS);
            for p in parts {
                let r = p.rect;
                assert!(r.width > 0 && r.height > 0, "an empty part taken: {r:?}");
                assert!(u32::from(r.x) + u32::from(r.width) <= u32::from(width), "a part past the right edge: {r:?}");
                assert!(u32::from(r.y) + u32::from(r.height) <= u32::from(height), "a part past the bottom: {r:?}");
                assert_eq!(p.bgra.len(), usize::from(r.width) * usize::from(r.height) * 4, "a part without its own pixels");
            }
        }
    }

    // The helper's side.
    let _ = serve_input(&mut Cursor::new(data), &mut OnScreen, 64, 48);
    let mut r = Cursor::new(data);
    while let Ok(Some(_)) = read_to_helper(&mut r) {}

    // The attended question's link: the same bytes as a helper's messages, read as the service reads them
    // (Yes only from the byte 1), and as the service's messages to a helper that would say Yes to all:
    // what it sends back is an answer to each question it read, and to nothing else; and its mark is
    // there only after a Yes, and gone at the end.
    let mut r = Cursor::new(data);
    let mut at = 0usize;
    while let Ok(Some(message)) = read_from_helper(&mut r) {
        if let FromHelper::Answer(answer) = message {
            assert_eq!(answer.allow, data[at + 5] == 1, "Yes read from a byte that is not 1");
        }
        at += 6;
    }
    let mut asked = Vec::new();
    let mut r = Cursor::new(data);
    while let Ok(Some(message)) = read_from_service(&mut r) {
        if let FromService::Ask(ask) = message {
            asked.push(ask.id);
        }
    }
    /// How many times the mark was shown, and whether it is there.
    struct Counted(usize, bool);
    impl Mark for Counted {
        fn show(&mut self, _: Box<dyn FnOnce() + Send>) {
            assert!(!self.1, "a mark shown over another");
            self.0 += 1;
            self.1 = true;
        }
        fn hide(&mut self) {
            self.1 = false;
        }
    }
    let sent = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
    let mut mark = Counted(0, false);
    let start = std::time::Instant::now();
    let _ = serve_questions(
        &mut Cursor::new(data),
        sent.clone(),
        |seconds| {
            assert!((LEAST_SECONDS..=MOST_SECONDS).contains(&seconds), "a question shown for {seconds} s");
            Shown::Yes
        },
        &mut mark,
        || start,
        |_| {},
    );
    assert!(!mark.1, "the mark was left on the screen");
    assert_eq!(mark.0, asked.len(), "a mark for each Yes");
    let mut r = Cursor::new(sent.lock().unwrap().clone());
    let mut answered = Vec::new();
    while let Some(message) = read_from_helper(&mut r).expect("the helper sent what is not a message of its own") {
        match message {
            FromHelper::Answer(answer) => answered.push(answer.id),
            FromHelper::Stop { .. } => panic!("Stop sent though nobody clicked"),
        }
    }
    assert_eq!(answered, asked);
});
