use core::cmp::min;

use ironrdp_graphics::image_processing::PixelFormat;
use ironrdp_graphics::rectangle_processing::Region;
use ironrdp_graphics::rfx::{TILE_SIZE, TileDecoder};
use ironrdp_pdu::codecs::rfx::{self, EntropyAlgorithm, RfxRectangle, Tile};
use ironrdp_pdu::geometry::{InclusiveRectangle, Rectangle as _};
use ironrdp_pdu::{Decode as _, ReadCursor, decode_cursor};
use tracing::{debug, instrument, trace};

use crate::image::DecodedImage;
use crate::{SessionResult, custom_err, general_err, reason_err};

pub type FrameId = u32;

/// ZestSSH: the most region-clipping work one RemoteFX frame may ask for: the rectangles looked at
/// while its region is put together, plus its tiles times the rectangles the region then has.
/// The ceiling ironrdp-egfx 0.5.0 has for RemoteFX in the graphics pipeline
/// (MAX_RFX_CLIPPING_WORK), counted the same way; this older path had none. A frame may name
/// 65,535 rectangles (8 bytes each) and 65,535 tiles: each rectangle rebuilds the whole region,
/// and each tile walks it, so a region of rectangles that do not touch took seconds to put
/// together and as long again to clip its tiles by, for every frame of a PDU, inside one call,
/// which the application cannot stop. Repeated rectangles merge as they are added, so only a
/// region of very many separate ones reaches it.
pub const MAX_CLIPPING_WORK: usize = 1 << 20;

/// ZestSSH: how many times over the picture's tiles the RemoteFX frames of one PDU may name, in all.
/// Every tile named is decoded, the same one again too, in some 22 bytes; without a ceiling one
/// fragmented update was hundreds of thousands of them inside one call, which the application
/// cannot stop.
const MAX_TILE_COVER: usize = 4;

/// ZestSSH: what [MAX_TILE_COVER] comes to at least, for a small picture.
const MIN_TILE_BUDGET: usize = 1024;

/// ZestSSH: counts [tiles] more against what the PDU may name; false once it is past it.
fn tiles_fit(used: &mut usize, tiles: usize, width: u16, height: u16) -> bool {
    *used = used.saturating_add(tiles);
    let grid = usize::from(width.div_ceil(TILE_SIZE)) * usize::from(height.div_ceil(TILE_SIZE));
    *used <= (grid * MAX_TILE_COVER).max(MIN_TILE_BUDGET)
}

pub struct DecodingContext {
    context: rfx::ContextPdu,
    channels: rfx::ChannelsPdu,
    tile_decoder: TileDecoder,
    /// ZestSSH: the tiles named in the PDU being read ([MAX_TILE_COVER]).
    tiles: usize,
}

impl Default for DecodingContext {
    fn default() -> Self {
        Self {
            context: rfx::ContextPdu {
                flags: rfx::OperatingMode::empty(),
                entropy_algorithm: EntropyAlgorithm::Rlgr1,
            },
            channels: rfx::ChannelsPdu(Vec::new()),
            tile_decoder: TileDecoder::new(),
            tiles: 0,
        }
    }
}

impl DecodingContext {
    pub fn new() -> Self {
        Self::default()
    }

    /// ZestSSH: a new PDU, whose tiles are counted from none.
    pub(crate) fn begin_pdu(&mut self) {
        self.tiles = 0;
    }

    pub fn decode(
        &mut self,
        image: &mut DecodedImage,
        destination: &InclusiveRectangle,
        input: &mut ReadCursor<'_>,
    ) -> SessionResult<(FrameId, InclusiveRectangle)> {
        loop {
            let block = rfx::Block::decode(input).map_err(|e| custom_err!("decode block", e))?;

            match block {
                rfx::Block::Sync(_) => {
                    self.process_sync(input)?;
                }
                rfx::Block::CodecChannel(rfx::CodecChannel::FrameBegin(f)) => {
                    return self.process_frame(f, input, image, destination);
                }
                _ => {
                    return Err(reason_err!(
                        "rfx::DecodingContext",
                        "unexpected RFX block type: {:?}",
                        block.block_type()
                    ));
                }
            }
        }
    }

    fn process_sync(&mut self, input: &mut ReadCursor<'_>) -> SessionResult<()> {
        self.process_headers(input)
    }

    fn process_headers(&mut self, input: &mut ReadCursor<'_>) -> SessionResult<()> {
        let mut context = None;
        let mut channels = None;

        // headers can appear in any order: CodecVersions, Channels, Context
        for _ in 0..3 {
            match decode_cursor(input).map_err(|e| custom_err!("decode headers", e))? {
                rfx::Block::CodecChannel(rfx::CodecChannel::Context(c)) => context = Some(c),
                rfx::Block::Channels(c) => channels = Some(c),
                rfx::Block::CodecVersions(_) => (),
                _ => {
                    return Err(general_err!("unexpected RFX block type"));
                }
            }
        }

        let context = context.ok_or_else(|| general_err!("context header is missing"))?;
        let channels = channels.ok_or_else(|| general_err!("channels header is missing"))?;

        if channels.0.is_empty() {
            return Err(general_err!("no RFX channel announced"));
        }

        self.context = context;
        self.channels = channels;

        Ok(())
    }

    #[instrument(skip_all)]
    fn process_frame(
        &mut self,
        frame_begin: rfx::FrameBeginPdu,
        input: &mut ReadCursor<'_>,
        image: &mut DecodedImage,
        destination: &InclusiveRectangle,
    ) -> SessionResult<(FrameId, InclusiveRectangle)> {
        let channel = self
            .channels
            .0
            .first()
            .ok_or_else(|| general_err!("no RFX channel found"))?;
        let width = channel.width.try_into().map_err(|_| general_err!("invalid width"))?;
        let height = channel.height.try_into().map_err(|_| general_err!("invalid height"))?;
        let entropy_algorithm = self.context.entropy_algorithm;

        let region: rfx::Block<'_> = decode_cursor(input).map_err(|e| custom_err!("decode region", e))?;
        let mut region = match region {
            rfx::Block::CodecChannel(rfx::CodecChannel::Region(region)) => region,
            _ => return Err(general_err!("unexpected block type")),
        };
        let tile_set: rfx::Block<'_> = decode_cursor(input).map_err(|e| custom_err!("decode tile_set", e))?;
        let tile_set = match tile_set {
            rfx::Block::CodecChannel(rfx::CodecChannel::TileSet(t)) => t,
            _ => return Err(general_err!("unexpected block type")),
        };
        let frame_end: rfx::Block<'_> = decode_cursor(input).map_err(|e| custom_err!("decode frame_end", e))?;
        if !matches!(frame_end, rfx::Block::CodecChannel(rfx::CodecChannel::FrameEnd(_))) {
            return Err(general_err!("unexpected block type"));
        }

        // ZestSSH: see [MAX_TILE_COVER].
        if !tiles_fit(&mut self.tiles, tile_set.tiles.len(), image.width(), image.height()) {
            return Err(general_err!("the server's RemoteFX frames name more tiles than one message gets"));
        }

        if region.rectangles.is_empty() {
            region.rectangles = vec![RfxRectangle {
                x: 0,
                y: 0,
                width,
                height,
            }];
        }
        let region = region;

        trace!(frame_index = frame_begin.index);
        trace!(destination_rectangle = ?destination);
        trace!(context = ?self.context);
        trace!(channels = ?self.channels);
        trace!(?region);

        // ZestSSH: see [MAX_CLIPPING_WORK].
        let clipping_rectangles = clipping_rectangles(region.rectangles.as_slice(), destination, width, height)
            .filter(|region| {
                region.rectangles.len().max(1).saturating_mul(tile_set.tiles.len()) <= MAX_CLIPPING_WORK
            })
            .ok_or_else(|| general_err!("the server's RemoteFX frame asks for more clipping than a frame gets"))?;
        trace!("Clipping rectangles: {:?}", clipping_rectangles);

        let mut final_update_rectangle = clipping_rectangles.extents.clone();

        for (update_rectangle, tile) in tiles_to_rectangles(tile_set.tiles.as_slice(), destination).zip(&tile_set.tiles)
        {
            let Some(update_rectangle) = update_rectangle else {
                debug!(
                    x = tile.x,
                    y = tile.y,
                    "Skipping tile placed past the u16 coordinate range"
                );
                continue;
            };

            let tile_output = self
                .tile_decoder
                .decode(tile, &tile_set.quants, entropy_algorithm)
                .map_err(|e| custom_err!("decode_tile", e))?;

            let current_update_rectangle = image.apply_tile(
                tile_output,
                PixelFormat::RgbA32,
                &clipping_rectangles,
                &update_rectangle,
            )?;

            final_update_rectangle = final_update_rectangle.union(&current_update_rectangle);
        }

        Ok((frame_begin.index, final_update_rectangle))
    }
}

/// ZestSSH: None once putting the region together has looked at more than [MAX_CLIPPING_WORK]
/// rectangles (each rectangle added looks at every one the region has).
#[cfg_attr(feature = "__test", visibility::make(pub))]
fn clipping_rectangles(
    rectangles: &[RfxRectangle],
    destination: &InclusiveRectangle,
    width: u16,
    height: u16,
) -> Option<Region> {
    let mut clipping_rectangles = Region::new();
    let mut work = 0usize;

    // Exclusive bounds in u32, so that no server-supplied position or size can wrap.
    let right_limit = min(u32::from(destination.left) + u32::from(width), u32::from(u16::MAX) + 1);
    let bottom_limit = min(u32::from(destination.top) + u32::from(height), u32::from(u16::MAX) + 1);

    rectangles
        .iter()
        .filter_map(|r| {
            let left = min(u32::from(destination.left) + u32::from(r.x), right_limit);
            let top = min(u32::from(destination.top) + u32::from(r.y), bottom_limit);
            let right = min(left + u32::from(r.width), right_limit);
            let bottom = min(top + u32::from(r.height), bottom_limit);

            // An empty rectangle covers nothing.
            if left == right || top == bottom {
                return None;
            }

            // INVARIANT: left < right <= right_limit <= u16::MAX + 1, and likewise for top and bottom,
            // so every conversion below succeeds.
            Some(InclusiveRectangle {
                left: u16::try_from(left).ok()?,
                top: u16::try_from(top).ok()?,
                right: u16::try_from(right - 1).ok()?,
                bottom: u16::try_from(bottom - 1).ok()?,
            })
        })
        .try_for_each(|r| {
            work = work.saturating_add(clipping_rectangles.rectangles.len().saturating_add(1));
            if work > MAX_CLIPPING_WORK {
                return None;
            }
            clipping_rectangles.union_rectangle(r);
            Some(())
        })?;

    Some(clipping_rectangles)
}

/// Returns `None` for a tile that starts past the u16 range, since no clipping rectangle can reach it.
/// A tile crossing the end of the range is cut there, like the clipping rectangles.
#[cfg_attr(feature = "__test", visibility::make(pub))]
fn tiles_to_rectangles<'a>(
    tiles: &'a [Tile<'_>],
    destination: &'a InclusiveRectangle,
) -> impl Iterator<Item = Option<InclusiveRectangle>> + 'a {
    tiles.iter().map(|t| {
        let left = t.x.checked_mul(TILE_SIZE)?.checked_add(destination.left)?;
        let top = t.y.checked_mul(TILE_SIZE)?.checked_add(destination.top)?;

        Some(InclusiveRectangle {
            left,
            top,
            right: left.saturating_add(TILE_SIZE - 1),
            bottom: top.saturating_add(TILE_SIZE - 1),
        })
    })
}

#[cfg(test)]
mod zestssh_tests {
    use super::*;

    fn whole(side: u16) -> InclusiveRectangle {
        InclusiveRectangle { left: 0, top: 0, right: side - 1, bottom: side - 1 }
    }

    /// `count` rectangles of 2 by 2 pixels, each 2 pixels from the next: none touches another,
    /// so the region keeps every one.
    fn apart(count: usize, side: u16) -> Vec<RfxRectangle> {
        let per_row = usize::from(side / 4);
        (0..count)
            .map(|i| RfxRectangle { x: (i % per_row) as u16 * 4, y: (i / per_row) as u16 * 4, width: 2, height: 2 })
            .collect()
    }

    #[test]
    fn the_tiles_of_one_pdu_are_held_to_a_few_pictures() {
        // 1920 x 1080 is 30 x 17 tiles.
        let mut used = 0;
        for _ in 0..4 {
            assert!(tiles_fit(&mut used, 510, 1920, 1080));
        }
        assert!(!tiles_fit(&mut used, 1, 1920, 1080));
        assert!(!tiles_fit(&mut 0, 65_535, 1920, 1080));
        assert!(tiles_fit(&mut 0, MIN_TILE_BUDGET, 64, 64));
    }

    #[test]
    fn a_region_of_very_many_separate_rectangles_is_refused_before_it_is_built() {
        // What a frame may name: 65,535 rectangles, 8 bytes each. Put together without a
        // ceiling they took seconds in an optimised build, and each tile then walks them.
        let rectangles = apart(65_535, 2048);
        let started = std::time::Instant::now();
        assert!(clipping_rectangles(&rectangles, &whole(2048), 2048, 2048).is_none());
        // Refused within the ceiling's work (some 1,400 rectangles added), not after all of it.
        assert!(started.elapsed() < std::time::Duration::from_secs(5), "{:?}", started.elapsed());
    }

    #[test]
    fn real_regions_are_built_as_before() {
        // A thousand separate rectangles (far more than a changed screen has) are within it.
        let region = clipping_rectangles(&apart(1_000, 2048), &whole(2048), 2048, 2048).expect("a busy region");
        assert_eq!(region.rectangles.len(), 1_000);
        // One row of the screen each, a thousand rows.
        let rows: Vec<RfxRectangle> = (0..1000).map(|y| RfxRectangle { x: 0, y, width: 2048, height: 1 }).collect();
        let region = clipping_rectangles(&rows, &whole(2048), 2048, 2048).expect("a screen in rows");
        assert_eq!(region.extents, InclusiveRectangle { left: 0, top: 0, right: 2047, bottom: 999 });
        // The same rectangle named again and again is one rectangle, however often.
        let same = vec![RfxRectangle { x: 8, y: 8, width: 64, height: 64 }; 65_535];
        let region = clipping_rectangles(&same, &whole(2048), 2048, 2048).expect("one rectangle, repeated");
        assert_eq!(region.rectangles, vec![InclusiveRectangle { left: 8, top: 8, right: 71, bottom: 71 }]);
        // And none at all is an empty region, as it was.
        assert_eq!(clipping_rectangles(&[], &whole(2048), 2048, 2048), Some(Region::new()));
    }
}
