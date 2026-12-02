//! The attended question (docs/host/zestssh-host-design.md): before a viewer is sent the screen, the person
//! at it is asked, and No is the answer unless they say Yes. Version A's question is drawn by a program
//! the account it asks about can change or answer for; here the helper draws it (windows_question.rs), which
//! the service starts with UI access, so nothing the person's own programs run can click it or type into it.
//!
//! The service asks only for a viewer that gave the right secret (credential.rs, Attended): whatever else
//! connects to the port never makes a question appear. The question goes to the helper and the answer comes
//! back on a pair of pipes of their own, apart from the screen's and the input's, so an answer never waits
//! behind a picture.
//!
//! While a viewer the person let in is there, the helper shows a mark on the screen (a [Mark]) that says
//! so and stops the viewer when it is clicked: the helper says Stop, and the service closes that viewer's
//! connection. The service says when the viewer has gone, and the mark goes.
//!
//! What goes between them is messages of a fixed size, two kinds each way. The service reads the helper's
//! as a stranger's: a byte that is not exactly Yes is never Yes (anything but 0 or 1 ends the link, and a
//! link that ended answers No), an answer to another question than the one asked is not an answer, no
//! answer in time is No, and a Stop counts only for the viewer being served.

use std::collections::VecDeque;
use std::io::{self, Read, Write};
use std::sync::atomic::{AtomicBool, AtomicU32, Ordering};
use std::sync::{mpsc, Arc, Mutex};
use std::time::{Duration, Instant};

use anyhow::{bail, Result};

const ASK: u8 = 0x20;
const ANSWER: u8 = 0x21;
const ENDED: u8 = 0x22;
const STOP: u8 = 0x23;

/// How long the question waits for the person before the answer is No.
pub const ASK_SECONDS: u16 = 60;

/// The shortest and the longest the helper lets a question wait, whatever the service says.
pub const LEAST_SECONDS: u16 = 5;
pub const MOST_SECONDS: u16 = 120;

/// After a No, or no answer: nothing is asked for this long (what comes then is answered No unasked), so
/// a stream of questions cannot catch a keypress.
pub const PAUSE: Duration = Duration::from_secs(30);

/// After [MANY] of them within [MANY_WITHIN]: nothing is asked for this long.
pub const LONG_PAUSE: Duration = Duration::from_secs(3600);
pub const MANY: usize = 3;
pub const MANY_WITHIN: Duration = Duration::from_secs(600);

/// The service to the helper: ask the person, and wait [seconds] for them.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Ask {
    pub id: u32,
    pub seconds: u16,
}

/// The helper to the service: what the person said to the question [id].
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Answer {
    pub id: u32,
    pub allow: bool,
}

/// What the service sends the helper.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum FromService {
    Ask(Ask),
    /// The viewer let in by the answer to the question [id] has gone.
    Ended { id: u32 },
}

/// What the helper sends the service.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum FromHelper {
    Answer(Answer),
    /// The person clicked the mark: the viewer let in by the answer to the question [id] is to go.
    Stop { id: u32 },
}

pub fn encode_ended(id: u32) -> [u8; 7] {
    let id = id.to_le_bytes();
    [ENDED, id[0], id[1], id[2], id[3], 0, 0]
}

pub fn encode_stop(id: u32) -> [u8; 6] {
    let id = id.to_le_bytes();
    [STOP, id[0], id[1], id[2], id[3], 0]
}

pub fn encode_ask(a: Ask) -> [u8; 7] {
    let (id, s) = (a.id.to_le_bytes(), a.seconds.to_le_bytes());
    [ASK, id[0], id[1], id[2], id[3], s[0], s[1]]
}

pub fn encode_answer(a: Answer) -> [u8; 6] {
    let id = a.id.to_le_bytes();
    [ANSWER, id[0], id[1], id[2], id[3], u8::from(a.allow)]
}

/// The next [N] bytes; None where the stream ends before the first of them, an error where it ends inside.
fn read_fixed<const N: usize>(r: &mut impl Read) -> Result<Option<[u8; N]>> {
    let mut m = [0u8; N];
    let mut got = 0;
    while got < N {
        match r.read(&mut m[got..]) {
            Ok(0) if got == 0 => return Ok(None),
            Ok(0) => bail!("the question's link ended inside a message"),
            Ok(n) => got += n,
            Err(e) if e.kind() == io::ErrorKind::Interrupted => {}
            Err(e) => return Err(e.into()),
        }
    }
    Ok(Some(m))
}

/// The service's next message, as the helper reads it; None at the link's end.
pub fn read_from_service(r: &mut impl Read) -> Result<Option<FromService>> {
    let Some(m) = read_fixed::<7>(r)? else {
        return Ok(None);
    };
    let id = u32::from_le_bytes([m[1], m[2], m[3], m[4]]);
    Ok(Some(match m[0] {
        ASK => FromService::Ask(Ask { id, seconds: u16::from_le_bytes([m[5], m[6]]) }),
        ENDED if m[5] == 0 && m[6] == 0 => FromService::Ended { id },
        other => bail!("not a message of the service's ({other:#04x})"),
    }))
}

/// The helper's next message, as the service reads it; None at the link's end. Yes is the byte 1 and
/// nothing else; anything but 0 or 1 there is an error, as is anything but 0 after a Stop.
pub fn read_from_helper(r: &mut impl Read) -> Result<Option<FromHelper>> {
    let Some(m) = read_fixed::<6>(r)? else {
        return Ok(None);
    };
    let id = u32::from_le_bytes([m[1], m[2], m[3], m[4]]);
    Ok(Some(match (m[0], m[5]) {
        (ANSWER, 0) => FromHelper::Answer(Answer { id, allow: false }),
        (ANSWER, 1) => FromHelper::Answer(Answer { id, allow: true }),
        (ANSWER, other) => bail!("an answer that is neither Yes nor No ({other:#04x})"),
        (STOP, 0) => FromHelper::Stop { id },
        (other, _) => bail!("not a message of the helper's ({other:#04x})"),
    }))
}

/// When the person is not asked: for [PAUSE] after a No or no answer, for [LONG_PAUSE] after [MANY] of
/// them within [MANY_WITHIN].
#[derive(Default)]
pub struct Pauses {
    denied: VecDeque<Instant>,
    until: Option<Instant>,
}

impl Pauses {
    pub fn may_ask(&self, now: Instant) -> bool {
        self.until.is_none_or(|until| now >= until)
    }

    /// The person said No, or nothing, at [now].
    pub fn denied(&mut self, now: Instant) {
        self.denied.retain(|at| now.duration_since(*at) < MANY_WITHIN);
        self.denied.push_back(now);
        let until = now + if self.denied.len() >= MANY { LONG_PAUSE } else { PAUSE };
        self.until = Some(self.until.map_or(until, |was| was.max(until)));
    }
}

/// What came of showing the question.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Shown {
    Yes,
    No,
    NoAnswer,
}

/// The mark on the screen while a viewer the person let in is there.
pub trait Mark {
    /// Shows it; [stop] is called, once, when the person clicks it (the mark is gone by then).
    fn show(&mut self, stop: Box<dyn FnOnce() + Send>);
    /// Takes it away, if it is there.
    fn hide(&mut self);
}

/// The helper's side: each question from the service is shown to the person with [show] (which waits the
/// seconds it is given and no longer) and answered; during a pause it is answered No without being shown.
/// After a Yes, and before it is sent, [mark] is shown, until the service says that viewer has gone; a
/// click on it sends Stop. Until the service's end of the link closes. [said] is told what happened, for
/// the helper's log.
pub fn serve_questions<W: Write + Send + 'static>(
    from_service: &mut impl Read,
    to_service: Arc<Mutex<W>>,
    mut show: impl FnMut(u16) -> Shown,
    mark: &mut impl Mark,
    now: impl Fn() -> Instant,
    mut said: impl FnMut(&str),
) -> Result<()> {
    fn send<W: Write>(to_service: &Mutex<W>, bytes: &[u8]) -> io::Result<()> {
        let mut to = to_service.lock().unwrap_or_else(|gone| gone.into_inner());
        to.write_all(bytes)?;
        to.flush()
    }
    let mut pauses = Pauses::default();
    let mut serve = || -> Result<()> {
        while let Some(message) = read_from_service(from_service)? {
            let ask = match message {
                FromService::Ended { .. } => {
                    mark.hide();
                    continue;
                }
                FromService::Ask(ask) => ask,
            };
            // (A viewer the service did not say had gone: no mark is left for it.)
            mark.hide();
            let allow = if !pauses.may_ask(now()) {
                said("a viewer was refused without a question: too soon after a No");
                false
            } else {
                match show(ask.seconds.clamp(LEAST_SECONDS, MOST_SECONDS)) {
                    Shown::Yes => {
                        said("the person allowed a viewer");
                        true
                    }
                    shown => {
                        pauses.denied(now());
                        said(if shown == Shown::No { "the person refused a viewer" } else { "the question was not answered: a viewer refused" });
                        false
                    }
                }
            };
            if allow {
                let (to, id) = (Arc::clone(&to_service), ask.id);
                mark.show(Box::new(move || {
                    let _ = send(&to, &encode_stop(id));
                }));
            }
            send(&to_service, &encode_answer(Answer { id: ask.id, allow }))?;
        }
        Ok(())
    };
    let served = serve();
    mark.hide();
    served
}

/// The viewer being served, as the service knows it: let in by the answer to which question (0: nobody),
/// and whether the person said Stop to it. Kept by the thread that reads the helper's messages, in the
/// order they came, so a Stop right behind its Yes counts.
#[derive(Default)]
pub struct Viewing {
    /// The question being asked now (0: none).
    asked: AtomicU32,
    id: AtomicU32,
    stop: AtomicBool,
}

impl Viewing {
    /// The question [id] is being asked (0: none is): nobody is being served.
    fn asking(&self, id: u32) {
        self.id.store(0, Ordering::SeqCst);
        self.stop.store(false, Ordering::SeqCst);
        self.asked.store(id, Ordering::SeqCst);
    }

    /// The helper said Yes to the question [id]: a viewer is served from here on, where that is the
    /// question being asked.
    fn yes_said(&self, id: u32) {
        if id != 0 && self.asked.load(Ordering::SeqCst) == id {
            self.stop.store(false, Ordering::SeqCst);
            self.id.store(id, Ordering::SeqCst);
        }
    }

    /// The helper said Stop for the viewer of [id]: it counts only for the one being served now.
    fn stop_said(&self, id: u32) {
        if id != 0 && self.id.load(Ordering::SeqCst) == id {
            self.stop.store(true, Ordering::SeqCst);
        }
    }

    /// Whether the viewer being served is to go.
    pub fn stop_asked(&self) -> bool {
        self.id.load(Ordering::SeqCst) != 0 && self.stop.load(Ordering::SeqCst)
    }

    /// The viewer has gone: which one it was, if one was let in.
    fn over(&self) -> Option<u32> {
        self.asked.store(0, Ordering::SeqCst);
        let id = self.id.swap(0, Ordering::SeqCst);
        self.stop.store(false, Ordering::SeqCst);
        (id != 0).then_some(id)
    }
}

/// What the service asks before a viewer that gave the right secret is let in.
pub trait Asks: Send + Sync + 'static {
    /// Asks the person and waits for them. True only where they said Yes.
    fn ask(&self) -> bool;

    /// Whether the person said Stop to the viewer being served (server.rs closes its connection).
    fn stop_asked(&self) -> bool {
        false
    }

    /// The connection being served has ended (whether or not a viewer was let in on it).
    fn ended(&self) {}
}

/// What the service asks with: [attended] (the seconds the person has) and the question's [pipes] to the
/// helper go together. Attended with no way to ask is an error, never a service that lets viewers in
/// without asking (the person was promised a question); pipes with no attended mode are one too.
pub fn attended_asks<P>(
    attended: Option<u16>,
    pipes: Option<P>,
    make: impl FnOnce(P, u16) -> Arc<dyn Asks>,
) -> Result<Option<Arc<dyn Asks>>> {
    match (attended, pipes) {
        (Some(seconds), Some(pipes)) => Ok(Some(make(pipes, seconds))),
        (None, None) => Ok(None),
        (Some(_), None) => bail!("attended, but there is no way to ask the person at the screen (the question's pipes): nobody is let in"),
        (None, Some(_)) => bail!("the question's pipes are there, but the service is not attended"),
    }
}

/// The service's side of the link: one question at a time, each with a number of its own.
pub struct LinkAsks<W: Write + Send + 'static> {
    /// The way to the helper and the next question's number.
    to_helper: Mutex<(W, u32)>,
    answers: Mutex<mpsc::Receiver<Answer>>,
    viewing: Arc<Viewing>,
    seconds: u16,
    /// How long past [seconds] an answer is waited for (the helper answers by itself when the person does
    /// not).
    grace: Duration,
}

impl<W: Write + Send + 'static> LinkAsks<W> {
    /// [seconds]: how long the person is given. The helper's answers are read on a thread of its own, a
    /// few kept at most: a helper that sends answers nobody asked for waits, and fills nothing.
    pub fn new(to_helper: W, from_helper: impl Read + Send + 'static, seconds: u16) -> Self {
        Self::with_grace(to_helper, from_helper, seconds, Duration::from_secs(15))
    }

    pub fn with_grace(to_helper: W, from_helper: impl Read + Send + 'static, seconds: u16, grace: Duration) -> Self {
        let (tx, rx) = mpsc::sync_channel(4);
        let viewing = Arc::new(Viewing::default());
        let seen = Arc::clone(&viewing);
        std::thread::spawn(move || {
            let mut from_helper = from_helper;
            // (A message that is not one ends the reading: every question after it is answered No.)
            while let Ok(Some(message)) = read_from_helper(&mut from_helper) {
                match message {
                    FromHelper::Answer(answer) => {
                        if answer.allow {
                            seen.yes_said(answer.id);
                        }
                        if tx.send(answer).is_err() {
                            return;
                        }
                    }
                    FromHelper::Stop { id } => seen.stop_said(id),
                }
            }
        });
        Self { to_helper: Mutex::new((to_helper, 1)), answers: Mutex::new(rx), viewing, seconds, grace }
    }
}

impl<W: Write + Send + 'static> Asks for LinkAsks<W> {
    fn ask(&self) -> bool {
        // One question at a time: the next waits here.
        let mut to_helper = self.to_helper.lock().unwrap_or_else(|gone| gone.into_inner());
        let answers = self.answers.lock().unwrap_or_else(|gone| gone.into_inner());
        let id = to_helper.1;
        // (0 is nobody's.)
        to_helper.1 = id.checked_add(1).unwrap_or(1);
        // What came before this question was asked answers nothing.
        while answers.try_recv().is_ok() {}
        self.viewing.asking(id);
        let ask = encode_ask(Ask { id, seconds: self.seconds });
        let sent = to_helper.0.write_all(&ask).and_then(|()| to_helper.0.flush()).is_ok();
        let until = Instant::now() + Duration::from_secs(u64::from(self.seconds)) + self.grace;
        let allowed = sent
            && loop {
                let Some(left) = until.checked_duration_since(Instant::now()) else {
                    break false;
                };
                match answers.recv_timeout(left) {
                    Ok(answer) if answer.id == id => break answer.allow,
                    // An answer to another question: not an answer to this one.
                    Ok(_) => {}
                    // No answer in time, or the link ended.
                    Err(_) => break false,
                }
            };
        if !allowed {
            // No longer asked: a Yes that comes later lets nobody in and serves nobody.
            self.viewing.asking(0);
        }
        allowed
    }

    fn stop_asked(&self) -> bool {
        self.viewing.stop_asked()
    }

    fn ended(&self) {
        // The helper is told, so that its mark goes; where nobody was let in there is nothing to tell.
        if let Some(id) = self.viewing.over() {
            let mut to_helper = self.to_helper.lock().unwrap_or_else(|gone| gone.into_inner());
            let _ = to_helper.0.write_all(&encode_ended(id)).and_then(|()| to_helper.0.flush());
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::Cursor;

    /// Says Yes to everything: what a service with no question would amount to.
    struct AnyoneIn;
    impl Asks for AnyoneIn {
        fn ask(&self) -> bool {
            true
        }
    }

    // Attended mode promises the person a question. A service started attended whose question cannot be
    // asked must not serve at all; before, it fell back to no question and let every viewer with the secret
    // in unasked.
    #[test]
    fn attended_without_the_question_s_pipes_is_refused_never_served_unasked() {
        let made = |_: (), _: u16| -> Arc<dyn Asks> { Arc::new(AnyoneIn) };
        assert!(attended_asks(Some(60), None::<()>, made).is_err(), "attended with no question served");
        assert!(attended_asks(None, Some(()), made).is_err());
        assert!(attended_asks(None, None::<()>, made).unwrap().is_none());
        let mut seconds = 0;
        let asks = attended_asks(Some(45), Some(()), |(), s| -> Arc<dyn Asks> {
            seconds = s;
            Arc::new(AnyoneIn)
        });
        assert!(asks.unwrap().is_some());
        assert_eq!(seconds, 45);
    }

    #[test]
    fn each_message_is_read_as_it_was_written() {
        let ask = Ask { id: 0x0102_0304, seconds: 60 };
        assert_eq!(read_from_service(&mut Cursor::new(encode_ask(ask))).unwrap(), Some(FromService::Ask(ask)));
        assert_eq!(read_from_service(&mut Cursor::new(encode_ended(9))).unwrap(), Some(FromService::Ended { id: 9 }));
        for allow in [false, true] {
            let answer = Answer { id: u32::MAX, allow };
            assert_eq!(read_from_helper(&mut Cursor::new(encode_answer(answer))).unwrap(), Some(FromHelper::Answer(answer)));
        }
        assert_eq!(read_from_helper(&mut Cursor::new(encode_stop(7))).unwrap(), Some(FromHelper::Stop { id: 7 }));
        // The end between messages is the end; inside one, an error.
        assert_eq!(read_from_service(&mut Cursor::new([])).unwrap(), None);
        assert_eq!(read_from_helper(&mut Cursor::new([])).unwrap(), None);
        assert!(read_from_service(&mut Cursor::new(&encode_ask(ask)[..6])).is_err());
        assert!(read_from_helper(&mut Cursor::new(&encode_answer(Answer { id: 1, allow: true })[..5])).is_err());
    }

    #[test]
    fn only_the_byte_one_is_yes_and_anything_else_but_zero_ends_the_link() {
        let mut m = encode_answer(Answer { id: 7, allow: true });
        for byte in 0..=255u8 {
            m[5] = byte;
            match read_from_helper(&mut Cursor::new(m)) {
                Ok(Some(FromHelper::Answer(a))) => assert_eq!((byte, a.allow), (u8::from(a.allow), byte == 1), "{byte:#04x}"),
                Ok(other) => panic!("{byte:#04x}: {other:?}"),
                Err(_) => assert!(byte > 1, "{byte:#04x}"),
            }
        }
        // Every kind but the helper's two is refused, and a Stop with anything after it; the service's own
        // kinds are not the helper's, nor the helper's the service's.
        for kind in 0..=255u8 {
            let mut m = encode_answer(Answer { id: 7, allow: true });
            m[0] = kind;
            assert_eq!(read_from_helper(&mut Cursor::new(m)).is_ok(), kind == ANSWER, "{kind:#04x}");
            let mut q = encode_ask(Ask { id: 7, seconds: 0 });
            q[0] = kind;
            assert_eq!(read_from_service(&mut Cursor::new(q)).is_ok(), kind == ASK || kind == ENDED, "{kind:#04x}");
        }
        let mut ended = encode_ended(7);
        ended[6] = 1;
        assert!(read_from_service(&mut Cursor::new(ended)).is_err());
    }

    #[test]
    fn after_a_no_nothing_is_asked_for_a_while_and_after_three_for_an_hour() {
        let start = Instant::now();
        let mut p = Pauses::default();
        assert!(p.may_ask(start));
        p.denied(start);
        assert!(!p.may_ask(start + PAUSE - Duration::from_secs(1)));
        assert!(p.may_ask(start + PAUSE));
        // A second and a third within ten minutes: an hour from the third.
        p.denied(start + Duration::from_secs(100));
        assert!(p.may_ask(start + Duration::from_secs(100) + PAUSE));
        let third = start + Duration::from_secs(200);
        p.denied(third);
        assert!(!p.may_ask(third + PAUSE));
        assert!(!p.may_ask(third + LONG_PAUSE - Duration::from_secs(1)));
        assert!(p.may_ask(third + LONG_PAUSE));
        // Three that are not within ten minutes of each other: the short pause each time.
        let mut far = Pauses::default();
        for i in 0..4u64 {
            let at = start + Duration::from_secs(i * 400);
            far.denied(at);
            assert!(far.may_ask(at + PAUSE), "the {i}th");
        }
    }

    /// A mark that writes down what is done with it, and keeps the Stop it was given.
    #[derive(Default)]
    struct Marked {
        did: Vec<&'static str>,
        stop: Option<Box<dyn FnOnce() + Send>>,
    }

    impl Mark for Marked {
        fn show(&mut self, stop: Box<dyn FnOnce() + Send>) {
            self.did.push("show");
            self.stop = Some(stop);
        }
        fn hide(&mut self) {
            if self.stop.take().is_some() {
                self.did.push("hide");
            }
        }
    }

    /// What the helper's side made of [from]: what it sent, how long each question was shown for, what was
    /// said, and what was done with the mark. The person answers [answers] in turn; the time goes on by
    /// [step] at each look at the clock.
    fn helper(from: &[FromService], answers: &[Shown], step: Duration) -> (Vec<FromHelper>, Vec<u16>, Vec<String>, Vec<&'static str>) {
        let mut bytes: Vec<u8> = Vec::new();
        for m in from {
            match m {
                FromService::Ask(a) => bytes.extend_from_slice(&encode_ask(*a)),
                FromService::Ended { id } => bytes.extend_from_slice(&encode_ended(*id)),
            }
        }
        let to = Arc::new(Mutex::new(Vec::new()));
        let (mut shown, mut said) = (Vec::new(), Vec::new());
        let mut mark = Marked::default();
        let mut answers = answers.iter();
        let clock = std::cell::Cell::new(Instant::now());
        serve_questions(
            &mut Cursor::new(bytes),
            to.clone(),
            |seconds| {
                shown.push(seconds);
                *answers.next().expect("asked more often than the test answers")
            },
            &mut mark,
            || {
                clock.set(clock.get() + step);
                clock.get()
            },
            |what| said.push(what.to_owned()),
        )
        .unwrap();
        let mut sent = Vec::new();
        let mut c = Cursor::new(to.lock().unwrap().clone());
        while let Some(m) = read_from_helper(&mut c).unwrap() {
            sent.push(m);
        }
        (sent, shown, said, mark.did)
    }

    fn ask(id: u32, seconds: u16) -> FromService {
        FromService::Ask(Ask { id, seconds })
    }

    fn answer(id: u32, allow: bool) -> FromHelper {
        FromHelper::Answer(Answer { id, allow })
    }

    #[test]
    fn the_helper_answers_each_question_with_what_the_person_said() {
        // (Ten minutes pass between questions: no pause is in the way.)
        let asks = [ask(1, 60), ask(2, 1), ask(3, 9999), ask(9, 60)];
        let (sent, shown, _, _) = helper(&asks, &[Shown::Yes, Shown::No, Shown::NoAnswer, Shown::Yes], Duration::from_secs(700));
        assert_eq!(sent, [answer(1, true), answer(2, false), answer(3, false), answer(9, true)]);
        // The time the service says is kept within the helper's own bounds.
        assert_eq!(shown, [60, LEAST_SECONDS, MOST_SECONDS, 60]);
    }

    #[test]
    fn a_question_too_soon_after_a_no_is_answered_no_without_being_shown() {
        // (One second passes at each look at the clock.)
        let asks = [ask(1, 60), ask(2, 60), ask(3, 60)];
        let (sent, shown, said, did) = helper(&asks, &[Shown::No], Duration::from_secs(1));
        assert_eq!(sent, [answer(1, false), answer(2, false), answer(3, false)]);
        assert_eq!(shown.len(), 1, "shown again within the pause");
        assert!(said[1].contains("without a question"), "{said:?}");
        assert!(did.is_empty(), "a mark without a Yes: {did:?}");
        // No answer counts as a No does.
        let (sent, shown, _, _) = helper(&asks[..2], &[Shown::NoAnswer], Duration::from_secs(1));
        assert_eq!((sent.len(), shown.len()), (2, 1));
        // After a Yes the next is asked at once.
        let (sent, shown, _, _) = helper(&asks[..2], &[Shown::Yes, Shown::Yes], Duration::from_secs(1));
        assert_eq!((sent[1], shown.len()), (answer(2, true), 2));
    }

    #[test]
    fn the_mark_is_there_from_a_yes_until_the_service_says_the_viewer_has_gone() {
        // Yes, the viewer goes, No, Yes, and the link ends with that viewer still there.
        let from = [ask(1, 60), FromService::Ended { id: 1 }, ask(2, 60), FromService::Ended { id: 2 }, ask(3, 60)];
        let (sent, _, _, did) = helper(&from, &[Shown::Yes, Shown::No, Shown::Yes], Duration::from_secs(700));
        assert_eq!(sent, [answer(1, true), answer(2, false), answer(3, true)]);
        // Shown for the first and hidden at its end; nothing for the No; shown for the third and hidden as
        // the link ended.
        assert_eq!(did, ["show", "hide", "show", "hide"]);
        // A new question while a mark is up (the service never said that viewer had gone): the mark goes
        // before the person is asked again.
        let (_, _, _, did) = helper(&[ask(1, 60), ask(2, 60)], &[Shown::Yes, Shown::No], Duration::from_secs(700));
        assert_eq!(did, ["show", "hide"]);
    }

    #[test]
    fn the_mark_goes_when_the_service_says_so_not_at_the_next_question() {
        // What is read from the service, counted; and a mark that writes down how much was read by then.
        struct Counting(Cursor<Vec<u8>>, std::rc::Rc<std::cell::Cell<usize>>);
        impl Read for Counting {
            fn read(&mut self, buf: &mut [u8]) -> io::Result<usize> {
                let n = self.0.read(buf)?;
                self.1.set(self.1.get() + n);
                Ok(n)
            }
        }
        struct At(std::rc::Rc<std::cell::Cell<usize>>, bool, Vec<(&'static str, usize)>);
        impl Mark for At {
            fn show(&mut self, _: Box<dyn FnOnce() + Send>) {
                self.1 = true;
                self.2.push(("show", self.0.get()));
            }
            fn hide(&mut self) {
                if std::mem::take(&mut self.1) {
                    self.2.push(("hide", self.0.get()));
                }
            }
        }
        let read = std::rc::Rc::new(std::cell::Cell::new(0));
        // A question (Yes), that viewer gone, and a long while later another question (No).
        let mut bytes = encode_ask(Ask { id: 1, seconds: 60 }).to_vec();
        bytes.extend_from_slice(&encode_ended(1));
        bytes.extend_from_slice(&encode_ask(Ask { id: 2, seconds: 60 }));
        let mut mark = At(read.clone(), false, Vec::new());
        let mut answers = [Shown::Yes, Shown::No].into_iter();
        serve_questions(
            &mut Counting(Cursor::new(bytes), read),
            Arc::new(Mutex::new(Vec::new())),
            |_| answers.next().unwrap(),
            &mut mark,
            Instant::now,
            |_| {},
        )
        .unwrap();
        // Shown when the first question was read (7 bytes), gone when the gone-message was (14), before
        // the second question was read at all.
        assert_eq!(mark.2, [("show", 7), ("hide", 14)]);
    }

    #[test]
    fn a_click_on_the_mark_sends_stop_for_the_viewer_it_is_there_for() {
        let to = Arc::new(Mutex::new(Vec::new()));
        let mut mark = Marked::default();
        // The mark is shown before the Yes is sent: when it is shown, nothing was sent yet.
        struct Before<'a>(&'a mut Marked, Arc<Mutex<Vec<u8>>>, usize);
        impl Mark for Before<'_> {
            fn show(&mut self, stop: Box<dyn FnOnce() + Send>) {
                self.2 = self.1.lock().unwrap().len();
                self.0.show(stop);
            }
            fn hide(&mut self) {}
        }
        let mut before = Before(&mut mark, to.clone(), usize::MAX);
        let from = encode_ask(Ask { id: 41, seconds: 60 });
        serve_questions(&mut Cursor::new(from), to.clone(), |_| Shown::Yes, &mut before, Instant::now, |_| {}).unwrap();
        assert_eq!(before.2, 0, "the Yes was sent before the mark was shown");
        // The person clicks it.
        (mark.stop.take().expect("no mark was shown"))();
        let mut c = Cursor::new(to.lock().unwrap().clone());
        assert_eq!(read_from_helper(&mut c).unwrap(), Some(answer(41, true)));
        assert_eq!(read_from_helper(&mut c).unwrap(), Some(FromHelper::Stop { id: 41 }));
        assert_eq!(read_from_helper(&mut c).unwrap(), None);
    }

    /// A helper's end that answers each question it reads with [reply] (None: says nothing), and what the
    /// service sent it that was not a question.
    fn asks_answered_by(
        reply: impl Fn(Ask) -> Option<Vec<u8>> + Send + 'static,
    ) -> (LinkAsks<std::io::PipeWriter>, Arc<Mutex<Vec<FromService>>>) {
        let (from_service, to_helper) = std::io::pipe().unwrap();
        let (from_helper, mut to_service) = std::io::pipe().unwrap();
        let others = Arc::new(Mutex::new(Vec::new()));
        let kept = others.clone();
        std::thread::spawn(move || {
            let mut from_service = from_service;
            while let Ok(Some(message)) = read_from_service(&mut from_service) {
                match message {
                    FromService::Ask(ask) => {
                        if let Some(bytes) = reply(ask) {
                            if to_service.write_all(&bytes).is_err() {
                                return;
                            }
                        }
                    }
                    other => kept.lock().unwrap().push(other),
                }
            }
        });
        (LinkAsks::with_grace(to_helper, from_helper, 1, Duration::from_millis(300)), others)
    }

    #[test]
    fn the_service_takes_yes_only_as_the_answer_to_the_question_it_asked() {
        // Yes, then No: each as said.
        let turn = Arc::new(Mutex::new(0u32));
        let t = turn.clone();
        let (asks, _) = asks_answered_by(move |ask| {
            let mut turn = t.lock().unwrap();
            *turn += 1;
            Some(encode_answer(Answer { id: ask.id, allow: *turn == 1 }).to_vec())
        });
        assert!(asks.ask());
        assert!(!asks.ask());
        // Yes to another question than the one asked (the one before, the one after, any): not an answer.
        let (asks, _) = asks_answered_by(|ask| {
            let mut bytes = Vec::new();
            for id in [ask.id.wrapping_sub(1), ask.id + 1, 0, u32::MAX] {
                bytes.extend_from_slice(&encode_answer(Answer { id, allow: true }));
            }
            Some(bytes)
        });
        assert!(!asks.ask());
        // And a Yes that came before anything was asked does not answer the first question.
        let (_from_service, to_helper) = std::io::pipe().unwrap();
        let early = encode_answer(Answer { id: 1, allow: true });
        let asks = LinkAsks::with_grace(to_helper, Cursor::new(early.to_vec()), 1, Duration::from_millis(300));
        std::thread::sleep(Duration::from_millis(200));
        assert!(!asks.ask());
    }

    #[test]
    fn no_answer_in_time_a_broken_answer_and_a_link_that_ended_are_all_no() {
        // Nothing comes back: No, after the time and its grace and not much later.
        let (asks, _) = asks_answered_by(|_| None);
        let started = Instant::now();
        assert!(!asks.ask());
        let took = started.elapsed();
        assert!(took >= Duration::from_millis(1200) && took < Duration::from_secs(5), "{took:?}");
        // A byte that is neither Yes nor No, then a real Yes: the link ended at the first.
        let (asks, _) = asks_answered_by(|ask| {
            let mut bad = encode_answer(Answer { id: ask.id, allow: true });
            bad[5] = 2;
            let mut bytes = bad.to_vec();
            bytes.extend_from_slice(&encode_answer(Answer { id: ask.id, allow: true }));
            Some(bytes)
        });
        assert!(!asks.ask());
        // The helper's end is gone: No, at once.
        let (from_service, to_helper) = std::io::pipe().unwrap();
        drop(from_service);
        let asks = LinkAsks::with_grace(to_helper, Cursor::new(Vec::new()), 1, Duration::from_millis(300));
        let started = Instant::now();
        assert!(!asks.ask());
        assert!(started.elapsed() < Duration::from_secs(1));
    }

    /// Waits (at most 2 seconds) until [is] holds.
    fn soon(is: impl Fn() -> bool) -> bool {
        for _ in 0..200 {
            if is() {
                return true;
            }
            std::thread::sleep(Duration::from_millis(10));
        }
        false
    }

    #[test]
    fn stop_counts_only_for_the_viewer_being_served() {
        // A helper that says Yes, and with it Stop for the question before (not this viewer's).
        let (asks, others) = asks_answered_by(|ask| {
            let mut bytes = encode_stop(ask.id.wrapping_sub(1)).to_vec();
            bytes.extend_from_slice(&encode_answer(Answer { id: ask.id, allow: true }));
            bytes.extend_from_slice(&encode_stop(ask.id + 1));
            bytes.extend_from_slice(&encode_stop(0));
            Some(bytes)
        });
        assert!(!asks.stop_asked(), "before anyone was let in");
        assert!(asks.ask());
        std::thread::sleep(Duration::from_millis(200));
        assert!(!asks.stop_asked(), "a Stop for another viewer stopped this one");
        // The viewer goes: the helper is told which one, once.
        asks.ended();
        assert!(soon(|| *others.lock().unwrap() == [FromService::Ended { id: 1 }]), "{:?}", others.lock().unwrap());
        asks.ended();
        std::thread::sleep(Duration::from_millis(100));
        assert_eq!(others.lock().unwrap().len(), 1, "told again for nobody");

        // A helper that says Yes and then Stop for this viewer.
        let (asks, _) = asks_answered_by(|ask| {
            let mut bytes = encode_answer(Answer { id: ask.id, allow: true }).to_vec();
            bytes.extend_from_slice(&encode_stop(ask.id));
            Some(bytes)
        });
        assert!(asks.ask());
        assert!(soon(|| asks.stop_asked()), "the Stop for this viewer did not arrive");
        // Once it has gone, nothing is left of that Stop for the next: asked, let in, not stopped (this
        // helper says Stop each time, so the next is stopped by its own Stop alone).
        asks.ended();
        assert!(!asks.stop_asked());

        // A helper that says No and Stop for that question: nobody is being served, nothing to stop.
        let (asks, _) = asks_answered_by(|ask| {
            let mut bytes = encode_answer(Answer { id: ask.id, allow: false }).to_vec();
            bytes.extend_from_slice(&encode_stop(ask.id));
            Some(bytes)
        });
        assert!(!asks.ask());
        std::thread::sleep(Duration::from_millis(200));
        assert!(!asks.stop_asked());

        // A Yes that comes after its time is over (the viewer was refused by then), and a Stop behind it:
        // nobody is being served, so nothing is to stop, and nobody is said to have gone.
        let (asks, others) = asks_answered_by(|ask| {
            std::thread::sleep(Duration::from_millis(1800));
            let mut bytes = encode_answer(Answer { id: ask.id, allow: true }).to_vec();
            bytes.extend_from_slice(&encode_stop(ask.id));
            Some(bytes)
        });
        assert!(!asks.ask());
        std::thread::sleep(Duration::from_millis(900));
        assert!(!asks.stop_asked(), "a Yes that came too late let a viewer in");
        asks.ended();
        std::thread::sleep(Duration::from_millis(100));
        assert!(others.lock().unwrap().is_empty(), "{:?}", others.lock().unwrap());
    }
}
