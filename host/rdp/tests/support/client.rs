//! A viewer without a window, for the spike's tests: IronRDP's own client (its connector, the same family
//! of code ZestSSH's RDP screens use) through the connection sequence, under TLS, holding the server's
//! certificate to a fingerprint; then what the server sends is counted, and a pointer move is sent.
//! Used by tests/a_client_sees_the_screen.rs (in this process) and examples/probe_client.rs (against a
//! server on a test VM).
#![allow(dead_code)]

use std::sync::{Arc, Mutex};
use std::time::Duration;

use anyhow::{anyhow, bail, Context, Result};
use ironrdp_connector::sspi::generator::NetworkRequest;
use ironrdp_connector::{ClientConnector, Config, ConnectionResult, ConnectorResult, Credentials, DesktopSize};
use ironrdp_core::{decode_cursor, encode_vec, ReadCursor};
use ironrdp_pdu::fast_path::{FastPathHeader, FastPathUpdate, FastPathUpdatePdu, Fragmentation, UpdateCode};
use ironrdp_pdu::input::fast_path::{FastPathInput, FastPathInputEvent};
use ironrdp_pdu::input::mouse::PointerFlags;
use ironrdp_pdu::input::MousePdu;
use ironrdp_pdu::surface_commands::SurfaceCommand;
use ironrdp_pdu::Action;
use ironrdp_tokio::{FramedWrite as _, TokioFramed};
use rustls::client::danger::{HandshakeSignatureValid, ServerCertVerified, ServerCertVerifier};
use rustls::crypto::CryptoProvider;
use rustls::pki_types::{CertificateDer, ServerName, UnixTime};
use rustls::{DigitallySignedStruct, SignatureScheme};
use tokio::io::{AsyncRead, AsyncWrite};
use tokio_rustls::client::TlsStream;
use zestssh_host_rdp::tls::fingerprint;

/// Takes the server's certificate only where its fingerprint is the one wanted (any, where none is), and
/// keeps the fingerprint it saw.
#[derive(Debug)]
struct HeldToFingerprint {
    want: Option<String>,
    seen: Mutex<Option<String>>,
    provider: Arc<CryptoProvider>,
}

impl ServerCertVerifier for HeldToFingerprint {
    fn verify_server_cert(
        &self,
        end_entity: &CertificateDer<'_>,
        _intermediates: &[CertificateDer<'_>],
        _server_name: &ServerName<'_>,
        _ocsp_response: &[u8],
        _now: UnixTime,
    ) -> Result<ServerCertVerified, rustls::Error> {
        let got = fingerprint(end_entity.as_ref());
        *self.seen.lock().unwrap() = Some(got.clone());
        match &self.want {
            Some(want) if *want != got => {
                Err(rustls::Error::General("not the server's certificate: its fingerprint is another".into()))
            }
            _ => Ok(ServerCertVerified::assertion()),
        }
    }

    fn verify_tls12_signature(
        &self,
        message: &[u8],
        cert: &CertificateDer<'_>,
        dss: &DigitallySignedStruct,
    ) -> Result<HandshakeSignatureValid, rustls::Error> {
        rustls::crypto::verify_tls12_signature(message, cert, dss, &self.provider.signature_verification_algorithms)
    }

    fn verify_tls13_signature(
        &self,
        message: &[u8],
        cert: &CertificateDer<'_>,
        dss: &DigitallySignedStruct,
    ) -> Result<HandshakeSignatureValid, rustls::Error> {
        rustls::crypto::verify_tls13_signature(message, cert, dss, &self.provider.signature_verification_algorithms)
    }

    fn supported_verify_schemes(&self) -> Vec<SignatureScheme> {
        self.provider.signature_verification_algorithms.supported_schemes()
    }
}

/// No network of the client's own (CredSSP's, which this viewer does not use).
struct NoNetwork;

impl ironrdp_async::NetworkClient for NoNetwork {
    async fn send(&mut self, _: &NetworkRequest) -> ConnectorResult<Vec<u8>> {
        Err(ironrdp_connector::general_err!("this viewer asks nothing of the network"))
    }
}

fn config(size: (u16, u16), secret: &str) -> Config {
    Config {
        desktop_size: DesktopSize { width: size.0, height: size.1 },
        desktop_scale_factor: 0,
        enable_tls: true,
        enable_credssp: false,
        credentials: Credentials::UsernamePassword {
            username: zestssh_host_rdp::credential::VIEWER.to_owned(),
            password: secret.to_owned(),
        },
        domain: None,
        client_build: 0,
        client_name: "zestssh-probe".to_owned(),
        keyboard_type: ironrdp_pdu::gcc::KeyboardType::IbmEnhanced,
        keyboard_subtype: 0,
        keyboard_functional_keys_count: 12,
        keyboard_layout: 0,
        ime_file_name: String::new(),
        bitmap: None,
        dig_product_id: String::new(),
        client_dir: String::new(),
        alternate_shell: String::new(),
        work_dir: String::new(),
        platform: ironrdp_pdu::rdp::capability_sets::MajorPlatformType::WINDOWS,
        hardware_id: None,
        request_data: None,
        autologon: false,
        enable_audio_playback: false,
        performance_flags: ironrdp_pdu::rdp::client_info::PerformanceFlags::default(),
        license_cache: None,
        timezone_info: ironrdp_pdu::rdp::client_info::TimezoneInfo::default(),
        enable_server_pointer: false,
        pointer_software_rendering: false,
        compression_type: None,
        multitransport_flags: None,
    }
}

/// A viewer connected: its stream, what the connection settled, and the fingerprint of the certificate the
/// server showed.
pub struct Connected<S> {
    pub framed: TokioFramed<TlsStream<S>>,
    pub result: ConnectionResult,
    pub fingerprint: String,
}

/// Connects over [stream] as a viewer asking for a screen of [size], taking only a certificate whose
/// fingerprint is [held_to] (any, where None), and giving [secret] once TLS is up.
pub async fn connect<S>(stream: S, size: (u16, u16), held_to: Option<&str>, secret: &str) -> Result<Connected<S>>
where
    S: AsyncRead + AsyncWrite + Unpin + Send + Sync + 'static,
{
    let mut framed = TokioFramed::new(stream);
    let mut connector = ClientConnector::new(config(size, secret), "127.0.0.1:0".parse()?);
    let should_upgrade =
        ironrdp_async::connect_begin(&mut framed, &mut connector).await.map_err(|e| anyhow!("before TLS: {e:?}"))?;
    let stream = framed.into_inner_no_leftover();

    let provider = Arc::new(rustls::crypto::aws_lc_rs::default_provider());
    let verifier =
        Arc::new(HeldToFingerprint { want: held_to.map(str::to_owned), seen: Mutex::new(None), provider: provider.clone() });
    let tls = rustls::ClientConfig::builder_with_provider(provider)
        .with_safe_default_protocol_versions()?
        .dangerous()
        .with_custom_certificate_verifier(verifier.clone())
        .with_no_client_auth();
    let stream = tokio_rustls::TlsConnector::from(Arc::new(tls))
        .connect(ServerName::try_from("zestssh-host")?, stream)
        .await
        .context("TLS")?;
    let fingerprint = verifier.seen.lock().unwrap().clone().unwrap_or_default();

    let upgraded = ironrdp_async::mark_as_upgraded(should_upgrade, &mut connector);
    let mut framed = TokioFramed::new(stream);
    let result = ironrdp_async::connect_finalize(
        upgraded,
        connector,
        &mut framed,
        &mut NoNetwork,
        ironrdp_connector::ServerName::new("zestssh-host"),
        Vec::new(),
        None,
    )
    .await
    .map_err(|e| anyhow!("after TLS: {e:?}"))?;
    Ok(Connected { framed, result, fingerprint })
}

/// A part of the screen a viewer was sent.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Picture {
    pub left: u16,
    pub top: u16,
    pub width: u16,
    pub height: u16,
    pub bits_per_pixel: u16,
    /// The codec of a surface command's picture (0: none, its pixels as they are); None for a bitmap
    /// update's.
    pub codec: Option<u8>,
    /// Its bytes as sent.
    pub data: Vec<u8>,
}

/// What a viewer was sent.
#[derive(Debug, Default)]
pub struct Seen {
    pub pictures: Vec<Picture>,
    /// Updates of other kinds (pointers, palettes, ...), by their name.
    pub others: Vec<String>,
}

/// Reads what the server sends until [want] pictures have come, or for [within] at most.
pub async fn read_pictures<S>(framed: &mut TokioFramed<TlsStream<S>>, want: usize, within: Duration) -> Result<Seen>
where
    S: AsyncRead + AsyncWrite + Unpin + Send + Sync,
{
    let mut seen = Seen::default();
    let mut pending: Vec<u8> = Vec::new();
    let end = tokio::time::Instant::now() + within;
    while seen.pictures.len() < want {
        let Ok(read) = tokio::time::timeout_at(end, framed.read_pdu()).await else {
            break;
        };
        let (action, frame) = read.context("reading from the server")?;
        if action != Action::FastPath {
            continue;
        }
        let mut cursor = ReadCursor::new(&frame);
        let _header: FastPathHeader = decode_cursor(&mut cursor).map_err(|e| anyhow!("{e:?}"))?;
        while !cursor.is_empty() {
            let update: FastPathUpdatePdu<'_> = decode_cursor(&mut cursor).map_err(|e| anyhow!("{e:?}"))?;
            // An update too large for one packet comes in pieces.
            let whole: Vec<u8> = match update.fragmentation {
                Fragmentation::Single => update.data.to_vec(),
                Fragmentation::First => {
                    pending = update.data.to_vec();
                    continue;
                }
                Fragmentation::Next => {
                    pending.extend_from_slice(update.data);
                    continue;
                }
                Fragmentation::Last => {
                    pending.extend_from_slice(update.data);
                    std::mem::take(&mut pending)
                }
            };
            if !matches!(update.update_code, UpdateCode::Bitmap | UpdateCode::SurfaceCommands) {
                seen.others.push(format!("{:?}", update.update_code));
                continue;
            }
            match FastPathUpdate::decode_with_code(&whole, update.update_code).map_err(|e| anyhow!("{e:?}"))? {
                FastPathUpdate::Bitmap(bitmap) => {
                    for r in bitmap.rectangles {
                        seen.pictures.push(Picture {
                            left: r.rectangle.left,
                            top: r.rectangle.top,
                            width: r.width,
                            height: r.height,
                            bits_per_pixel: r.bits_per_pixel,
                            codec: None,
                            data: r.bitmap_data.to_vec(),
                        });
                    }
                }
                FastPathUpdate::SurfaceCommands(commands) => {
                    for command in commands {
                        let (SurfaceCommand::SetSurfaceBits(bits) | SurfaceCommand::StreamSurfaceBits(bits)) = command else {
                            continue;
                        };
                        seen.pictures.push(Picture {
                            left: bits.destination.left,
                            top: bits.destination.top,
                            width: bits.extended_bitmap_data.width,
                            height: bits.extended_bitmap_data.height,
                            bits_per_pixel: u16::from(bits.extended_bitmap_data.bpp),
                            codec: Some(bits.extended_bitmap_data.codec_id),
                            data: bits.extended_bitmap_data.data.to_vec(),
                        });
                    }
                }
                _ => bail!("a picture that is not one"),
            }
        }
    }
    Ok(seen)
}

/// Sends the pointer to ([x], [y]).
pub async fn move_pointer<S>(framed: &mut TokioFramed<TlsStream<S>>, x: u16, y: u16) -> Result<()>
where
    S: AsyncRead + AsyncWrite + Unpin + Send + Sync,
{
    let input = FastPathInput::single(FastPathInputEvent::MouseEvent(MousePdu {
        flags: PointerFlags::MOVE,
        number_of_wheel_rotation_units: 0,
        x_position: x,
        y_position: y,
    }));
    let bytes = encode_vec(&input).map_err(|e| anyhow!("{e:?}"))?;
    framed.write_all(&bytes).await.context("sending the pointer")?;
    Ok(())
}
