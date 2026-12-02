//! The extended clipboard (rfbproto, "Extended Clipboard Pseudo-Encoding"): UTF-8 text in
//! ServerCutText and ClientCutText with a negative length. Ours (ZestSSH), not from vnc-rs.
//!
//! Only the text format is used. What the engine does:
//! - the server's caps: answer with ours (text; request, peek, notify, provide; size 0, so the
//!   server announces with notify and the engine asks);
//! - notify with text: request it; provide: the text becomes [VncEvent::Text];
//! - request: provide the text the app last copied, at most [MAX_ANSWERS_A_SECOND] times a second;
//!   peek: notify what there is;
//! - the app copies: notify when the server takes notify (then provide on its request), else
//!   provide at once;
//! - the app stops sharing ([Own::share]): the text is wiped, and a request or a peek is answered
//!   "nothing" until it shares again.

use std::io::Write;
use std::time::{Duration, Instant};

use zeroize::Zeroizing;

use crate::vnc::engine::VncError;

pub(crate) const TEXT: u32 = 1;
pub(crate) const CAPS: u32 = 1 << 24;
pub(crate) const REQUEST: u32 = 1 << 25;
pub(crate) const PEEK: u32 = 1 << 26;
pub(crate) const NOTIFY: u32 = 1 << 27;
pub(crate) const PROVIDE: u32 = 1 << 28;

/// The most text taken from (or given to) the server, before and after decompression.
pub(crate) const MAX_TEXT: usize = crate::vnc::engine::limits::MAX_TEXT;

/// One extended clipboard message, read.
#[derive(Debug, PartialEq, Eq)]
pub(crate) enum Message {
    /// The sender's formats and actions, and its size limit for each format.
    Caps { flags: u32, sizes: Vec<u32> },
    Request { text: bool },
    Peek,
    Notify { text: bool },
    /// The text, when the provide carried it (LF line ends, no terminating NUL).
    Provide { text: Option<String> },
}

pub(crate) fn parse(body: &[u8]) -> Result<Message, VncError> {
    let flags = u32::from_be_bytes(body.get(..4).ok_or(VncError::InvalidImageData)?.try_into().unwrap());
    let rest = &body[4..];
    let text = flags & TEXT != 0;
    if flags & CAPS != 0 {
        let formats = (flags & 0xffff).count_ones() as usize;
        let sizes = rest
            .chunks_exact(4)
            .take(formats)
            .map(|c| u32::from_be_bytes(c.try_into().unwrap()))
            .collect::<Vec<_>>();
        if sizes.len() != formats {
            return Err(VncError::InvalidImageData);
        }
        return Ok(Message::Caps { flags, sizes });
    }
    if flags & REQUEST != 0 {
        Ok(Message::Request { text })
    } else if flags & PEEK != 0 {
        Ok(Message::Peek)
    } else if flags & NOTIFY != 0 {
        Ok(Message::Notify { text })
    } else if flags & PROVIDE != 0 {
        Ok(Message::Provide { text: provided_text(flags, rest)? })
    } else {
        Err(VncError::InvalidImageData)
    }
}

/// The text of a provide's zlib stream: for each format in the flags, in bit order, a U32 size
/// and the data; text comes first when there.
fn provided_text(flags: u32, compressed: &[u8]) -> Result<Option<String>, VncError> {
    if flags & TEXT == 0 {
        return Ok(None);
    }
    let inflated = inflate(compressed, MAX_TEXT + 4)?;
    let size = u32::from_be_bytes(inflated.get(..4).ok_or(VncError::InvalidImageData)?.try_into().unwrap()) as usize;
    // Checked: on a 32-bit target 4 + a size near u32::MAX wraps (from a security review).
    let end = size.checked_add(4).ok_or(VncError::InvalidImageData)?;
    let data = inflated.get(4..end).ok_or(VncError::InvalidImageData)?;
    let data = data.strip_suffix(&[0]).unwrap_or(data);
    Ok(Some(String::from_utf8_lossy(data).replace("\r\n", "\n")))
}

/// Inflates a zlib stream that may not be finished (TigerVNC flushes its provide's stream but
/// does not end it), up to [limit] bytes, so a small message cannot unpack into gigabytes.
fn inflate(compressed: &[u8], limit: usize) -> Result<Vec<u8>, VncError> {
    let mut z = flate2::Decompress::new(true);
    let mut out = Vec::with_capacity(compressed.len().saturating_mul(4).min(limit));
    loop {
        let consumed = z.total_in() as usize;
        if out.len() == out.capacity() {
            if out.len() >= limit {
                return Err(VncError::InvalidImageData);
            }
            out.reserve((out.len().max(4096)).min(limit - out.len()));
        }
        let before = out.len();
        let status = z
            .decompress_vec(&compressed[consumed..], &mut out, flate2::FlushDecompress::Sync)
            .map_err(|_| VncError::InvalidImageData)?;
        let done = z.total_in() as usize >= compressed.len();
        match status {
            flate2::Status::StreamEnd => return Ok(out),
            _ if done && out.len() < out.capacity() => return Ok(out),
            _ if out.len() == before && z.total_in() as usize == consumed && out.len() < out.capacity() => {
                // No progress with room to spare: the input is cut short.
                return Ok(out);
            }
            _ => {}
        }
    }
}

/// Our caps: text, and every action; size 0, so text is announced rather than pushed.
pub(crate) fn caps() -> Vec<u8> {
    let mut body = (CAPS | TEXT | REQUEST | PEEK | NOTIFY | PROVIDE).to_be_bytes().to_vec();
    body.extend_from_slice(&0u32.to_be_bytes());
    body
}

pub(crate) fn request_text() -> Vec<u8> {
    (REQUEST | TEXT).to_be_bytes().to_vec()
}

pub(crate) fn notify(has_text: bool) -> Vec<u8> {
    (NOTIFY | if has_text { TEXT } else { 0 }).to_be_bytes().to_vec()
}

/// A provide with the text (CRLF line ends, a terminating NUL), or with no format at all.
pub(crate) fn provide(text: Option<&str>) -> Vec<u8> {
    let Some(text) = text else {
        let mut body = PROVIDE.to_be_bytes().to_vec();
        body.extend(compress(&[]));
        return body;
    };
    // The size, then the text with CR LF line ends, cut at the limit and ended by a NUL. Built
    // in one buffer that is large enough from the start (it never moves) and wiped when it goes.
    let mut plain = Zeroizing::new(Vec::with_capacity(5 + (text.len() * 2).min(MAX_TEXT)));
    plain.extend_from_slice(&[0; 4]);
    let end = 4 + MAX_TEXT - 1;
    let mut before = 0u8;
    for &byte in text.as_bytes() {
        if byte == b'\n' && before != b'\r' && plain.len() < end {
            plain.push(b'\r');
        }
        if plain.len() >= end {
            break;
        }
        plain.push(byte);
        before = byte;
    }
    plain.push(0);
    let size = (plain.len() - 4) as u32;
    plain[..4].copy_from_slice(&size.to_be_bytes());
    let mut body = (PROVIDE | TEXT).to_be_bytes().to_vec();
    body.extend(compress(&plain));
    body
}

/// How often a second this device's text is given, however often the server asks (as RDP's
/// clipboard channel has it): each answer is the whole text again, up to 1 MiB for a request of
/// 12 bytes, and a server asking without end would have the device send without end. A paste asks
/// once; a clipboard manager on the remote once more. Beyond it a request is answered with no
/// text.
pub(crate) const MAX_ANSWERS_A_SECOND: u32 = 4;

/// This device's clipboard as the engine holds it for the server's requests.
#[derive(Default)]
pub(crate) struct Own {
    /// The app stopped sharing: nothing is kept and nothing given until it shares again.
    off: bool,
    /// The text the app last copied; wiped when it goes.
    text: Option<Zeroizing<String>>,
    /// That text as a provide, compressed the first time it is given: the bytes are the same for
    /// every request after it. Wiped with the text.
    provided: Option<Zeroizing<Vec<u8>>>,
    /// Answers that carried the text in the second that began at [Own::since].
    answers: u32,
    since: Option<Instant>,
}

impl Own {
    /// The app's text, kept for the server's requests. False (and the text wiped) while sharing
    /// is off.
    pub(crate) fn keep(&mut self, text: Zeroizing<String>) -> bool {
        if self.off {
            return false;
        }
        self.provided = None;
        self.text = Some(text);
        true
    }

    /// Sharing on or off. Off wipes the text; true when there was some (the server may have
    /// been told of it).
    pub(crate) fn share(&mut self, on: bool) -> bool {
        self.off = !on;
        if on {
            return false;
        }
        self.provided = None;
        self.text.take().is_some()
    }

    pub(crate) fn has_text(&self) -> bool {
        !self.off && self.text.is_some()
    }

    /// The provide that carries the text (one with no format when there is none).
    pub(crate) fn provided(&mut self) -> Vec<u8> {
        let Some(text) = self.text.as_ref().filter(|_| !self.off) else { return provide(None) };
        self.provided.get_or_insert_with(|| Zeroizing::new(provide(Some(text)))).to_vec()
    }

    /// The answer to a server's request at [now]: the text where it asked for text, there is
    /// some, it is shared and the second's answers are not used up; else a provide with no format.
    pub(crate) fn answer(&mut self, wants_text: bool, now: Instant) -> Vec<u8> {
        if !wants_text || !self.has_text() {
            return provide(None);
        }
        if self.since.is_none_or(|since| now.duration_since(since) >= Duration::from_secs(1)) {
            self.since = Some(now);
            self.answers = 0;
        }
        if self.answers >= MAX_ANSWERS_A_SECOND {
            return provide(None);
        }
        self.answers += 1;
        self.provided()
    }
}

/// The provide's zlib stream flushed (Z_SYNC_FLUSH) and not ended, as TigerVNC writes it:
/// libvncserver 0.9.14 (Ubuntu 24.04, Linux Mint 22) inflates the size and then the text, each
/// with Z_NO_FLUSH, and takes anything but Z_OK for an error that closes the session, so a stream
/// ended right after the text (Z_STREAM_END) ended the session at the first paste. A reader that
/// wants the end reads every byte all the same.
fn compress(plain: &[u8]) -> Vec<u8> {
    let mut z = flate2::write::ZlibEncoder::new(Vec::new(), flate2::Compression::default());
    z.write_all(plain).expect("writing to memory");
    z.flush().expect("writing to memory");
    std::mem::take(z.get_mut())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn caps_parse_and_ours_are_well_formed() {
        let mut server = (CAPS | TEXT | 2 | REQUEST | NOTIFY | PROVIDE).to_be_bytes().to_vec();
        server.extend_from_slice(&20_971_520u32.to_be_bytes());
        server.extend_from_slice(&0u32.to_be_bytes());
        assert_eq!(
            parse(&server).unwrap(),
            Message::Caps { flags: CAPS | TEXT | 2 | REQUEST | NOTIFY | PROVIDE, sizes: vec![20_971_520, 0] }
        );
        // One size a format: a missing one is refused.
        assert!(parse(&server[..8]).is_err());
        assert_eq!(caps(), [0x1f, 0, 0, 1, 0, 0, 0, 0]);
        assert!(matches!(parse(&caps()).unwrap(), Message::Caps { sizes, .. } if sizes == [0]));
    }

    #[test]
    fn provide_round_trips_utf8_with_crlf_and_the_nul() {
        let body = provide(Some("grüße\n日本語 ✓"));
        let compressed = &body[4..];
        let plain = inflate(compressed, 1 << 20).unwrap();
        let text = "grüße\r\n日本語 ✓\0".as_bytes();
        assert_eq!(&plain[..4], (text.len() as u32).to_be_bytes());
        assert_eq!(&plain[4..], text);
        assert_eq!(parse(&body).unwrap(), Message::Provide { text: Some("grüße\n日本語 ✓".into()) });
        // No text: no format and an empty stream.
        assert_eq!(parse(&provide(None)).unwrap(), Message::Provide { text: None });
    }

    #[test]
    fn a_provide_whose_stream_is_flushed_but_not_ended_is_read() {
        // TigerVNC flushes the zlib stream of its provide (Z_SYNC_FLUSH) without ending it.
        let text = "from X: héllo ✓\r\nline two\0".as_bytes();
        let mut plain = (text.len() as u32).to_be_bytes().to_vec();
        plain.extend_from_slice(text);
        let mut z = flate2::write::ZlibEncoder::new(Vec::new(), flate2::Compression::default());
        z.write_all(&plain).unwrap();
        z.flush().unwrap();
        let mut body = (PROVIDE | TEXT).to_be_bytes().to_vec();
        body.extend_from_slice(z.get_ref());
        assert_eq!(parse(&body).unwrap(), Message::Provide { text: Some("from X: héllo ✓\nline two".into()) });
    }

    /// libvncserver 0.9.14 (Ubuntu 24.04, Linux Mint 22) reads a provide in steps, each an inflate
    /// that must answer Z_OK: the size, then that many bytes. A stream ended right after the text
    /// answers Z_STREAM_END to the second, which it takes for an error and closes the session.
    #[test]
    fn a_provide_is_read_as_libvncserver_reads_it() {
        for text in [Some("kept here: héllo, 世界\nsecond line"), Some(""), None] {
            let body = provide(text);
            let flags = u32::from_be_bytes(body[..4].try_into().unwrap());
            let mut z = flate2::Decompress::new(true);
            let mut input = &body[4..];
            for format in 0..16 {
                if flags & (1 << format) == 0 {
                    continue;
                }
                let mut size = [0u8; 4];
                let before = z.total_in();
                let status = z.decompress(input, &mut size, flate2::FlushDecompress::None).unwrap();
                assert_eq!(status, flate2::Status::Ok, "the size of {text:?}");
                input = &input[(z.total_in() - before) as usize..];
                let mut data = vec![0u8; u32::from_be_bytes(size) as usize];
                let before = z.total_in();
                let out = z.total_out();
                let status = z.decompress(input, &mut data, flate2::FlushDecompress::None).unwrap();
                assert_eq!(status, flate2::Status::Ok, "the text of {text:?}");
                assert_eq!((z.total_out() - out) as usize, data.len());
                input = &input[(z.total_in() - before) as usize..];
                let expected = format!("{}\0", text.unwrap().replace('\n', "\r\n"));
                assert_eq!(data, expected.as_bytes());
            }
        }
    }

    #[test]
    fn a_provide_cuts_long_text_at_the_limit_and_keeps_line_ends_as_before() {
        for (text, wire) in [("a\nb", "a\r\nb"), ("a\r\nb", "a\r\nb"), ("a\rb\n", "a\rb\r\n"), ("\n\n", "\r\n\r\n"), ("\r\r\n", "\r\r\n")] {
            let plain = inflate(&provide(Some(text))[4..], 1 << 20).unwrap();
            assert_eq!(&plain[4..], format!("{wire}\0").as_bytes(), "{text:?}");
        }
        let plain = inflate(&provide(Some(&"x".repeat(2 * MAX_TEXT)))[4..], MAX_TEXT + 4).unwrap();
        assert_eq!(plain.len(), 4 + MAX_TEXT);
        assert_eq!(&plain[..4], (MAX_TEXT as u32).to_be_bytes());
        assert_eq!(plain[4 + MAX_TEXT - 1], 0);
        let plain = inflate(&provide(Some(&"\n".repeat(MAX_TEXT)))[4..], MAX_TEXT + 4).unwrap();
        assert_eq!(plain.len(), 4 + MAX_TEXT);
    }

    #[test]
    fn this_devices_text_is_given_a_few_times_a_second_and_compressed_once() {
        let mut own = Own::default();
        let now = Instant::now();
        // Nothing kept: a provide with no format.
        assert_eq!(parse(&own.answer(true, now)).unwrap(), Message::Provide { text: None });
        assert!(own.keep(Zeroizing::new("kept here".to_owned())));
        assert!(own.has_text());
        // A request for other formats only gets none, and does not count.
        assert_eq!(parse(&own.answer(false, now)).unwrap(), Message::Provide { text: None });
        for _ in 0..MAX_ANSWERS_A_SECOND {
            assert_eq!(parse(&own.answer(true, now)).unwrap(), Message::Provide { text: Some("kept here".into()) });
        }
        // The compressed bytes are kept, not made again for each request.
        let kept = own.provided.as_ref().unwrap().as_ptr();
        assert_eq!(parse(&own.answer(true, now + Duration::from_millis(999))).unwrap(), Message::Provide { text: None });
        assert_eq!(
            parse(&own.answer(true, now + Duration::from_secs(1))).unwrap(),
            Message::Provide { text: Some("kept here".into()) }
        );
        assert_eq!(own.provided.as_ref().unwrap().as_ptr(), kept);
        // Another text: its own bytes.
        assert!(own.keep(Zeroizing::new("another".to_owned())));
        assert!(own.provided.is_none());
        assert_eq!(parse(&own.provided()).unwrap(), Message::Provide { text: Some("another".into()) });
    }

    #[test]
    fn sharing_turned_off_wipes_the_text_and_keeps_none_until_it_is_on_again() {
        let mut own = Own::default();
        let now = Instant::now();
        assert!(!own.share(false), "there was no text");
        assert!(!own.share(true) && own.keep(Zeroizing::new("kept here".to_owned())));
        let _ = own.provided();
        assert!(own.share(false), "there was text");
        assert!(own.text.is_none() && own.provided.is_none() && !own.has_text());
        assert_eq!(parse(&own.answer(true, now)).unwrap(), Message::Provide { text: None });
        assert_eq!(parse(&own.provided()).unwrap(), Message::Provide { text: None });
        // Text given while it is off is not kept.
        assert!(!own.keep(Zeroizing::new("not kept".to_owned())));
        assert!(own.text.is_none());
        own.share(true);
        assert!(!own.has_text());
        assert!(own.keep(Zeroizing::new("kept again".to_owned())));
        assert_eq!(parse(&own.answer(true, now)).unwrap(), Message::Provide { text: Some("kept again".into()) });
    }

    #[test]
    fn actions_parse_and_a_bomb_is_bounded() {
        assert_eq!(parse(&request_text()).unwrap(), Message::Request { text: true });
        assert_eq!(parse(&notify(true)).unwrap(), Message::Notify { text: true });
        assert_eq!(parse(&notify(false)).unwrap(), Message::Notify { text: false });
        assert_eq!(parse(&PEEK.to_be_bytes()).unwrap(), Message::Peek);
        assert!(parse(&[0, 0]).is_err());
        // A size beyond what the stream holds is refused, not trusted.
        let mut plain = 100_000_000u32.to_be_bytes().to_vec();
        plain.extend(std::iter::repeat_n(b'a', 2 * MAX_TEXT));
        let mut body = (PROVIDE | TEXT).to_be_bytes().to_vec();
        body.extend(compress(&plain));
        assert!(parse(&body).is_err());
        // The largest size a server can write (4 more would wrap a 32-bit usize): refused too.
        let mut plain = u32::MAX.to_be_bytes().to_vec();
        plain.extend(b"text");
        let mut body = (PROVIDE | TEXT).to_be_bytes().to_vec();
        body.extend(compress(&plain));
        assert!(matches!(parse(&body), Err(VncError::InvalidImageData)));
    }
}
