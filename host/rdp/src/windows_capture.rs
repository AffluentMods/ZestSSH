//! Windows: the screen through DXGI Desktop Duplication, in the session of the person whose screen it is
//! (a service in session 0 sees no desktop: version B's per-session helper runs this). Each picture is
//! copied to a texture the CPU can read, with the parts Windows says changed.
//!
//! Windows takes the screen away from every program on the person's desktop while another desktop is shown
//! (a UAC prompt's or the lock screen's secure desktop, another desktop of the person's own) and when the
//! display's mode changes: the duplication is lost. That is not the end of the screen: the source says
//! "nothing changed" while it is away, makes the whole capture again when it can (the device too, as
//! Microsoft's own sample does: a duplication made on the old device is refused), and then sends the whole
//! screen once more. Windows says "access lost" for this, and at a desktop switch sometimes "invalid call"
//! instead (seen on the test VM, one run in two, and again in the first moment after the screen is back):
//! both are a screen taken away. A capture that is refused again and again with no picture in between
//! does end ([GIVE_UP]). What is on the other desktop is never captured (the helper is not on it).
//!
//! Not run on the computer this was written on: it would capture that person's own screen. It is built
//! and its pure part (the changed parts, cut to the screen) is tested; it is first run on a test VM.

use std::time::Duration;

use anyhow::{anyhow, Context, Result};
use windows::core::Interface;
use windows::Win32::Foundation::{E_ACCESSDENIED, E_FAIL, HMODULE, RECT};
use windows::Win32::Graphics::Direct3D::D3D_DRIVER_TYPE_HARDWARE;
use windows::Win32::Graphics::Direct3D11::{
    D3D11CreateDevice, ID3D11Device, ID3D11DeviceContext, ID3D11Texture2D, D3D11_CPU_ACCESS_READ,
    D3D11_CREATE_DEVICE_BGRA_SUPPORT, D3D11_MAPPED_SUBRESOURCE, D3D11_MAP_READ, D3D11_SDK_VERSION,
    D3D11_TEXTURE2D_DESC, D3D11_USAGE_STAGING,
};
use windows::Win32::Graphics::Dxgi::Common::{DXGI_FORMAT_B8G8R8A8_UNORM, DXGI_SAMPLE_DESC};
use windows::Win32::Graphics::Dxgi::{
    IDXGIAdapter, IDXGIDevice, IDXGIOutput, IDXGIOutput1, IDXGIOutputDuplication, IDXGIResource,
    DXGI_ERROR_ACCESS_LOST, DXGI_ERROR_INVALID_CALL, DXGI_ERROR_NOT_CURRENTLY_AVAILABLE, DXGI_ERROR_SESSION_DISCONNECTED,
    DXGI_ERROR_UNSUPPORTED, DXGI_ERROR_WAIT_TIMEOUT, DXGI_OUTDUPL_FRAME_INFO,
};

use windows::Win32::System::StationsAndDesktops::{CloseDesktop, OpenInputDesktop, DESKTOP_CONTROL_FLAGS, DESKTOP_READOBJECTS};

use crate::frames::{Frame, FrameSource, Rect};

/// The changed parts Windows gave, as [Rect]s on a screen [width] by [height]: cut to it, the empty ones
/// left out.
pub fn changed_parts(rects: &[RECT], width: u16, height: u16) -> Vec<Rect> {
    let mut out = Vec::new();
    for r in rects {
        let left = r.left.clamp(0, i32::from(width));
        let top = r.top.clamp(0, i32::from(height));
        let right = r.right.clamp(left, i32::from(width));
        let bottom = r.bottom.clamp(top, i32::from(height));
        if right > left && bottom > top {
            out.push(Rect { x: left as u16, y: top as u16, width: (right - left) as u16, height: (bottom - top) as u16 });
        }
    }
    out
}

/// What the capture does with Windows' answer to "the next picture".
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Answer {
    /// A picture came.
    Picture,
    /// Nothing changed in the time waited.
    Nothing,
    /// The screen was taken away (another desktop is shown, or the display's mode changed): wait, and
    /// make the capture again. Windows' "access lost", and its "invalid call", which it gives for the
    /// same at a desktop switch.
    Lost,
    /// Anything else: the capture cannot go on.
    Failed,
}

/// [code] (an HRESULT, 0 for success) as an [Answer].
pub fn answer(code: i32) -> Answer {
    match code {
        0 => Answer::Picture,
        c if c == DXGI_ERROR_WAIT_TIMEOUT.0 => Answer::Nothing,
        c if c == DXGI_ERROR_ACCESS_LOST.0 || c == DXGI_ERROR_INVALID_CALL.0 => Answer::Lost,
        _ => Answer::Failed,
    }
}

/// Whether the screen may yet come back after Windows refused to duplicate it with [code]: another
/// desktop is shown (access denied), the display is between two modes, the session is not at the console.
/// Any other refusal ends the capture.
pub fn may_come_back(code: i32) -> bool {
    [E_ACCESSDENIED.0, DXGI_ERROR_UNSUPPORTED.0, DXGI_ERROR_SESSION_DISCONNECTED.0, DXGI_ERROR_NOT_CURRENTLY_AVAILABLE.0, DXGI_ERROR_ACCESS_LOST.0]
        .contains(&code)
}

/// How long the capture waits between two looks for a screen that is away. Making the capture again
/// makes a graphics device; a computer can stay locked for hours, so it is neither done often nor before
/// a cheap look has said the desktop is there ([input_desktop_opens]).
pub const AWAY_LOOK: Duration = Duration::from_millis(250);

/// Whether the desktop that takes input now can be opened by this process: not while Windows shows its
/// own secure desktop (a UAC prompt, the lock screen), which no program of the person's may open. A cheap
/// question (no graphics device is made for it), asked before the capture is made again.
pub fn input_desktop_opens() -> bool {
    // SAFETY: no pointers go in; the handle that comes back is closed at once.
    unsafe {
        match OpenInputDesktop(DESKTOP_CONTROL_FLAGS(0), false, DESKTOP_READOBJECTS) {
            Ok(desktop) => {
                let _ = CloseDesktop(desktop);
                true
            }
            Err(_) => false,
        }
    }
}

/// How many times in a row the capture may be refused, each after it was made again, with no picture in
/// between, before it ends: a screen that is away does not count (the capture cannot be made then, and is
/// waited for without end); this is a capture that is made and refused at once, over and over (at least ten
/// seconds of it).
pub const GIVE_UP: u32 = 100;

/// What capturing needs, made new: at the start, and again each time the screen comes back.
struct Made {
    device: ID3D11Device,
    context: ID3D11DeviceContext,
    duplication: IDXGIOutputDuplication,
    staging: ID3D11Texture2D,
    width: u32,
    height: u32,
    /// The left and top of this screen on the desktop.
    origin: (i32, i32),
}

/// The primary output of the first adapter, duplicated on a device of its own.
fn make() -> windows::core::Result<Made> {
    // SAFETY: plain D3D11 and DXGI calls; every out pointer is a local Option.
    unsafe {
        let mut device: Option<ID3D11Device> = None;
        let mut context: Option<ID3D11DeviceContext> = None;
        D3D11CreateDevice(
            None,
            D3D_DRIVER_TYPE_HARDWARE,
            HMODULE::default(),
            D3D11_CREATE_DEVICE_BGRA_SUPPORT,
            None,
            D3D11_SDK_VERSION,
            Some(&mut device),
            None,
            Some(&mut context),
        )?;
        let device = device.ok_or(windows::core::Error::from(E_FAIL))?;
        let context = context.ok_or(windows::core::Error::from(E_FAIL))?;
        let dxgi: IDXGIDevice = device.cast()?;
        let adapter: IDXGIAdapter = dxgi.GetAdapter()?;
        let output: IDXGIOutput = adapter.EnumOutputs(0)?;
        let place = output.GetDesc()?.DesktopCoordinates;
        let output1: IDXGIOutput1 = output.cast()?;
        let duplication = output1.DuplicateOutput(&device)?;
        let mode = duplication.GetDesc().ModeDesc;
        let desc = D3D11_TEXTURE2D_DESC {
            Width: mode.Width,
            Height: mode.Height,
            MipLevels: 1,
            ArraySize: 1,
            Format: DXGI_FORMAT_B8G8R8A8_UNORM,
            SampleDesc: DXGI_SAMPLE_DESC { Count: 1, Quality: 0 },
            Usage: D3D11_USAGE_STAGING,
            BindFlags: 0,
            CPUAccessFlags: D3D11_CPU_ACCESS_READ.0 as u32,
            MiscFlags: 0,
        };
        let mut staging: Option<ID3D11Texture2D> = None;
        device.CreateTexture2D(&desc, None, Some(&mut staging))?;
        let staging = staging.ok_or(windows::core::Error::from(E_FAIL))?;
        Ok(Made { device, context, duplication, staging, width: mode.Width, height: mode.Height, origin: (place.left, place.top) })
    }
}

/// The primary screen, duplicated.
pub struct DxgiSource {
    device: ID3D11Device,
    context: ID3D11DeviceContext,
    /// None while the screen is taken away.
    duplication: Option<IDXGIOutputDuplication>,
    staging: ID3D11Texture2D,
    width: u16,
    height: u16,
    first: bool,
    /// The left and top of the captured screen on the desktop, as it was when the capture was first made.
    origin: (i32, i32),
    /// The screen was taken away and no picture has come since.
    away: bool,
    /// Refusals in a row since the last picture ([GIVE_UP]).
    refused: u32,
    /// While away: how often the desktop was looked for, and how often the capture was made again.
    looked: u32,
    made_again: u32,
    /// Told when the screen is taken away and when it is back (the helper's log).
    pub said: fn(&str),
}

// SAFETY: the D3D11 objects are used from the capture thread alone (FrameDisplay moves the source there).
unsafe impl Send for DxgiSource {}

impl DxgiSource {
    /// The primary output of the first adapter.
    pub fn primary() -> Result<Self> {
        let made = make().context("the screen could not be captured (D3D11, DXGI)")?;
        let (width, height) = (u16::try_from(made.width)?, u16::try_from(made.height)?);
        Ok(Self {
            device: made.device,
            context: made.context,
            duplication: Some(made.duplication),
            staging: made.staging,
            width,
            height,
            first: true,
            origin: made.origin,
            away: false,
            refused: 0,
            looked: 0,
            made_again: 0,
            said: |_| {},
        })
    }

    /// Where the captured screen lies on the desktop: its left and top. The pointer is put on the primary
    /// screen (windows_input.rs: SendInput's absolute places are across it), which is the one at 0, 0; the
    /// capture takes the first output of the default adapter, which Windows gives as the one the primary
    /// screen is on. The helper says this place as it starts, so that a computer where the two are not the
    /// same screen shows it in the log (the pointer would then land on another screen than the one sent).
    pub fn origin(&self) -> (i32, i32) {
        self.origin
    }

    /// Makes the capture again after it was lost. Ok(false) while Windows does not give it (another
    /// desktop is still shown); an error where the screen came back another size, or cannot come back.
    fn regain(&mut self) -> Result<bool> {
        self.looked += 1;
        if !input_desktop_opens() {
            return Ok(false);
        }
        self.made_again += 1;
        let made = match make() {
            Ok(made) => made,
            Err(e) if may_come_back(e.code().0) => return Ok(false),
            Err(e) => return Err(e).context("making the capture again, after the screen was taken away"),
        };
        if (made.width, made.height) != (u32::from(self.width), u32::from(self.height)) {
            return Err(anyhow!("the screen changed size ({} by {} to {} by {})", self.width, self.height, made.width, made.height));
        }
        self.device = made.device;
        self.context = made.context;
        self.staging = made.staging;
        self.duplication = Some(made.duplication);
        // The whole screen once more: what changed while it was away is not known.
        self.first = true;
        Ok(true)
    }

    /// The parts Windows says changed in the frame held now.
    fn dirty(&self, info: &DXGI_OUTDUPL_FRAME_INFO) -> Vec<Rect> {
        if self.first || info.TotalMetadataBufferSize == 0 {
            return vec![Rect { x: 0, y: 0, width: self.width, height: self.height }];
        }
        let mut rects = vec![RECT::default(); (info.TotalMetadataBufferSize as usize) / core::mem::size_of::<RECT>() + 1];
        let mut needed = 0u32;
        let Some(duplication) = &self.duplication else {
            return vec![Rect { x: 0, y: 0, width: self.width, height: self.height }];
        };
        // SAFETY: the buffer is rects' own, its size in bytes given.
        let ok = unsafe {
            duplication.GetFrameDirtyRects(
                (rects.len() * core::mem::size_of::<RECT>()) as u32,
                rects.as_mut_ptr(),
                &mut needed,
            )
        };
        if ok.is_err() {
            return vec![Rect { x: 0, y: 0, width: self.width, height: self.height }];
        }
        rects.truncate(needed as usize / core::mem::size_of::<RECT>());
        changed_parts(&rects, self.width, self.height)
    }
}

impl FrameSource for DxgiSource {
    fn size(&self) -> (u16, u16) {
        (self.width, self.height)
    }

    fn next(&mut self, wait: Duration) -> Result<Option<Frame>> {
        // The screen was taken away: nothing to send until it can be duplicated again.
        if self.duplication.is_none() && !self.regain()? {
            std::thread::sleep(AWAY_LOOK.max(wait));
            return Ok(None);
        }
        let Some(duplication) = self.duplication.clone() else {
            return Ok(None);
        };
        let mut info = DXGI_OUTDUPL_FRAME_INFO::default();
        let mut resource: Option<IDXGIResource> = None;
        // SAFETY: out pointers are locals; the frame is released below whatever happens.
        let acquired =
            unsafe { duplication.AcquireNextFrame(wait.as_millis().min(u128::from(u32::MAX)) as u32, &mut info, &mut resource) };
        match (answer(acquired.as_ref().map_or_else(|e| e.code().0, |()| 0)), acquired) {
            (Answer::Picture, _) => {}
            (Answer::Nothing, _) => return Ok(None),
            (Answer::Lost, lost) => {
                self.duplication = None;
                if !self.away {
                    (self.said)("the screen was taken away (another desktop, or the display changed): waiting for it");
                }
                self.away = true;
                self.refused += 1;
                if self.refused > GIVE_UP {
                    let why = lost.err().map(|e| format!("{e}")).unwrap_or_default();
                    return Err(anyhow!("the screen does not come back: the capture was refused {} times in a row ({why})", self.refused));
                }
                // (Not at once again, where it was just made and refused.)
                if self.refused > 1 {
                    std::thread::sleep(wait);
                }
                return Ok(None);
            }
            (Answer::Failed, Err(e)) => return Err(e).context("AcquireNextFrame"),
            (Answer::Failed, Ok(())) => return Ok(None),
        }
        let result = (|| -> Result<Option<Frame>> {
            // Only the pointer moved: no new picture.
            if info.LastPresentTime == 0 && !self.first {
                return Ok(None);
            }
            let texture: ID3D11Texture2D = resource.as_ref().ok_or_else(|| anyhow!("no desktop texture"))?.cast()?;
            let changed = self.dirty(&info);
            let mut mapped = D3D11_MAPPED_SUBRESOURCE::default();
            // SAFETY: the staging texture is ours, the size of the screen, readable by the CPU; it is
            // unmapped before this returns.
            unsafe {
                self.context.CopyResource(&self.staging, &texture);
                self.context.Map(&self.staging, 0, D3D11_MAP_READ, 0, Some(&mut mapped))?;
                let stride = mapped.RowPitch as usize;
                let len = stride * usize::from(self.height);
                let bgra = std::slice::from_raw_parts(mapped.pData as *const u8, len).to_vec();
                self.context.Unmap(&self.staging, 0);
                self.first = false;
                self.refused = 0;
                if std::mem::take(&mut self.away) {
                    // (How it was waited for: looks at the desktop, of which the capture was made again.)
                    let (looked, made) = (std::mem::take(&mut self.looked), std::mem::take(&mut self.made_again));
                    (self.said)(&format!("the screen is back (looked for {looked} times, the capture made again {made} times)"));
                }
                Ok(Some(Frame { width: self.width, height: self.height, stride, bgra, changed }))
            }
        })();
        // SAFETY: a frame acquired above.
        unsafe {
            let _ = duplication.ReleaseFrame();
        }
        let _ = &self.device;
        result
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_desktop_this_test_runs_on_can_be_opened() {
        // (The cheap look itself: a test runs on a desktop its own account may open. That Windows' secure
        // desktop cannot be opened is seen on the test VM, where the helper's log counts the looks.)
        assert!(input_desktop_opens());
        assert!(AWAY_LOOK >= Duration::from_millis(100));
    }

    #[test]
    fn a_lost_screen_is_waited_for_and_only_another_failure_ends_the_capture() {
        use windows::Win32::Foundation::E_FAIL;
        use windows::Win32::Graphics::Dxgi::DXGI_ERROR_DEVICE_REMOVED;
        assert_eq!(answer(0), Answer::Picture);
        assert_eq!(answer(DXGI_ERROR_WAIT_TIMEOUT.0), Answer::Nothing);
        // A desktop switch (a UAC prompt, the lock screen) or a mode change: "access lost", and the
        // "invalid call" Windows gives for the same (the test VM, at the switch and just after it).
        assert_eq!(answer(DXGI_ERROR_ACCESS_LOST.0), Answer::Lost);
        assert_eq!(answer(DXGI_ERROR_INVALID_CALL.0), Answer::Lost);
        for other in [DXGI_ERROR_DEVICE_REMOVED.0, E_ACCESSDENIED.0, E_FAIL.0, 1, -1] {
            assert_eq!(answer(other), Answer::Failed, "{other:#x}");
        }
        // Making the duplication again: refused while another desktop is shown, the display is between
        // modes or the session is away, which pass; a device that is gone does not come back.
        for passes in [E_ACCESSDENIED.0, DXGI_ERROR_UNSUPPORTED.0, DXGI_ERROR_SESSION_DISCONNECTED.0, DXGI_ERROR_NOT_CURRENTLY_AVAILABLE.0] {
            assert!(may_come_back(passes), "{passes:#x}");
        }
        for ends in [DXGI_ERROR_DEVICE_REMOVED.0, DXGI_ERROR_INVALID_CALL.0, E_FAIL.0, 0, 1] {
            assert!(!may_come_back(ends), "{ends:#x}");
        }
    }

    #[test]
    fn the_changed_parts_are_cut_to_the_screen_and_empty_ones_left_out() {
        let rects = [
            RECT { left: 10, top: 20, right: 110, bottom: 70 },
            RECT { left: -50, top: -50, right: 30, bottom: 30 },
            RECT { left: 1900, top: 1000, right: 5000, bottom: 5000 },
            RECT { left: 40, top: 40, right: 40, bottom: 90 },
            RECT { left: 300, top: 300, right: 200, bottom: 200 },
        ];
        assert_eq!(
            changed_parts(&rects, 1920, 1080),
            [
                Rect { x: 10, y: 20, width: 100, height: 50 },
                Rect { x: 0, y: 0, width: 30, height: 30 },
                Rect { x: 1900, y: 1000, width: 20, height: 80 },
            ]
        );
    }
}
