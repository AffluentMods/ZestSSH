//! The byte pipe between Dart's SSH channel and a screen engine, and a small mailbox for input.
//! std only (a mutex and a waker), so it needs no tokio feature beyond the io traits.

use crate::screen::LockAnyway as _;
use std::collections::VecDeque;
use std::pin::Pin;
use std::sync::{Arc, Mutex};
use std::task::{Context, Poll, Waker};
use std::time::Duration;

use tokio::io::{AsyncRead, AsyncWrite, ReadBuf};
use tokio::time::Instant;

use super::{CloseReason, FEED_HIGH_MARK, FEED_LOW_MARK, Notifier, event};

/// How the channel under a session ended, as Dart said.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum TransportEnd {
    /// The channel's end came with no error: the other side closed it.
    Eof,
    /// The channel or the SSH connection failed: [CloseReason::Ssh] or [CloseReason::Network].
    Failed { reason: CloseReason, message: String },
}

#[derive(Default)]
struct Inbound {
    chunks: VecDeque<Vec<u8>>,
    /// Bytes of the first chunk already read.
    offset: usize,
    queued: usize,
    ended: Option<TransportEnd>,
    /// Dart was told to pause (a feed went over the high mark): tell it when it may resume.
    paused: bool,
    waker: Option<Waker>,
}

/// Bytes from Dart (what the SSH channel received), waiting for the engine.
pub struct Pipe {
    inbound: Mutex<Inbound>,
    notifier: Notifier,
}

impl Pipe {
    pub fn new(notifier: Notifier) -> Self {
        Self { inbound: Mutex::default(), notifier }
    }

    /// Adds bytes; returns how many wait now (Dart pauses its channel above [FEED_HIGH_MARK]
    /// and resumes on [event::DRAINED]).
    pub fn feed(&self, bytes: &[u8]) -> usize {
        let mut i = self.inbound.held();
        if !bytes.is_empty() && i.ended.is_none() {
            i.chunks.push_back(bytes.to_vec());
            i.queued += bytes.len();
        }
        if i.queued > FEED_HIGH_MARK {
            i.paused = true;
        }
        if let Some(w) = i.waker.take() {
            w.wake();
        }
        i.queued
    }

    /// The channel ended: the engine reads the end of the stream after what is queued.
    pub fn end(&self) {
        self.end_with(TransportEnd::Eof);
    }

    /// The channel ended this way: after what is queued, the engine reads the end of the stream
    /// ([TransportEnd::Eof]) or an error with the reason (the first end given counts).
    pub fn end_with(&self, end: TransportEnd) {
        let mut i = self.inbound.held();
        if i.ended.is_none() {
            i.ended = Some(end);
        }
        if let Some(w) = i.waker.take() {
            w.wake();
        }
    }

    pub fn transport_end(&self) -> Option<TransportEnd> {
        self.inbound.held().ended.clone()
    }

    pub fn queued(&self) -> usize {
        self.inbound.held().queued
    }

    fn poll_read(&self, cx: &mut Context<'_>, buf: &mut ReadBuf<'_>) -> Poll<std::io::Result<()>> {
        let mut i = self.inbound.held();
        if i.chunks.is_empty() {
            match &i.ended {
                Some(TransportEnd::Eof) => return Poll::Ready(Ok(())),
                Some(TransportEnd::Failed { message, .. }) => {
                    return Poll::Ready(Err(std::io::Error::new(std::io::ErrorKind::ConnectionAborted, message.clone())));
                }
                None => {}
            }
            i.waker = Some(cx.waker().clone());
            return Poll::Pending;
        }
        while buf.remaining() > 0 {
            let offset = i.offset;
            let Some(front) = i.chunks.front() else { break };
            let n = (front.len() - offset).min(buf.remaining());
            buf.put_slice(&front[offset..offset + n]);
            let done = offset + n == front.len();
            i.queued -= n;
            if done {
                i.chunks.pop_front();
                i.offset = 0;
            } else {
                i.offset += n;
            }
        }
        if i.paused && i.queued < FEED_LOW_MARK {
            i.paused = false;
            let queued = i.queued as i64;
            drop(i);
            self.notifier.signal(event::DRAINED, queued);
        }
        Poll::Ready(Ok(()))
    }
}

/// Writes that go to Dart at once, each a [event::SEND] of its own, before the pace below holds:
/// more than any sign-in or burst of a person's input makes.
pub const SEND_BURST: u32 = 256;

/// How often a write goes to Dart once [SEND_BURST] is used up; one is given back each interval.
/// What is written meanwhile is held and goes as one SEND. Every SEND is a message on Dart's UI
/// isolate (whose queue has no bound) and a packet of its channel, and a server can make an
/// engine write as often as it likes: an empty update, a fence or a clipboard question is a few
/// bytes and each is answered. A session's own writes (keys, the pointer, a request an update)
/// stay far under a thousand a second, so they are never held.
pub const SEND_EVERY: Duration = Duration::from_millis(1);

/// Bytes held for the next SEND above which a writer waits, so the engine that makes them stops
/// (and with it stops reading the server) until they went.
pub const SEND_HELD_MARK: usize = 256 << 10;

/// What a stream holds back from Dart, and how many writes may still go at once.
struct Outbound {
    /// Writes that may go at once ([SEND_BURST] at most).
    tokens: u32,
    /// When the tokens were last counted.
    counted: Instant,
    /// Written while there was no token: the next SEND.
    held: Vec<u8>,
    /// A task waits for the next token to send [Outbound::held].
    sending: bool,
    /// The writer that waits for [Outbound::held] to go.
    writer: Option<Waker>,
}

impl Outbound {
    fn new() -> Self {
        Self { tokens: SEND_BURST, counted: Instant::now(), held: Vec::new(), sending: false, writer: None }
    }

    /// Gives back the tokens of the time since they were last counted.
    fn count(&mut self, now: Instant) {
        let every = SEND_EVERY.as_micros().max(1);
        let earned = now.saturating_duration_since(self.counted).as_micros() / every;
        if earned == 0 {
            return;
        }
        if u128::from(self.tokens) + earned >= u128::from(SEND_BURST) {
            self.tokens = SEND_BURST;
            self.counted = now;
        } else {
            self.tokens += earned as u32;
            self.counted += SEND_EVERY * earned as u32;
        }
    }
}

/// Sends what [out] holds once a token is there, and wakes the writer that waited for it.
async fn send_held(out: Arc<Mutex<Outbound>>, notifier: Notifier) {
    loop {
        let wait = {
            let mut o = out.held();
            o.count(Instant::now());
            if o.tokens > 0 {
                o.tokens -= 1;
                o.sending = false;
                let bytes = std::mem::take(&mut o.held);
                let writer = o.writer.take();
                drop(o);
                if !bytes.is_empty() {
                    notifier.bytes(event::SEND, 0, bytes);
                }
                if let Some(w) = writer {
                    w.wake();
                }
                return;
            }
            o.counted + SEND_EVERY
        };
        tokio::time::sleep_until(wait).await;
    }
}

/// The stream an engine runs on: reads what Dart fed, writes through the callback. Writes go
/// out as they are made, [SEND_BURST] at once and one each [SEND_EVERY] after; beyond that they
/// are gathered into one SEND an interval (a task of the session's runtime sends it, so the
/// runtime needs its timer), and a writer waits while more than [SEND_HELD_MARK] is held.
pub struct DartStream {
    pub pipe: Arc<Pipe>,
    pub notifier: Notifier,
    out: Arc<Mutex<Outbound>>,
}

impl DartStream {
    pub fn new(pipe: Arc<Pipe>, notifier: Notifier) -> Self {
        Self { pipe, notifier, out: Arc::new(Mutex::new(Outbound::new())) }
    }
}

impl AsyncRead for DartStream {
    fn poll_read(self: Pin<&mut Self>, cx: &mut Context<'_>, buf: &mut ReadBuf<'_>) -> Poll<std::io::Result<()>> {
        self.pipe.poll_read(cx, buf)
    }
}

impl AsyncWrite for DartStream {
    fn poll_write(self: Pin<&mut Self>, cx: &mut Context<'_>, data: &[u8]) -> Poll<std::io::Result<usize>> {
        if data.is_empty() {
            return Poll::Ready(Ok(0));
        }
        let mut o = self.out.held();
        o.count(Instant::now());
        // Nothing held and a token left: out at once, as every write of an honest session is.
        if o.held.is_empty() && o.tokens > 0 {
            o.tokens -= 1;
            drop(o);
            self.notifier.bytes(event::SEND, 0, data.to_vec());
            return Poll::Ready(Ok(data.len()));
        }
        // Held for the next SEND, behind what is held already (the order is the stream's). A
        // writer that would hold too much waits for that SEND; a single write of any size is
        // taken when nothing is held, so it always gets through.
        if !o.held.is_empty() && o.held.len() + data.len() > SEND_HELD_MARK {
            o.writer = Some(cx.waker().clone());
            return Poll::Pending;
        }
        o.held.extend_from_slice(data);
        if !o.sending {
            match tokio::runtime::Handle::try_current() {
                Ok(runtime) => {
                    o.sending = true;
                    runtime.spawn(send_held(self.out.clone(), self.notifier));
                }
                // No runtime to wait on (no session runs without one): out at once.
                Err(_) => {
                    let bytes = std::mem::take(&mut o.held);
                    drop(o);
                    self.notifier.bytes(event::SEND, 0, bytes);
                }
            }
        }
        Poll::Ready(Ok(data.len()))
    }
    fn poll_flush(self: Pin<&mut Self>, _cx: &mut Context<'_>) -> Poll<std::io::Result<()>> {
        Poll::Ready(Ok(()))
    }
    fn poll_shutdown(self: Pin<&mut Self>, _cx: &mut Context<'_>) -> Poll<std::io::Result<()>> {
        Poll::Ready(Ok(()))
    }
}

/// Messages from any thread to the session's async loop.
pub struct Mailbox<T> {
    inner: Mutex<(VecDeque<T>, Option<Waker>)>,
}

impl<T> Default for Mailbox<T> {
    fn default() -> Self {
        Self { inner: Mutex::new((VecDeque::new(), None)) }
    }
}

impl<T> Mailbox<T> {
    pub fn push(&self, item: T) {
        let mut g = self.inner.held();
        g.0.push_back(item);
        if let Some(w) = g.1.take() {
            w.wake();
        }
    }

    /// The next message (cancel-safe: nothing is taken until it is returned).
    pub async fn recv(&self) -> T {
        std::future::poll_fn(|cx| {
            let mut g = self.inner.held();
            match g.0.pop_front() {
                Some(item) => Poll::Ready(item),
                None => {
                    g.1 = Some(cx.waker().clone());
                    Poll::Pending
                }
            }
        })
        .await
    }
}
