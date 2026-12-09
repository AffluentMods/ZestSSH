// Windows Server 2012 logs on to a black screen unless the client's Confirm Active
// General capability set advertises LONG_CREDENTIALS_SUPPORTED (vendor/ironrdp-connector/
// NOTICE-ZESTSSH; upstream IronRDP be86727bce).
#![cfg(feature = "rdp")]

use std::borrow::Cow;

use ironrdp_connector::connection_activation::ConnectionActivationSequence;
use ironrdp_connector::{Config, Credentials, DesktopSize, Sequence as _};
use ironrdp_pdu::gcc::{ConnectionType, KeyboardType};
use ironrdp_pdu::mcs::{McsMessage, SendDataIndication};
use ironrdp_pdu::rdp::capability_sets::{
    CapabilitySet, DemandActive, GeneralExtraFlags, MajorPlatformType, RailSupportLevel,
    ServerDemandActive,
};
use ironrdp_pdu::rdp::client_info::{PerformanceFlags, TimezoneInfo};
use ironrdp_pdu::rdp::headers::{ShareControlHeader, ShareControlPdu};
use ironrdp_pdu::x224::X224;
use ironrdp_pdu::{WriteBuf, decode, encode_vec};

const USER_CHANNEL_ID: u16 = 1002;
const IO_CHANNEL_ID: u16 = 1003;

fn config() -> Config {
    Config {
        desktop_size: DesktopSize { width: 1024, height: 768 },
        monitor_layout: None,
        desktop_scale_factor: 0,
        desktop_physical_size: None,
        desktop_orientation: None,
        device_scale_factor: None,
        monitor_extended_layout: None,
        relative_mouse_input: false,
        enable_tls: true,
        enable_credssp: true,
        enable_standard_rdp_security: false,
        credentials: Credentials::UsernamePassword { username: "alex".into(), password: "pw".into() },
        domain: None,
        client_build: 0,
        client_name: "zestssh".to_owned(),
        keyboard_type: KeyboardType::IBM_ENHANCED,
        keyboard_subtype: 0,
        keyboard_functional_keys_count: 12,
        keyboard_layout: 0x0409,
        connection_type: ConnectionType::Lan,
        ime_file_name: String::new(),
        bitmap: None,
        dig_product_id: String::new(),
        client_dir: r"C:\Windows\System32\mstscax.dll".to_owned(),
        alternate_shell: String::new(),
        work_dir: String::new(),
        remote_application_mode: false,
        rail_support_level: RailSupportLevel::empty(),
        platform: MajorPlatformType::WINDOWS,
        hardware_id: None,
        request_data: None,
        autologon: true,
        enable_audio_playback: false,
        enable_audio_capture: false,
        performance_flags: PerformanceFlags::default(),
        license_cache: None,
        timezone_info: TimezoneInfo::default(),
        compression_type: None,
        enable_server_pointer: true,
        pointer_software_rendering: false,
        multitransport_flags: None,
        support_dyn_vc_gfx_protocol: false,
    }
}

#[test]
fn confirm_active_advertises_long_credentials_supported() {
    let mut activation = ConnectionActivationSequence::new(config(), IO_CHANNEL_ID, USER_CHANNEL_ID);

    let demand_active = ShareControlHeader {
        share_id: 0x0001_03EA,
        pdu_source: IO_CHANNEL_ID,
        share_control_pdu: ShareControlPdu::ServerDemandActive(ServerDemandActive {
            pdu: DemandActive {
                source_descriptor: "RDP".to_owned(),
                capability_sets: Vec::new(),
            },
        }),
    };
    let indication = McsMessage::SendDataIndication(SendDataIndication {
        initiator_id: USER_CHANNEL_ID,
        channel_id: IO_CHANNEL_ID,
        user_data: Cow::Owned(encode_vec(&demand_active).unwrap()),
    });
    let input = encode_vec(&X224(indication)).unwrap();

    let mut output = WriteBuf::new();
    let written = activation
        .step(&input, None, &mut output)
        .expect("DemandActive produces ConfirmActive");
    assert!(written.size().is_some());

    let X224(McsMessage::SendDataRequest(sent)) = decode(output.filled()).unwrap() else {
        panic!("expected SendDataRequest containing ClientConfirmActive");
    };
    let header: ShareControlHeader = decode(&sent.user_data).unwrap();
    let ShareControlPdu::ClientConfirmActive(confirm) = header.share_control_pdu else {
        panic!("expected ClientConfirmActive, got {:?}", header.share_control_pdu);
    };

    let general = confirm
        .pdu
        .capability_sets
        .iter()
        .find_map(|cap| match cap {
            CapabilitySet::General(g) => Some(g),
            _ => None,
        })
        .expect("General capability set present");

    assert!(
        general.extra_flags.contains(GeneralExtraFlags::LONG_CREDENTIALS_SUPPORTED),
        "expected LONG_CREDENTIALS_SUPPORTED in General extra_flags: {:?}",
        general.extra_flags
    );
    assert!(general.extra_flags.contains(GeneralExtraFlags::FASTPATH_OUTPUT_SUPPORTED));
    assert!(general.extra_flags.contains(GeneralExtraFlags::NO_BITMAP_COMPRESSION_HDR));
}
