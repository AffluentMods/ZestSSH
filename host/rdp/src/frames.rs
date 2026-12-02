//! The screen, as the server sends it: pictures from a [FrameSource] (DXGI Desktop Duplication on
//! Windows), each changed part of one a bitmap update. Kept apart from capture so that what is sent is
//! tested without anyone's screen.

use core::num::{NonZeroU16, NonZeroUsize};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use anyhow::Result;
use bytes::Bytes;
use ironrdp_server::{BitmapUpdate, DesktopSize, DisplayUpdate, PixelFormat, RdpServerDisplay, RdpServerDisplayUpdates};
use tokio::sync::mpsc;

/// A part of a picture: its left, top, width and height, in pixels.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Rect {
    pub x: u16,
    pub y: u16,
    pub width: u16,
    pub height: u16,
}

/// A picture of the screen: rows of BGRA pixels, [stride] bytes apart, and the parts of it that changed
/// since the last one (all of it, the first time).
#[derive(Debug, Clone)]
pub struct Frame {
    pub width: u16,
    pub height: u16,
    pub stride: usize,
    pub bgra: Vec<u8>,
    pub changed: Vec<Rect>,
}

/// Where the pictures come from.
pub trait FrameSource: Send + 'static {
    /// The screen's size.
    fn size(&self) -> (u16, u16);

    /// The next picture, waiting up to [wait] for the screen to change; None where it did not.
    fn next(&mut self, wait: Duration) -> Result<Option<Frame>>;
}

/// A changed part of the screen and its own pixels: [rect]'s rows of BGRA, nothing between them.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Part {
    pub rect: Rect,
    pub bgra: Vec<u8>,
}

/// Where the changed parts come from: a [FrameSource] on this computer (its pictures cut into parts),
/// or version B's per-session helper, whose parts come over the link (link.rs).
pub trait PartSource: Send + 'static {
    /// The screen's size.
    fn screen_size(&self) -> (u16, u16);

    /// The parts that changed, waiting up to [wait] for the screen to change; None where it did not.
    fn next_parts(&mut self, wait: Duration) -> Result<Option<Vec<Part>>>;
}

impl<S: FrameSource> PartSource for S {
    fn screen_size(&self) -> (u16, u16) {
        self.size()
    }

    fn next_parts(&mut self, wait: Duration) -> Result<Option<Vec<Part>>> {
        Ok(self.next(wait)?.map(|frame| frame_parts(&frame)))
    }
}

/// The bitmap updates of [frame]: one for each changed part, cut to the picture (a part that reaches
/// past it, or a picture shorter than its stride says, sends only what is really there).
pub fn frame_updates(frame: &Frame) -> Vec<BitmapUpdate> {
    frame_parts(frame).into_iter().filter_map(part_update).collect()
}

/// The bitmap update of [part]; None where it is empty or its pixels are not its size.
pub fn part_update(part: Part) -> Option<BitmapUpdate> {
    let r = part.rect;
    let (w, h) = (NonZeroU16::new(r.width)?, NonZeroU16::new(r.height)?);
    let line = usize::from(r.width) * 4;
    if part.bgra.len() != line * usize::from(r.height) {
        return None;
    }
    Some(BitmapUpdate {
        x: r.x,
        y: r.y,
        width: w,
        height: h,
        format: PixelFormat::BgrA32,
        data: Bytes::from(part.bgra),
        stride: NonZeroUsize::new(line)?,
    })
}

/// The changed parts of [frame], each with its own pixels: cut to the picture, as [frame_updates] says.
pub fn frame_parts(frame: &Frame) -> Vec<Part> {
    let mut out = Vec::new();
    let row_bytes = usize::from(frame.width) * 4;
    if frame.width == 0 || frame.height == 0 || frame.stride < row_bytes {
        return out;
    }
    // The rows the buffer really holds.
    let rows = (frame.bgra.len() / frame.stride).min(usize::from(frame.height));
    for part in &frame.changed {
        let x = part.x.min(frame.width);
        let y = part.y.min(rows as u16);
        let width = part.width.min(frame.width - x);
        let height = part.height.min(rows as u16 - y);
        if width == 0 || height == 0 {
            continue;
        }
        let line = usize::from(width) * 4;
        let mut data = Vec::with_capacity(line * usize::from(height));
        for row in usize::from(y)..usize::from(y) + usize::from(height) {
            let start = row * frame.stride + usize::from(x) * 4;
            data.extend_from_slice(&frame.bgra[start..start + line]);
        }
        out.push(Part { rect: Rect { x, y, width, height }, bgra: data });
    }
    out
}

/// The whole screen as the parts so far made it. A source sends only what changed since its last picture,
/// so a viewer that comes after the first is sent this before the changes.
pub struct Kept {
    width: usize,
    height: usize,
    /// Empty until the first part comes (nothing is held for a screen nobody was sent).
    bgra: Vec<u8>,
}

impl Kept {
    pub fn new(size: (u16, u16)) -> Self {
        Self { width: usize::from(size.0), height: usize::from(size.1), bgra: Vec::new() }
    }

    /// Puts [part] into the picture. False, and nothing changed, where it is empty, does not lie on the
    /// screen, or its pixels are not its size.
    pub fn put(&mut self, part: &Part) -> bool {
        let r = part.rect;
        let (x, y, w, h) = (usize::from(r.x), usize::from(r.y), usize::from(r.width), usize::from(r.height));
        if w == 0 || h == 0 || x + w > self.width || y + h > self.height || part.bgra.len() != w * h * 4 {
            return false;
        }
        if self.bgra.is_empty() {
            self.bgra = vec![0; self.width * self.height * 4];
        }
        for row in 0..h {
            let to = ((y + row) * self.width + x) * 4;
            self.bgra[to..to + w * 4].copy_from_slice(&part.bgra[row * w * 4..(row + 1) * w * 4]);
        }
        true
    }

    /// The whole picture, as one part; None before any part came.
    pub fn whole(&self) -> Option<Part> {
        if self.bgra.is_empty() {
            return None;
        }
        // (The sizes came as u16 and are kept as they came.)
        let rect = Rect { x: 0, y: 0, width: self.width as u16, height: self.height as u16 };
        Some(Part { rect, bgra: self.bgra.clone() })
    }
}

/// The source and the screen as it sent it, held by the one viewer being served.
struct Held<S> {
    source: S,
    kept: Kept,
}

/// The display the server asks for: the source's size, and its pictures as updates, to one viewer at a
/// time and to one after another.
pub struct FrameDisplay<S: PartSource> {
    held: Arc<Mutex<Held<S>>>,
    /// The source failed (the helper's link ended, the capture broke): nothing more comes from it, and
    /// the screen kept is no longer the screen. No viewer is sent anything from then on.
    gone: Arc<AtomicBool>,
    size: (u16, u16),
}

impl<S: PartSource> FrameDisplay<S> {
    pub fn new(source: S) -> Self {
        let size = source.screen_size();
        Self { held: Arc::new(Mutex::new(Held { source, kept: Kept::new(size) })), gone: Arc::new(AtomicBool::new(false)), size }
    }
}

/// How long the capture waits for a change before it looks again (and sees whether anyone listens).
pub const WAIT: Duration = Duration::from_millis(100);

#[async_trait::async_trait]
impl<S: PartSource> RdpServerDisplay for FrameDisplay<S> {
    async fn size(&mut self) -> DesktopSize {
        DesktopSize { width: self.size.0, height: self.size.1 }
    }

    async fn updates(&mut self) -> Result<Box<dyn RdpServerDisplayUpdates>> {
        if self.gone.load(Ordering::SeqCst) {
            return Err(anyhow::anyhow!("the screen's source has ended"));
        }
        let held = Arc::clone(&self.held);
        let gone = Arc::clone(&self.gone);
        let (tx, rx) = mpsc::channel(8);
        // Capture blocks (it waits for the screen): a thread of its own, which ends when nobody listens.
        std::thread::spawn(move || {
            // One viewer at a time: the source is this viewer's until its thread ends, which a viewer
            // that came meanwhile waits for here (and is sent nothing until then).
            let mut held = held.lock().unwrap_or_else(|poisoned| poisoned.into_inner());
            // (The viewer went while it waited, or the source failed under the viewer before it.)
            if tx.is_closed() || gone.load(Ordering::SeqCst) {
                return;
            }
            // A viewer after the first: the screen as it is, whole, then what changes.
            if let Some(update) = held.kept.whole().and_then(part_update) {
                if tx.blocking_send(DisplayUpdate::Bitmap(update)).is_err() {
                    return;
                }
            }
            loop {
                match held.source.next_parts(WAIT) {
                    Ok(Some(parts)) => {
                        let mut there = true;
                        for part in parts {
                            // Every part is kept, also after this viewer has gone: the source will not
                            // send it again.
                            if !held.kept.put(&part) || !there {
                                continue;
                            }
                            if let Some(update) = part_update(part) {
                                there = tx.blocking_send(DisplayUpdate::Bitmap(update)).is_ok();
                            }
                        }
                        if !there {
                            return;
                        }
                    }
                    Ok(None) => {
                        if tx.is_closed() {
                            return;
                        }
                    }
                    Err(_) => {
                        gone.store(true, Ordering::SeqCst);
                        return;
                    }
                }
            }
        });
        Ok(Box::new(FrameUpdates { rx }))
    }
}

struct FrameUpdates {
    rx: mpsc::Receiver<DisplayUpdate>,
}

#[async_trait::async_trait]
impl RdpServerDisplayUpdates for FrameUpdates {
    // (Cancel safe, as the server needs: a message not yet taken stays in the channel.)
    async fn next_update(&mut self) -> Result<Option<DisplayUpdate>> {
        Ok(self.rx.recv().await)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// A picture whose every pixel says where it is: (x, y, x ^ y, 255).
    fn picture(width: u16, height: u16, stride: usize, changed: Vec<Rect>) -> Frame {
        let mut bgra = vec![0u8; stride * usize::from(height)];
        for y in 0..usize::from(height) {
            for x in 0..usize::from(width) {
                let p = y * stride + x * 4;
                bgra[p..p + 4].copy_from_slice(&[x as u8, y as u8, (x ^ y) as u8, 255]);
            }
        }
        Frame { width, height, stride, bgra, changed }
    }

    #[test]
    fn each_changed_part_is_an_update_with_its_own_pixels() {
        let f = picture(16, 8, 16 * 4 + 12, vec![Rect { x: 3, y: 2, width: 4, height: 3 }]);
        let u = frame_updates(&f);
        assert_eq!(u.len(), 1);
        let u = &u[0];
        assert_eq!((u.x, u.y, u.width.get(), u.height.get(), u.stride.get()), (3, 2, 4, 3, 16));
        assert_eq!(u.format, PixelFormat::BgrA32);
        // Row 0 of the part is the picture's row 2, from x = 3; the stride's padding is not in it.
        assert_eq!(&u.data[0..8], &[3, 2, 3 ^ 2, 255, 4, 2, 4 ^ 2, 255]);
        assert_eq!(&u.data[32..36], &[3, 4, 3 ^ 4, 255]);
        assert_eq!(u.data.len(), 4 * 3 * 4);
    }

    #[test]
    fn a_part_past_the_picture_is_cut_to_it_and_an_empty_one_is_left_out() {
        let f = picture(
            10,
            10,
            40,
            vec![
                Rect { x: 8, y: 8, width: 50, height: 50 },
                Rect { x: 4, y: 4, width: 0, height: 3 },
                Rect { x: 200, y: 1, width: 5, height: 5 },
            ],
        );
        let u = frame_updates(&f);
        assert_eq!(u.len(), 1);
        assert_eq!((u[0].x, u[0].y, u[0].width.get(), u[0].height.get()), (8, 8, 2, 2));
    }

    #[test]
    fn a_buffer_shorter_than_its_size_says_sends_only_its_rows() {
        let mut f = picture(10, 10, 40, vec![Rect { x: 0, y: 0, width: 10, height: 10 }]);
        f.bgra.truncate(40 * 4 + 7);
        let u = frame_updates(&f);
        assert_eq!(u.len(), 1);
        assert_eq!(u[0].height.get(), 4);
        // A stride too short for a row: nothing.
        let mut bad = picture(10, 2, 40, vec![Rect { x: 0, y: 0, width: 10, height: 2 }]);
        bad.stride = 39;
        assert!(frame_updates(&bad).is_empty());
    }

    struct Played(Vec<Frame>);

    impl FrameSource for Played {
        fn size(&self) -> (u16, u16) {
            (16, 8)
        }

        fn next(&mut self, _wait: Duration) -> Result<Option<Frame>> {
            Ok(self.0.pop())
        }
    }

    #[tokio::test]
    async fn the_display_says_the_size_and_sends_the_pictures_once() {
        let first = picture(16, 8, 64, vec![Rect { x: 0, y: 0, width: 16, height: 8 }]);
        let mut display = FrameDisplay::new(Played(vec![first]));
        let size = display.size().await;
        assert_eq!((size.width, size.height), (16, 8));
        let mut updates = display.updates().await.unwrap();
        match updates.next_update().await.unwrap() {
            Some(DisplayUpdate::Bitmap(b)) => assert_eq!((b.width.get(), b.height.get()), (16, 8)),
            other => panic!("not the picture: {other:?}"),
        }
    }

    fn part(x: u16, y: u16, width: u16, height: u16, value: u8) -> Part {
        Part { rect: Rect { x, y, width, height }, bgra: vec![value; usize::from(width) * usize::from(height) * 4] }
    }

    #[test]
    fn the_kept_screen_is_every_part_put_where_it_lies() {
        let mut kept = Kept::new((4, 3));
        assert!(kept.whole().is_none(), "nothing is held before a part came");
        assert!(kept.put(&part(0, 0, 4, 3, 1)));
        assert!(kept.put(&part(1, 1, 2, 1, 9)));
        // The last pixel of the screen, and a part that ends at its edges.
        assert!(kept.put(&part(3, 2, 1, 1, 7)));
        let whole = kept.whole().unwrap();
        assert_eq!(whole.rect, Rect { x: 0, y: 0, width: 4, height: 3 });
        let px: Vec<u8> = whole.bgra.chunks_exact(4).map(|p| p[0]).collect();
        assert_eq!(px, [1, 1, 1, 1, 1, 9, 9, 1, 1, 1, 1, 7]);
    }

    #[test]
    fn a_part_that_is_not_on_the_screen_or_not_its_size_changes_nothing() {
        let mut kept = Kept::new((4, 3));
        assert!(kept.put(&part(0, 0, 4, 3, 1)));
        let before = kept.whole().unwrap();
        // One past the right edge, one past the bottom, wholly outside, empty, the largest there is.
        for bad in [part(1, 0, 4, 1, 5), part(0, 1, 1, 3, 5), part(4, 0, 1, 1, 5), part(0, 3, 1, 1, 5), part(0, 0, 0, 1, 5),
            part(0, 0, 1, 0, 5), part(u16::MAX, u16::MAX, 1, 1, 5)]
        {
            assert!(!kept.put(&bad), "{:?}", bad.rect);
        }
        // Pixels that are not the part's size: one byte short, one row more.
        let mut short = part(0, 0, 2, 2, 5);
        short.bgra.pop();
        assert!(!kept.put(&short));
        let mut long = part(0, 0, 2, 2, 5);
        long.bgra.extend_from_slice(&[5; 8]);
        assert!(!kept.put(&long));
        assert_eq!(kept.whole().unwrap(), before);
        // And where nothing was put yet, a bad part does not make a picture.
        let mut empty = Kept::new((4, 3));
        assert!(!empty.put(&part(3, 0, 2, 1, 5)));
        assert!(empty.whole().is_none());
    }

    /// The parts it is given, one batch at a time, then nothing changing.
    struct Parts(std::sync::mpsc::Receiver<Vec<Part>>);

    impl PartSource for Parts {
        fn screen_size(&self) -> (u16, u16) {
            (4, 3)
        }

        fn next_parts(&mut self, wait: Duration) -> Result<Option<Vec<Part>>> {
            Ok(self.0.recv_timeout(wait.min(Duration::from_millis(10))).ok())
        }
    }

    async fn next_bitmap(updates: &mut Box<dyn RdpServerDisplayUpdates>) -> BitmapUpdate {
        match tokio::time::timeout(Duration::from_secs(5), updates.next_update()).await {
            Ok(Ok(Some(DisplayUpdate::Bitmap(b)))) => b,
            other => panic!("no picture: {other:?}"),
        }
    }

    #[tokio::test(flavor = "multi_thread")]
    async fn a_viewer_after_the_first_is_sent_the_whole_screen_as_it_is_then_what_changes() {
        let (send, parts) = std::sync::mpsc::channel();
        let mut display = FrameDisplay::new(Parts(parts));
        let mut first = display.updates().await.unwrap();
        send.send(vec![part(0, 0, 4, 3, 1)]).unwrap();
        assert_eq!(next_bitmap(&mut first).await.data.len(), 4 * 3 * 4);
        // A part outside the screen in the same batch as a good one: left out, the good one sent.
        send.send(vec![part(3, 2, 2, 2, 8), part(1, 1, 2, 1, 9)]).unwrap();
        let b = next_bitmap(&mut first).await;
        assert_eq!((b.x, b.y, b.width.get(), b.height.get()), (1, 1, 2, 1));

        // While the first is there, a second is sent nothing.
        let mut second = display.updates().await.unwrap();
        assert!(tokio::time::timeout(Duration::from_millis(300), second.next_update()).await.is_err());
        // The first goes: the second is sent the whole screen with the change in it, then the next change.
        drop(first);
        let whole = next_bitmap(&mut second).await;
        assert_eq!((whole.x, whole.y, whole.width.get(), whole.height.get()), (0, 0, 4, 3));
        let px: Vec<u8> = whole.data.chunks_exact(4).map(|p| p[0]).collect();
        assert_eq!(px, [1, 1, 1, 1, 1, 9, 9, 1, 1, 1, 1, 1]);
        send.send(vec![part(0, 0, 1, 1, 3)]).unwrap();
        let b = next_bitmap(&mut second).await;
        assert_eq!((b.x, b.y, b.width.get(), b.height.get(), b.data[0]), (0, 0, 1, 1, 3));
    }

    /// One whole picture, then the source fails (the helper's link ended, the capture broke).
    struct Fails(u8);

    impl PartSource for Fails {
        fn screen_size(&self) -> (u16, u16) {
            (4, 3)
        }

        fn next_parts(&mut self, _wait: Duration) -> Result<Option<Vec<Part>>> {
            self.0 += 1;
            if self.0 == 1 {
                Ok(Some(vec![part(0, 0, 4, 3, 1)]))
            } else {
                Err(anyhow::anyhow!("the source ended"))
            }
        }
    }

    // The kept screen is for the next viewer of a screen that is still being captured. Once the source has
    // failed nothing more will come from it: a later viewer must be sent no picture at all, not the last
    // one kept as if it were the screen now.
    #[tokio::test(flavor = "multi_thread")]
    async fn a_source_that_failed_is_not_replayed_to_a_later_viewer() {
        let mut display = FrameDisplay::new(Fails(0));
        let mut first = display.updates().await.unwrap();
        assert_eq!(next_bitmap(&mut first).await.data.len(), 4 * 3 * 4);
        // The source fails: the first viewer's pictures end.
        assert!(matches!(tokio::time::timeout(Duration::from_secs(5), first.next_update()).await, Ok(Ok(None))));
        drop(first);
        // A later viewer: no pictures to be had, or none sent; never the kept screen.
        match display.updates().await {
            Err(_) => {}
            Ok(mut second) => {
                let sent = tokio::time::timeout(Duration::from_secs(2), second.next_update()).await;
                assert!(matches!(sent, Ok(Ok(None))), "a later viewer was sent {sent:?}");
            }
        }
    }

    #[tokio::test(flavor = "multi_thread")]
    async fn what_changes_while_nobody_is_there_or_as_a_viewer_goes_is_in_the_next_ones_screen() {
        let (send, parts) = std::sync::mpsc::channel();
        let mut display = FrameDisplay::new(Parts(parts));
        let mut first = display.updates().await.unwrap();
        send.send(vec![part(0, 0, 4, 3, 1)]).unwrap();
        next_bitmap(&mut first).await;
        // The first goes in the middle of a picture's parts: 12 of them, one for each pixel, more than
        // wait to be taken (8), so the sending stops at one of them and the rest are only kept.
        send.send((0..12u8).map(|i| part(u16::from(i % 4), u16::from(i / 4), 1, 1, 20 + i)).collect()).unwrap();
        tokio::time::sleep(Duration::from_millis(200)).await;
        drop(first);
        // And a change while nobody is there.
        send.send(vec![part(0, 0, 1, 1, 50)]).unwrap();
        tokio::time::sleep(Duration::from_millis(100)).await;
        let mut second = display.updates().await.unwrap();
        // Whole pictures and changes until the source has no more: the screen they make is the last one.
        let mut screen = Kept::new((4, 3));
        while let Ok(Ok(Some(DisplayUpdate::Bitmap(b)))) =
            tokio::time::timeout(Duration::from_millis(500), second.next_update()).await
        {
            let rect = Rect { x: b.x, y: b.y, width: b.width.get(), height: b.height.get() };
            assert!(screen.put(&Part { rect, bgra: b.data.to_vec() }));
        }
        let px: Vec<u8> = screen.whole().unwrap().bgra.chunks_exact(4).map(|p| p[0]).collect();
        assert_eq!(px, [50, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31]);
    }
}
