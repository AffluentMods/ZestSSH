//! Version B's split (docs/host/zestssh-host-design.md, least privilege): a service in session 0 that only
//! takes the connection, and a helper in the person's session that sees the screen and puts input in.
//! This is what goes between them. The helper sends the screen: its size first, then the parts that
//! changed, or that nothing did. The service sends the viewer's input. Each way is a stream of its own
//! (on Windows a pipe each way), so input never waits behind a picture.
//!
//! The service runs as SYSTEM and reads what a process in someone's session wrote. That process is the
//! helper it started, but what it sends is read as a stranger's would be: every message is bounded
//! before it is read (a length past the most a screen can need is refused before anything is read or
//! kept), every part lies on the screen and carries exactly its own pixels, and anything else ends the
//! link. The helper reads the service's input as strictly, and keeps it on its screen.
//!
//! A message is its kind (one byte), the length of what follows (four bytes, little endian), then that.

use std::io::{self, Read, Write};
use std::time::{Duration, Instant};

use anyhow::{bail, Result};

use crate::frames::{frame_parts, Frame, FrameSource, Part, PartSource, Rect, WAIT};
use crate::input::{Button, Injector, WHEEL_MAX};

/// The link's version, in the helper's Hello: a service and a helper of other versions do not talk.
pub const VERSION: u16 = 1;

/// The largest screen taken: its pixels at most 64 MiB (4096 by 4096; 5120 by 2880).
pub const MAX_SCREEN_BYTES: usize = 64 << 20;

/// The most parts in one message (a picture with more is sent whole).
pub const MAX_PARTS: usize = 4096;

/// The least time between two pictures the helper sends: 30 a second at most. A screen that changes all
/// the time (a video, a game) is not sent as fast as it can be captured: what changed in between is in
/// the next picture, which Windows keeps account of, so nothing is lost but the frames in between.
pub const PACE: Duration = Duration::from_millis(33);

const HELLO: u8 = 0x01;
const PARTS: u8 = 0x02;
const IDLE: u8 = 0x03;

const KEY: u8 = 0x10;
const UNICODE: u8 = 0x11;
const MOVE: u8 = 0x12;
const BUTTON: u8 = 0x13;
const WHEEL: u8 = 0x14;

/// What the helper sends the service.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ToService {
    /// First, and only once: the link's version and the screen's size.
    Hello { version: u16, width: u16, height: u16 },
    /// The parts of the screen that changed, each with its own pixels.
    Parts(Vec<Part>),
    /// Nothing changed while the helper waited (so the service looks, as often, whether anyone listens).
    Idle,
}

/// What the service sends the helper: the viewer's input, as an [Injector] takes it.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ToHelper {
    Key { scan_code: u16, extended: bool, down: bool },
    Unicode { unit: u16, down: bool },
    Move { x: u16, y: u16 },
    Button { button: Button, down: bool },
    Wheel { vertical: i32, horizontal: i32 },
}

fn message(kind: u8, body: &[u8]) -> Vec<u8> {
    let mut m = Vec::with_capacity(5 + body.len());
    m.push(kind);
    m.extend_from_slice(&(body.len() as u32).to_le_bytes());
    m.extend_from_slice(body);
    m
}

/// [m] as the link carries it.
pub fn encode_to_service(m: &ToService) -> Vec<u8> {
    match m {
        ToService::Hello { version, width, height } => {
            let mut b = Vec::with_capacity(6);
            for v in [*version, *width, *height] {
                b.extend_from_slice(&v.to_le_bytes());
            }
            message(HELLO, &b)
        }
        ToService::Parts(parts) => {
            let pixels: usize = parts.iter().map(|p| p.bgra.len()).sum();
            let mut b = Vec::with_capacity(2 + parts.len() * 8 + pixels);
            b.extend_from_slice(&(parts.len() as u16).to_le_bytes());
            for p in parts {
                for v in [p.rect.x, p.rect.y, p.rect.width, p.rect.height] {
                    b.extend_from_slice(&v.to_le_bytes());
                }
                b.extend_from_slice(&p.bgra);
            }
            message(PARTS, &b)
        }
        ToService::Idle => message(IDLE, &[]),
    }
}

fn button_id(b: Button) -> u8 {
    match b {
        Button::Left => 0,
        Button::Right => 1,
        Button::Middle => 2,
        Button::Back => 3,
        Button::Forward => 4,
    }
}

/// [m] as the link carries it.
pub fn encode_to_helper(m: &ToHelper) -> Vec<u8> {
    match *m {
        ToHelper::Key { scan_code, extended, down } => {
            let s = scan_code.to_le_bytes();
            message(KEY, &[s[0], s[1], u8::from(extended), u8::from(down)])
        }
        ToHelper::Unicode { unit, down } => {
            let u = unit.to_le_bytes();
            message(UNICODE, &[u[0], u[1], u8::from(down)])
        }
        ToHelper::Move { x, y } => {
            let (x, y) = (x.to_le_bytes(), y.to_le_bytes());
            message(MOVE, &[x[0], x[1], y[0], y[1]])
        }
        ToHelper::Button { button, down } => message(BUTTON, &[button_id(button), u8::from(down)]),
        ToHelper::Wheel { vertical, horizontal } => {
            let mut b = Vec::with_capacity(8);
            b.extend_from_slice(&vertical.to_le_bytes());
            b.extend_from_slice(&horizontal.to_le_bytes());
            message(WHEEL, &b)
        }
    }
}

/// One message's kind and what follows it, its length at most what [most] says for its kind (a kind it
/// does not know, or a longer length, is refused before anything after the length is read). None where
/// the stream ends between messages; an end inside one is an error.
fn read_message(r: &mut impl Read, most: impl Fn(u8) -> Option<usize>) -> Result<Option<(u8, Vec<u8>)>> {
    let mut head = [0u8; 5];
    let mut got = 0;
    while got < head.len() {
        match r.read(&mut head[got..]) {
            Ok(0) if got == 0 => return Ok(None),
            Ok(0) => bail!("the link ended inside a message"),
            Ok(n) => got += n,
            Err(e) if e.kind() == io::ErrorKind::Interrupted => {}
            Err(e) => return Err(e.into()),
        }
    }
    let kind = head[0];
    let len = u32::from_le_bytes([head[1], head[2], head[3], head[4]]) as usize;
    let Some(most) = most(kind) else {
        bail!("a message of a kind the link does not have ({kind:#04x})");
    };
    if len > most {
        bail!("a message longer than its kind can be ({len} bytes, at most {most})");
    }
    let mut body = Vec::new();
    Read::take(&mut *r, len as u64).read_to_end(&mut body)?;
    if body.len() != len {
        bail!("the link ended inside a message");
    }
    Ok(Some((kind, body)))
}

/// What a message holds, read from its front; reading past its end is an error.
struct Body<'a>(&'a [u8]);

impl<'a> Body<'a> {
    fn bytes(&mut self, n: usize) -> Result<&'a [u8]> {
        if self.0.len() < n {
            bail!("a message shorter than what it holds");
        }
        let (front, rest) = self.0.split_at(n);
        self.0 = rest;
        Ok(front)
    }

    fn u8(&mut self) -> Result<u8> {
        Ok(self.bytes(1)?[0])
    }

    fn u16(&mut self) -> Result<u16> {
        let b = self.bytes(2)?;
        Ok(u16::from_le_bytes([b[0], b[1]]))
    }

    fn i32(&mut self) -> Result<i32> {
        let b = self.bytes(4)?;
        Ok(i32::from_le_bytes([b[0], b[1], b[2], b[3]]))
    }

    fn flag(&mut self) -> Result<bool> {
        match self.u8()? {
            0 => Ok(false),
            1 => Ok(true),
            other => bail!("a yes or no that is neither ({other})"),
        }
    }

    fn done(&self) -> Result<()> {
        if !self.0.is_empty() {
            bail!("a message longer than what it holds");
        }
        Ok(())
    }
}

/// A screen the link takes: at least a pixel each way, its pixels at most [MAX_SCREEN_BYTES].
fn screen_bytes(width: u16, height: u16) -> Option<usize> {
    let bytes = usize::from(width) * usize::from(height) * 4;
    (width > 0 && height > 0 && bytes <= MAX_SCREEN_BYTES).then_some(bytes)
}

/// The next message from the helper. [screen]: None until its Hello (the only message taken first, and
/// taken once), then the screen it said, on which every part must lie. None at the stream's end.
pub fn read_to_service(r: &mut impl Read, screen: Option<(u16, u16)>) -> Result<Option<ToService>> {
    let parts_most = screen.and_then(|(w, h)| screen_bytes(w, h)).map(|pixels| 2 + MAX_PARTS * 8 + pixels);
    let most = |kind| match (kind, screen) {
        (HELLO, None) => Some(6),
        (PARTS, Some(_)) => parts_most,
        (IDLE, Some(_)) => Some(0),
        _ => None,
    };
    let Some((kind, body)) = read_message(r, most)? else {
        return Ok(None);
    };
    let mut b = Body(&body);
    let m = match kind {
        HELLO => {
            let (version, width, height) = (b.u16()?, b.u16()?, b.u16()?);
            if version != VERSION {
                bail!("a helper of another version ({version}; this is {VERSION})");
            }
            if screen_bytes(width, height).is_none() {
                bail!("a screen the link does not take ({width} by {height})");
            }
            ToService::Hello { version, width, height }
        }
        PARTS => {
            let (width, height) = screen.expect("parts are taken after the Hello alone");
            let count = usize::from(b.u16()?);
            if count == 0 || count > MAX_PARTS {
                bail!("a picture of {count} parts");
            }
            let mut parts = Vec::with_capacity(count);
            for _ in 0..count {
                let rect = Rect { x: b.u16()?, y: b.u16()?, width: b.u16()?, height: b.u16()? };
                let on_screen = rect.width > 0
                    && rect.height > 0
                    && u32::from(rect.x) + u32::from(rect.width) <= u32::from(width)
                    && u32::from(rect.y) + u32::from(rect.height) <= u32::from(height);
                if !on_screen {
                    bail!("a part that is not on the screen ({rect:?} on {width} by {height})");
                }
                let bgra = b.bytes(usize::from(rect.width) * usize::from(rect.height) * 4)?.to_vec();
                parts.push(Part { rect, bgra });
            }
            ToService::Parts(parts)
        }
        _ => ToService::Idle,
    };
    b.done()?;
    Ok(Some(m))
}

/// The next input from the service; None at the stream's end.
pub fn read_to_helper(r: &mut impl Read) -> Result<Option<ToHelper>> {
    let most = |kind| match kind {
        KEY => Some(4),
        UNICODE => Some(3),
        MOVE => Some(4),
        BUTTON => Some(2),
        WHEEL => Some(8),
        _ => None,
    };
    let Some((kind, body)) = read_message(r, most)? else {
        return Ok(None);
    };
    let mut b = Body(&body);
    let m = match kind {
        KEY => ToHelper::Key { scan_code: b.u16()?, extended: b.flag()?, down: b.flag()? },
        UNICODE => ToHelper::Unicode { unit: b.u16()?, down: b.flag()? },
        MOVE => ToHelper::Move { x: b.u16()?, y: b.u16()? },
        BUTTON => {
            let button = match b.u8()? {
                0 => Button::Left,
                1 => Button::Right,
                2 => Button::Middle,
                3 => Button::Back,
                4 => Button::Forward,
                other => bail!("a button the link does not have ({other})"),
            };
            ToHelper::Button { button, down: b.flag()? }
        }
        _ => ToHelper::Wheel { vertical: b.i32()?, horizontal: b.i32()? },
    };
    b.done()?;
    Ok(Some(m))
}

/// The service's side: the screen the helper sends, as the server's [PartSource].
pub struct LinkSource<R: Read + Send + 'static> {
    from_helper: R,
    width: u16,
    height: u16,
}

impl<R: Read + Send + 'static> LinkSource<R> {
    /// Reads the helper's Hello: its version and the screen's size.
    pub fn open(mut from_helper: R) -> Result<Self> {
        match read_to_service(&mut from_helper, None)? {
            Some(ToService::Hello { width, height, .. }) => Ok(Self { from_helper, width, height }),
            _ => bail!("the helper ended before it said its screen"),
        }
    }
}

impl<R: Read + Send + 'static> PartSource for LinkSource<R> {
    fn screen_size(&self) -> (u16, u16) {
        (self.width, self.height)
    }

    /// The helper paces itself (an Idle after each wait of its own): [_wait] is its, not this side's.
    fn next_parts(&mut self, _wait: std::time::Duration) -> Result<Option<Vec<Part>>> {
        match read_to_service(&mut self.from_helper, Some((self.width, self.height)))? {
            Some(ToService::Parts(parts)) => Ok(Some(parts)),
            Some(_) => Ok(None),
            None => bail!("the helper is gone"),
        }
    }
}

/// The service's side: the viewer's input, sent to the helper. Once a send fails (the helper is gone),
/// nothing more is sent.
pub struct LinkInjector<W: Write + Send + 'static> {
    to_helper: W,
    gone: bool,
}

impl<W: Write + Send + 'static> LinkInjector<W> {
    pub fn new(to_helper: W) -> Self {
        Self { to_helper, gone: false }
    }

    fn send(&mut self, m: ToHelper) {
        if self.gone {
            return;
        }
        let bytes = encode_to_helper(&m);
        if self.to_helper.write_all(&bytes).and_then(|()| self.to_helper.flush()).is_err() {
            self.gone = true;
        }
    }
}

impl<W: Write + Send + 'static> Injector for LinkInjector<W> {
    fn key(&mut self, scan_code: u16, extended: bool, down: bool) {
        self.send(ToHelper::Key { scan_code, extended, down });
    }
    fn unicode(&mut self, unit: u16, down: bool) {
        self.send(ToHelper::Unicode { unit, down });
    }
    fn move_to(&mut self, x: u16, y: u16) {
        self.send(ToHelper::Move { x, y });
    }
    fn button(&mut self, button: Button, down: bool) {
        self.send(ToHelper::Button { button, down });
    }
    fn wheel(&mut self, vertical: i32, horizontal: i32) {
        self.send(ToHelper::Wheel { vertical, horizontal });
    }
}

/// What the helper sends for [frame] on its screen [width] by [height]: its changed parts, or the whole
/// picture where those would be more parts or more pixels than one message takes.
pub fn screen_parts(frame: &Frame, width: u16, height: u16) -> Vec<Part> {
    let parts = frame_parts(frame);
    let pixels: usize = parts.iter().map(|p| p.bgra.len()).sum();
    if parts.len() <= MAX_PARTS && pixels <= usize::from(width) * usize::from(height) * 4 {
        return parts;
    }
    let whole = Frame { changed: vec![Rect { x: 0, y: 0, width, height }], ..frame.clone() };
    frame_parts(&whole)
}

/// The helper's screen: [source]'s size, then its pictures (the parts that changed, or Idle after each
/// wait without a change), until the service stops reading (an error then ends it) or the screen
/// changes size (the service starts another helper for the new one).
pub fn serve_screen<S: FrameSource>(source: &mut S, to_service: &mut impl Write) -> Result<()> {
    let (width, height) = source.size();
    if screen_bytes(width, height).is_none() {
        bail!("a screen the link does not take ({width} by {height})");
    }
    to_service.write_all(&encode_to_service(&ToService::Hello { version: VERSION, width, height }))?;
    to_service.flush()?;
    let mut sent: Option<Instant> = None;
    loop {
        // No sooner after the last picture than [PACE]: the screen is not looked at meanwhile.
        if let Some(left) = sent.and_then(|at| PACE.checked_sub(at.elapsed())) {
            std::thread::sleep(left);
        }
        let m = match source.next(WAIT)? {
            Some(frame) if (frame.width, frame.height) != (width, height) => {
                bail!("the screen changed size ({width} by {height} to {} by {})", frame.width, frame.height)
            }
            Some(frame) => {
                let parts = screen_parts(&frame, width, height);
                if parts.is_empty() {
                    ToService::Idle
                } else {
                    ToService::Parts(parts)
                }
            }
            None => ToService::Idle,
        };
        if matches!(m, ToService::Parts(_)) {
            sent = Some(Instant::now());
        }
        to_service.write_all(&encode_to_service(&m))?;
        to_service.flush()?;
    }
}

/// The helper's input: what the service sends, put in by [injector] on its screen [width] by [height]
/// (the pointer on the screen, a wheel turn at most the server's own), until the service closes its end.
pub fn serve_input<I: Injector>(from_service: &mut impl Read, injector: &mut I, width: u16, height: u16) -> Result<()> {
    while let Some(m) = read_to_helper(from_service)? {
        match m {
            ToHelper::Key { scan_code, extended, down } => injector.key(scan_code, extended, down),
            ToHelper::Unicode { unit, down } => injector.unicode(unit, down),
            ToHelper::Move { x, y } => {
                injector.move_to(x.min(width.saturating_sub(1)), y.min(height.saturating_sub(1)))
            }
            ToHelper::Button { button, down } => injector.button(button, down),
            ToHelper::Wheel { vertical, horizontal } => {
                injector.wheel(vertical.clamp(-WHEEL_MAX, WHEEL_MAX), horizontal.clamp(-WHEEL_MAX, WHEEL_MAX))
            }
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use std::io::Cursor;
    use std::time::Duration;

    use ironrdp_server::{DisplayUpdate, KeyboardEvent, MouseEvent, RdpServerDisplay, RdpServerInputHandler};

    use super::*;
    use crate::frames::FrameDisplay;
    use crate::input::InputBridge;

    fn hello(width: u16, height: u16) -> Vec<u8> {
        encode_to_service(&ToService::Hello { version: VERSION, width, height })
    }

    /// A Parts message written by hand: [count] as said, then each (x, y, w, h) and [pixels] bytes.
    fn parts_message(count: u16, parts: &[(u16, u16, u16, u16, usize)]) -> Vec<u8> {
        let mut b = count.to_le_bytes().to_vec();
        for &(x, y, w, h, pixels) in parts {
            for v in [x, y, w, h] {
                b.extend_from_slice(&v.to_le_bytes());
            }
            b.extend(std::iter::repeat_n(7u8, pixels));
        }
        message(PARTS, &b)
    }

    /// What the service makes of [bytes] after a Hello of a 64 by 48 screen.
    fn service_reads(bytes: &[u8]) -> Result<Option<ToService>> {
        read_to_service(&mut Cursor::new(bytes), Some((64, 48)))
    }

    #[test]
    fn messages_cross_as_they_were_sent() {
        let part = Part { rect: Rect { x: 3, y: 4, width: 2, height: 1 }, bgra: vec![1, 2, 3, 4, 5, 6, 7, 8] };
        let sent = [
            ToService::Hello { version: VERSION, width: 64, height: 48 },
            ToService::Parts(vec![part.clone(), Part { rect: Rect { x: 0, y: 0, width: 1, height: 1 }, bgra: vec![9; 4] }]),
            ToService::Idle,
        ];
        let mut wire = Vec::new();
        for m in &sent {
            wire.extend(encode_to_service(m));
        }
        let mut r = Cursor::new(wire);
        assert_eq!(read_to_service(&mut r, None).unwrap().as_ref(), Some(&sent[0]));
        assert_eq!(read_to_service(&mut r, Some((64, 48))).unwrap().as_ref(), Some(&sent[1]));
        assert_eq!(read_to_service(&mut r, Some((64, 48))).unwrap().as_ref(), Some(&sent[2]));
        assert_eq!(read_to_service(&mut r, Some((64, 48))).unwrap(), None, "the end, between messages");

        let input = [
            ToHelper::Key { scan_code: 0x1d, extended: true, down: true },
            ToHelper::Unicode { unit: 0xe9, down: false },
            ToHelper::Move { x: 640, y: 480 },
            ToHelper::Button { button: Button::Forward, down: true },
            ToHelper::Wheel { vertical: -120, horizontal: 240 },
        ];
        let mut wire = Vec::new();
        for m in &input {
            wire.extend(encode_to_helper(m));
        }
        let mut r = Cursor::new(wire);
        for m in &input {
            assert_eq!(read_to_helper(&mut r).unwrap().as_ref(), Some(m));
        }
        assert_eq!(read_to_helper(&mut r).unwrap(), None);
    }

    #[test]
    fn the_helper_says_its_version_and_screen_first_and_only_once() {
        // A picture before the Hello.
        assert!(read_to_service(&mut Cursor::new(parts_message(1, &[(0, 0, 1, 1, 4)])), None).is_err());
        assert!(read_to_service(&mut Cursor::new(encode_to_service(&ToService::Idle)), None).is_err());
        // A second Hello.
        assert!(service_reads(&hello(64, 48)).is_err());
        // Another version.
        let other = encode_to_service(&ToService::Hello { version: VERSION + 1, width: 64, height: 48 });
        assert!(read_to_service(&mut Cursor::new(other), None).is_err());
        // A screen with nothing on it, or past the most the link takes; the largest it takes.
        assert!(read_to_service(&mut Cursor::new(hello(0, 48)), None).is_err());
        assert!(read_to_service(&mut Cursor::new(hello(64, 0)), None).is_err());
        assert!(read_to_service(&mut Cursor::new(hello(8192, 8192)), None).is_err());
        assert!(read_to_service(&mut Cursor::new(hello(4096, 4096)), None).unwrap().is_some());
        assert!(LinkSource::open(Cursor::new(Vec::new())).is_err(), "a helper that said nothing");
        // A helper gone after its Hello is an error, not a screen that stopped changing.
        let mut source = LinkSource::open(Cursor::new(hello(64, 48))).unwrap();
        assert_eq!(source.screen_size(), (64, 48));
        assert!(source.next_parts(WAIT).is_err());
    }

    #[test]
    fn a_part_off_the_screen_or_not_its_own_size_ends_the_link() {
        // On the screen, to its very edge: taken.
        assert!(service_reads(&parts_message(1, &[(60, 44, 4, 4, 64)])).unwrap().is_some());
        // One pixel past its right edge, past its bottom, at a place past it.
        assert!(service_reads(&parts_message(1, &[(61, 44, 4, 4, 64)])).is_err());
        assert!(service_reads(&parts_message(1, &[(60, 45, 4, 4, 64)])).is_err());
        assert!(service_reads(&parts_message(1, &[(65535, 0, 2, 1, 8)])).is_err());
        // Empty.
        assert!(service_reads(&parts_message(1, &[(0, 0, 0, 4, 0)])).is_err());
        assert!(service_reads(&parts_message(1, &[(0, 0, 4, 0, 0)])).is_err());
        // Fewer pixels than its size, or more.
        assert!(service_reads(&parts_message(1, &[(0, 0, 2, 2, 15)])).is_err());
        assert!(service_reads(&parts_message(1, &[(0, 0, 2, 2, 17)])).is_err());
        // Says two parts and has one; says none.
        assert!(service_reads(&parts_message(2, &[(0, 0, 1, 1, 4)])).is_err());
        assert!(service_reads(&parts_message(0, &[])).is_err());
        // The most parts a message holds, and one more (each there, on a screen with room for them).
        let pixels: Vec<_> = (0..=MAX_PARTS as u16).map(|i| (i % 256, i / 256, 1, 1, 4)).collect();
        let big = |n: usize| read_to_service(&mut Cursor::new(parts_message(n as u16, &pixels[..n])), Some((256, 256)));
        assert!(big(MAX_PARTS).unwrap().is_some());
        assert!(big(MAX_PARTS + 1).is_err());
        // Idle with something in it.
        assert!(service_reads(&message(IDLE, &[0])).is_err());
        // A kind the link does not have.
        assert!(service_reads(&message(0x7f, &[])).is_err());
    }

    /// Bytes, then a panic if anything past them is read.
    struct ThenNothing(Cursor<Vec<u8>>);

    impl Read for ThenNothing {
        fn read(&mut self, buf: &mut [u8]) -> io::Result<usize> {
            let n = self.0.read(buf)?;
            assert!(n > 0 || buf.is_empty(), "read past a length the link refuses");
            Ok(n)
        }
    }

    #[test]
    fn a_length_past_the_most_is_refused_before_anything_after_it_is_read() {
        let mut head = vec![PARTS];
        head.extend_from_slice(&u32::MAX.to_le_bytes());
        let err = read_to_service(&mut ThenNothing(Cursor::new(head)), Some((64, 48))).unwrap_err();
        assert!(err.to_string().contains("longer than its kind"), "{err}");
        // The most a 64 by 48 screen takes, and one byte more.
        let most = 2 + MAX_PARTS * 8 + 64 * 48 * 4;
        for (len, refused) in [(most, false), (most + 1, true)] {
            let mut head = vec![PARTS];
            head.extend_from_slice(&(len as u32).to_le_bytes());
            let mut r = Cursor::new(head);
            let err = read_to_service(&mut r, Some((64, 48))).unwrap_err().to_string();
            assert_eq!(err.contains("longer than its kind"), refused, "{len}: {err}");
        }
        // Input: a key is four bytes, no more.
        let mut key = encode_to_helper(&ToHelper::Key { scan_code: 1, extended: false, down: true });
        key[1] = 5;
        key.push(0);
        assert!(read_to_helper(&mut Cursor::new(key)).is_err());
    }

    #[test]
    fn the_end_between_messages_is_the_end_and_inside_one_an_error() {
        assert_eq!(service_reads(&[]).unwrap(), None);
        let whole = parts_message(1, &[(0, 0, 2, 2, 16)]);
        for cut in [1, 4, 5, 12, whole.len() - 1] {
            assert!(service_reads(&whole[..cut]).is_err(), "cut at {cut}");
        }
        assert_eq!(read_to_helper(&mut Cursor::new(Vec::new())).unwrap(), None);
        let key = encode_to_helper(&ToHelper::Move { x: 1, y: 2 });
        assert!(read_to_helper(&mut Cursor::new(&key[..key.len() - 1])).is_err());
    }

    #[test]
    fn input_with_a_value_it_cannot_have_is_refused() {
        // A yes or no of 2.
        assert!(read_to_helper(&mut Cursor::new(message(KEY, &[0x1d, 0, 2, 1]))).is_err());
        assert!(read_to_helper(&mut Cursor::new(message(UNICODE, &[0x41, 0, 7]))).is_err());
        // Button 5.
        assert!(read_to_helper(&mut Cursor::new(message(BUTTON, &[5, 1]))).is_err());
        // A move of three bytes; a screen message sent to the helper.
        assert!(read_to_helper(&mut Cursor::new(message(MOVE, &[1, 0, 2]))).is_err());
        assert!(read_to_helper(&mut Cursor::new(encode_to_service(&ToService::Idle))).is_err());
    }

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

    #[test]
    fn the_helper_keeps_the_pointer_on_its_screen_and_the_wheel_in_bounds() {
        let mut wire = Vec::new();
        for m in [
            ToHelper::Move { x: 5000, y: 3000 },
            ToHelper::Move { x: 10, y: 20 },
            ToHelper::Wheel { vertical: i32::MAX, horizontal: i32::MIN },
        ] {
            wire.extend(encode_to_helper(&m));
        }
        let mut injector = Recorded::default();
        serve_input(&mut Cursor::new(wire), &mut injector, 1920, 1080).unwrap();
        assert_eq!(injector.0, ["move 1919,1079", "move 10,20", "wheel 2400,-2400"]);
    }

    /// A screen of [frames], then nothing changing (each wait cut short).
    struct Played {
        size: (u16, u16),
        frames: Vec<Frame>,
    }

    impl FrameSource for Played {
        fn size(&self) -> (u16, u16) {
            self.size
        }
        fn next(&mut self, wait: Duration) -> Result<Option<Frame>> {
            if self.frames.is_empty() {
                std::thread::sleep(wait.min(Duration::from_millis(5)));
                return Ok(None);
            }
            Ok(Some(self.frames.remove(0)))
        }
    }

    /// A picture whose every pixel says where it is.
    fn picture(width: u16, height: u16, changed: Vec<Rect>) -> Frame {
        let stride = usize::from(width) * 4;
        let mut bgra = vec![0u8; stride * usize::from(height)];
        for y in 0..usize::from(height) {
            for x in 0..usize::from(width) {
                bgra[y * stride + x * 4..][..4].copy_from_slice(&[x as u8, y as u8, 0, 255]);
            }
        }
        Frame { width, height, stride, bgra, changed }
    }

    #[test]
    fn a_picture_of_more_parts_or_pixels_than_a_message_takes_is_sent_whole() {
        let many: Vec<Rect> = (0..=MAX_PARTS as u16).map(|i| Rect { x: i % 64, y: (i / 64) % 48, width: 1, height: 1 }).collect();
        let parts = screen_parts(&picture(64, 48, many), 64, 48);
        assert_eq!(parts.len(), 1);
        assert_eq!(parts[0].rect, Rect { x: 0, y: 0, width: 64, height: 48 });
        // Parts over each other, more pixels than the screen has.
        let twice = vec![Rect { x: 0, y: 0, width: 64, height: 48 }, Rect { x: 0, y: 0, width: 64, height: 48 }];
        assert_eq!(screen_parts(&picture(64, 48, twice), 64, 48).len(), 1);
        // A few parts go as they are.
        let few = vec![Rect { x: 1, y: 1, width: 2, height: 2 }, Rect { x: 9, y: 9, width: 3, height: 1 }];
        assert_eq!(screen_parts(&picture(64, 48, few), 64, 48).len(), 2);
        // What the helper sends, the service takes.
        let whole = encode_to_service(&ToService::Parts(parts));
        assert!(service_reads(&whole).unwrap().is_some());
    }

    /// A service that stops reading after [0] bytes.
    struct Reads(usize);

    impl Write for Reads {
        fn write(&mut self, buf: &[u8]) -> io::Result<usize> {
            if buf.len() > self.0 {
                return Err(io::Error::new(io::ErrorKind::BrokenPipe, "the service stopped reading"));
            }
            self.0 -= buf.len();
            Ok(buf.len())
        }
        fn flush(&mut self) -> io::Result<()> {
            Ok(())
        }
    }

    /// A screen that has changed every time it is looked at (a video, a game).
    struct Always;

    impl FrameSource for Always {
        fn size(&self) -> (u16, u16) {
            (64, 48)
        }
        fn next(&mut self, _wait: Duration) -> Result<Option<Frame>> {
            Ok(Some(picture(64, 48, vec![Rect { x: 0, y: 0, width: 8, height: 8 }])))
        }
    }

    /// A service that reads for [1] and then stops; how many messages it was sent is in [0].
    struct ReadsFor(usize, std::time::Instant, Duration);

    impl Write for ReadsFor {
        fn write(&mut self, buf: &[u8]) -> io::Result<usize> {
            if self.1.elapsed() > self.2 {
                return Err(io::Error::new(io::ErrorKind::BrokenPipe, "the service stopped reading"));
            }
            self.0 += 1;
            Ok(buf.len())
        }
        fn flush(&mut self) -> io::Result<()> {
            Ok(())
        }
    }

    // Nothing limited how many pictures a second the helper sent: a screen that changes all the time was
    // sent as fast as it could be captured (measured on the test VM: megabytes a second).
    #[test]
    fn a_screen_that_changes_all_the_time_is_sent_at_most_thirty_times_a_second() {
        let mut service = ReadsFor(0, std::time::Instant::now(), Duration::from_millis(600));
        let _ = serve_screen(&mut Always, &mut service);
        // Its Hello and the pictures of 0.6 seconds: 18 at 30 a second (one more at each end allowed for),
        // and not far fewer either (the pace is a limit, not a brake).
        let pictures = service.0 - 1;
        assert!((10..=21).contains(&pictures), "{pictures} pictures in 0.6 s");
        assert_eq!(PACE, Duration::from_millis(33));
    }

    #[test]
    fn a_screen_that_changes_size_ends_the_helper() {
        let mut source = Played { size: (64, 48), frames: vec![picture(80, 48, vec![Rect { x: 0, y: 0, width: 80, height: 48 }])] };
        // (Room for its Hello and one picture: a helper that went on would stop at once.)
        let err = serve_screen(&mut source, &mut Reads(16 << 10)).unwrap_err();
        assert!(err.to_string().contains("changed size"), "{err}");
    }

    /// The split as it runs: the helper's screen over one OS pipe to the service's display, the
    /// viewer's input over another to the helper's injector.
    #[tokio::test(flavor = "multi_thread")]
    async fn the_screen_and_the_input_cross_the_split() {
        let (from_helper, mut helper_screen_end) = io::pipe().unwrap();
        let (mut helper_input_end, to_helper) = io::pipe().unwrap();

        let first = picture(64, 48, vec![Rect { x: 0, y: 0, width: 64, height: 48 }]);
        let second = picture(64, 48, vec![Rect { x: 10, y: 20, width: 3, height: 2 }]);
        let screen = std::thread::spawn(move || {
            let mut source = Played { size: (64, 48), frames: vec![first, second] };
            serve_screen(&mut source, &mut helper_screen_end)
        });
        let input = std::thread::spawn(move || {
            let mut injector = Recorded::default();
            serve_input(&mut helper_input_end, &mut injector, 64, 48).map(|()| injector.0)
        });

        let mut display = FrameDisplay::new(LinkSource::open(from_helper).unwrap());
        assert_eq!(display.size().await.width, 64);
        let mut updates = display.updates().await.unwrap();
        let mut seen = Vec::new();
        while seen.len() < 2 {
            match tokio::time::timeout(Duration::from_secs(10), updates.next_update()).await.unwrap().unwrap() {
                Some(DisplayUpdate::Bitmap(b)) => seen.push(b),
                other => panic!("not a picture: {other:?}"),
            }
        }
        assert_eq!((seen[0].x, seen[0].y, seen[0].width.get(), seen[0].height.get()), (0, 0, 64, 48));
        assert_eq!((seen[1].x, seen[1].y, seen[1].width.get(), seen[1].height.get()), (10, 20, 3, 2));
        // The second part's first pixel is the picture's (10, 20); its second row starts at (10, 21).
        assert_eq!(&seen[1].data[..4], &[10, 20, 0, 255]);
        assert_eq!(&seen[1].data[12..16], &[10, 21, 0, 255]);

        let mut bridge = InputBridge::new(LinkInjector::new(to_helper), 64, 48);
        bridge.keyboard(KeyboardEvent::Pressed { code: 0x1e, extended: false });
        bridge.mouse(MouseEvent::Move { x: 30, y: 40 });
        bridge.mouse(MouseEvent::RightPressed);
        drop(bridge);
        assert_eq!(input.join().unwrap().unwrap(), ["key 0x1e down", "move 30,40", "Right down"]);

        // The viewer goes: the service stops reading, and the helper's screen ends.
        drop(updates);
        drop(display);
        assert!(screen.join().unwrap().is_err(), "the helper's screen ends when the service stops reading");
    }
}
