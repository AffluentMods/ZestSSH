// What one bitmap update may cost: the vendored ironrdp-session's ceiling on the bitmaps of one
// PDU (vendor/ironrdp-session/NOTICE-ZESTSSH, MAX_BITMAP_COVER). A rectangle of a bitmap update is
// 18 bytes and may carry no data at all (an empty RLE stream is a valid picture of zeros), a
// fragmented update holds 65,535 of them, and each may be the whole screen: minutes of filling
// and painting inside one call, where the session's stop flag is not looked at. The same bytes are
// a seed of the rdp_session fuzz target (fuzz/harness/rdp.rs, "bitmap_cover").
#![cfg(feature = "rdp")]

use std::time::{Duration, Instant};

use ironrdp_graphics::image_processing::PixelFormat;
use ironrdp_pdu::WriteBuf;
use ironrdp_session::SessionResult;
use ironrdp_session::fast_path::{MAX_BITMAP_COVER, Processor, ProcessorBuilder, UpdateKind};
use ironrdp_session::image::DecodedImage;

fn processor() -> Processor {
    ProcessorBuilder {
        io_channel_id: 1003,
        user_channel_id: 1002,
        share_id: 0x0001_03ea,
        enable_server_pointer: false,
        pointer_software_rendering: false,
    }
    .build()
}

fn le16(v: u16) -> [u8; 2] {
    v.to_le_bytes()
}

/// A bitmap update of `count` rectangles, each the whole `width` by `height` screen as an RLE
/// stream of 24 bits a pixel with no compression header and no data.
fn whole_screen_rectangles(count: u16, width: u16, height: u16) -> Vec<u8> {
    // UPDATETYPE_BITMAP, then the number of rectangles.
    let mut update = [le16(1), le16(count)].concat();
    for _ in 0..count {
        for v in [0, 0, width - 1, height - 1, width, height, 24, 0x0401, 0] {
            update.extend(le16(v));
        }
    }
    update
}

/// One fast-path output PDU of these updates: each a header byte (its code, and in bits 4 and
/// 5 how it is fragmented) and its data.
fn fast_path(updates: &[(u8, &[u8])]) -> Vec<u8> {
    let mut body = Vec::new();
    for (header, data) in updates {
        body.push(*header);
        body.extend(le16(u16::try_from(data.len()).unwrap()));
        body.extend_from_slice(data);
    }
    let total = u16::try_from(body.len() + 3).unwrap();
    assert!(total < 0x8000, "a fast-path PDU is at most 32767 bytes");
    let mut pdu = vec![0x00, 0x80 | (total >> 8) as u8, total as u8];
    pdu.extend(body);
    pdu
}

const BITMAP: u8 = 0x01;
const LAST: u8 = 1 << 4;
const FIRST: u8 = 2 << 4;
const NEXT: u8 = 3 << 4;

fn process(processor: &mut Processor, image: &mut DecodedImage, pdu: &[u8]) -> SessionResult<Vec<UpdateKind>> {
    processor.process(image, pdu, &mut WriteBuf::new(), &mut None)
}

#[test]
fn an_update_of_65535_whole_screen_rectangles_is_refused_at_the_fifth() {
    let (width, height) = (3840u16, 2160u16);
    let mut processor = processor();
    let mut image = DecodedImage::new(PixelFormat::RgbA32, width, height);
    // 1.18 MB, sent as a fragmented update: the pieces are only kept until the last one comes.
    let update = whole_screen_rectangles(u16::MAX, width, height);
    assert_eq!(update.len(), 4 + 18 * 65_535);
    let pieces: Vec<&[u8]> = update.chunks(30_000).collect();
    let started = Instant::now();
    for (i, piece) in pieces.iter().enumerate() {
        let how = if i == 0 { FIRST } else if i + 1 == pieces.len() { LAST } else { NEXT };
        let result = process(&mut processor, &mut image, &fast_path(&[(BITMAP | how, piece)]));
        if i + 1 < pieces.len() {
            assert!(result.is_ok(), "piece {i}: {result:?}");
            continue;
        }
        let error = result.expect_err("65,535 rectangles over the whole screen were all drawn");
        let said = format!("{error}");
        assert!(said.contains("cover the screen more than 4 times"), "{said}");
    }
    // Four whole screens were decoded and drawn, not 65,535 (which is minutes): seconds at
    // most, in a build that is not optimised too.
    let took = started.elapsed();
    assert!(took < Duration::from_secs(60), "the update took {took:?}");
}

#[test]
fn the_count_is_for_one_pdu_with_all_its_updates_and_starts_again_with_the_next() {
    let (width, height) = (64u16, 48u16);
    let mut processor = processor();
    let mut image = DecodedImage::new(PixelFormat::RgbA32, width, height);
    let most = u16::try_from(MAX_BITMAP_COVER).unwrap();
    let within = whole_screen_rectangles(most, width, height);
    // As often as the ceiling says, the whole screen is drawn, PDU after PDU.
    for _ in 0..3 {
        let updates = process(&mut processor, &mut image, &fast_path(&[(BITMAP, &within)])).unwrap();
        assert!(matches!(updates.as_slice(), [UpdateKind::Region(r)] if (r.right, r.bottom) == (width - 1, height - 1)));
    }
    // One more in the same update is refused.
    let over = whole_screen_rectangles(most + 1, width, height);
    assert!(process(&mut processor, &mut image, &fast_path(&[(BITMAP, &over)])).is_err());
    // So are two updates in one PDU that come to more together.
    let half = whole_screen_rectangles(most / 2 + 1, width, height);
    assert!(process(&mut processor, &mut image, &fast_path(&[(BITMAP, &half), (BITMAP, &half)])).is_err());
    // A bitmap wider than its rectangle counts as the bitmap it is: its width is what is
    // filled before a pixel is drawn. One 8192 wide for a rectangle of one column is more than
    // four of these screens.
    let mut wide = [le16(1), le16(1)].concat();
    for v in [0, 0, 0, height - 1, 8192, height, 24, 0x0401, 0] {
        wide.extend(le16(v));
    }
    assert!(process(&mut processor, &mut image, &fast_path(&[(BITMAP, &wide)])).is_err());
    // A real update (rectangles beside each other, the screen once) is far from it.
    let mut tiles = [le16(1), le16(4)].concat();
    for (left, top) in [(0u16, 0u16), (32, 0), (0, 24), (32, 24)] {
        for v in [left, top, left + 31, top + 23, 32, 24, 24, 0x0401, 0] {
            tiles.extend(le16(v));
        }
    }
    for _ in 0..8 {
        assert!(process(&mut processor, &mut image, &fast_path(&[(BITMAP, &tiles)])).is_ok());
    }
}
