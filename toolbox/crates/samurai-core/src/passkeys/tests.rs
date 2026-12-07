use super::*;
use crate::health::system::fake::Fake;

fn s(a: &[&str]) -> Vec<String> {
    a.iter().map(|x| (*x).to_string()).collect()
}

fn laptop() -> Fake {
    Fake::default()
        .path("/dev/tpmrm0")
        .file("/sys/class/tpm/tpm0/tpm_version_major", "2\n")
        .path(DAEMON)
        .cmd(
            "systemctl is-active samurai-passkeys@genor.service",
            0,
            "active\n",
        )
        .dir("/sys/class/hidraw", &["hidraw0", "hidraw1"])
        .cmd(
            "udevadm info --query=property /dev/hidraw0",
            0,
            "ID_SECURITY_TOKEN=1\n",
        )
        .cmd(
            "udevadm info --query=property /dev/hidraw1",
            0,
            "ID_INPUT=1\n",
        )
        .file(
            "/sys/class/hidraw/hidraw0/device/uevent",
            "HID_ID=0003:00001209:0000F1D0\nHID_NAME=linux-passkey FIDO2\n",
        )
        .dir("/sys/class/bluetooth", &["hci0"])
        .cmd(
            "lsusb",
            0,
            "Bus 001 Device 002: ID 8087:0a2b Intel Corp. Bluetooth\n",
        )
        .path("/usr/bin/keepassxc")
}

#[test]
fn probe_reads_the_machine() {
    let r = probe(&laptop(), "genor");
    assert!(r.tpm2 && r.installed && r.active && r.bluetooth);
    // our own virtual key is the TPM passkey (`active`), not a plugged-in security key
    assert!(r.security_keys.is_empty(), "{:?}", r.security_keys);
    assert!(!r.fingerprint_reader && !r.fprintd && !r.pam_u2f);
    assert_eq!(r.password_managers, vec!["KeePassXC"]);
    let t = render(&r);
    assert!(t.contains("on for genor"), "{t}");
    assert!(t.contains("none plugged in"), "{t}"); // our own virtual key is not a security key
    let j = render_json(&r);
    assert!(j.starts_with("{\"tpm2\":true,\"installed\":true,\"user\":\"genor\""));
    assert!(j.contains("\"security_keys\":[]"), "{j}");
}

#[test]
fn tpm1_or_none_is_not_enough() {
    let sys = Fake::default()
        .path("/dev/tpmrm0")
        .file("/sys/class/tpm/tpm0/tpm_version_major", "1\n");
    let r = probe(&sys, "genor");
    assert!(!r.tpm2);
    assert!(render(&r).contains("not possible: no TPM 2.0"));
    assert!(plan(&Cmd::Setup(Opts::default()), &r)
        .unwrap_err()
        .contains("no TPM 2.0"));
}

#[test]
fn setup_installs_then_enables_for_the_user() {
    let r = Report {
        tpm2: true,
        installed: false,
        user: "genor".into(),
        ..Default::default()
    };
    assert_eq!(
        plan(&Cmd::Setup(Opts::default()), &r).unwrap(),
        vec![
            s(&[
                "pacman",
                "-S",
                "--needed",
                "--noconfirm",
                "samurai-passkeys"
            ]),
            s(&[
                "systemctl",
                "enable",
                "--now",
                "samurai-passkeys@genor.service"
            ])
        ]
    );
    let r = Report {
        installed: true,
        ..r
    };
    assert_eq!(plan(&Cmd::Setup(Opts::default()), &r).unwrap().len(), 1);
    assert_eq!(
        plan(&Cmd::Reset(Opts::default()), &r).unwrap()[1],
        s(&["rm", "-rf", "--", "/var/lib/samurai-passkeys/genor"])
    );
}

#[test]
fn args() {
    assert_eq!(
        parse_args(&s(&["status", "--json"])),
        Ok(Cmd::Status { json: true })
    );
    assert_eq!(
        parse_args(&s(&["setup", "--user", "genor", "--yes"])),
        Ok(Cmd::Setup(Opts {
            user: Some("genor".into()),
            yes: true,
            dry_run: false
        }))
    );
    assert!(parse_args(&s(&["setup", "--user", "../x"])).is_err());
    assert!(parse_args(&s(&["setup", "--user", "a b"])).is_err());
    assert!(parse_args(&s(&["nope"])).is_err());
    assert_eq!(parse_args(&s(&[])), Ok(Cmd::Help));
}

#[test]
fn a_real_key_is_listed_beside_the_virtual_one() {
    let sys = laptop()
        .dir("/sys/class/hidraw", &["hidraw0", "hidraw2"])
        .cmd(
            "udevadm info --query=property /dev/hidraw2",
            0,
            "ID_SECURITY_TOKEN=1\n",
        )
        .file(
            "/sys/class/hidraw/hidraw2/device/uevent",
            "HID_NAME=Yubico YubiKey OTP+FIDO+CCID\n",
        );
    let r = probe(&sys, "genor");
    assert_eq!(r.security_keys, vec!["Yubico YubiKey OTP+FIDO+CCID"]);
    assert!(render_json(&r).contains("\"security_keys\":[\"Yubico YubiKey OTP+FIDO+CCID\"]"));
    assert!(render(&r).contains("Yubico YubiKey"));
}
