use super::*;
use crate::health::system::fake::Fake;
use crate::security::{self, SecureBootCmd, State};

const ON: &str = "\u{6}\0\0\0\u{1}";
const OFF: &str = "\u{6}\0\0\0\0";
const LIMINE: &str = "timeout: 5\n\n/Samurai OS (linux)\n    protocol: linux\n    path: boot():/vmlinuz-linux\n    cmdline: root=UUID=a rw quiet\n    module_path: boot():/initramfs-linux.img\n";

/// One kernel `linux`; unscripted programs succeed and print nothing.
fn base() -> Fake {
    Fake::default()
        .lenient()
        .cmd("id -u", 0, "0\n")
        .path("/sys/firmware/efi")
        .dir("/boot", &["vmlinuz-linux", "initramfs-linux.img"])
        .path("/boot/vmlinuz-linux")
        .path("/boot/initramfs-linux.img")
        .dir("/usr/lib/modules", &["7.0"])
        .file("/usr/lib/modules/7.0/pkgbase", "linux\n")
        // taken from mkinitcpio earlier
        .path("/var/lib/samurai/secureboot/initramfs-linux.img")
        .file(
            "/var/lib/samurai/secureboot/initramfs-linux.img.release",
            "7.0\n",
        )
        .path(DB_KEY)
        .file(CMDLINE, "root=UUID=a rw\n")
        // the bare kernel carries no signature
        .cmd(&verify_cmd("/boot/vmlinuz-linux"), 1, "")
}

fn verify_cmd(path: &str) -> String {
    format!("sbverify --cert {DB_CERT} {path}")
}

fn managed_base() -> Fake {
    base()
        .file(STATE, "default=linux\ntimeout=3\n")
        .file(MASK, MASK_BODY)
}

/// A machine ready for `setup`: firmware in setup mode, a Limine install.
fn ready(setup_mode: &str) -> Fake {
    let mut sys = base()
        .file(SETUPMODE_VAR, setup_mode)
        .file(boot::LIMINE_CONF, LIMINE)
        .cmd("df -B1 --output=avail /boot", 0, "Avail\n2000000000\n");
    for tool in TOOLS {
        sys = sys.path(tool);
    }
    sys
}

fn position(calls: &[String], needle: &str) -> Option<usize> {
    calls.iter().position(|c| c.contains(needle))
}

#[test]
fn nothing_happens_unless_managed() {
    let sys = base();
    assert_eq!(sync(&sys, None, true), Ok(Vec::new()));
    assert!(sys.calls().is_empty() && sys.writes().is_empty());
}

#[test]
fn a_new_image_is_signed_verified_and_only_then_renamed_over_the_old_one() {
    let sys = managed_base().path("/boot/EFI/Linux/samurai-linux.efi");
    let done = sync(&sys, Some("/boot/initramfs-linux.img"), true).unwrap();
    assert_eq!(
        done,
        ["sign samurai-linux.efi (older than the installed kernel, initramfs or command line)"]
    );
    assert!(sys
        .writes()
        .iter()
        .any(|(p, _)| p == &manifest_path("samurai-linux.efi")));
    let calls = sys.calls();
    let image = "/boot/EFI/Linux/samurai-linux.efi";
    let ukify = position(&calls, "ukify build").unwrap();
    let sign = position(&calls, "sbsign --key").unwrap();
    let rename = position(&calls, &format!("mv -f -- {image}.tmp {image}")).unwrap();
    assert!(ukify < sign && sign < rename, "{calls:?}");
    assert!(calls[ukify].contains("--cmdline=@/run/samurai-secureboot/cmdline"));
    // credential files on the ESP are never imported by a signed image
    assert!(sys.writes().iter().any(|(p, v)| p.ends_with("/cmdline")
        && v == "root=UUID=a rw systemd.import_credentials=no systemd.credentials_boot_policy=strict\n"));
    // built from the root filesystem and the root-only copy, never from the writable ESP
    assert!(calls[ukify].contains("--linux=/usr/lib/modules/7.0/vmlinuz"));
    assert!(calls[ukify].contains("--initrd=/var/lib/samurai/secureboot/initramfs-linux.img"));
    assert!(!calls[ukify].contains("=/boot/"));
    let take = position(&calls, "install -m600 /boot/initramfs-linux.img").unwrap();
    assert!(take < ukify, "{calls:?}");
    // the lenient `cmp` says the default boot file already matches
    assert!(position(&calls, DEFAULT_PATH).is_some_and(|i| calls[i].starts_with("cmp")));
}

#[test]
fn rebuilding_the_default_image_moves_the_default_boot_file() {
    let image = "/boot/EFI/Linux/samurai-linux.efi";
    let sys = managed_base()
        .path(image)
        .cmd(&format!("cmp -s {image} {DEFAULT_PATH}"), 1, "");
    let done = sync(&sys, Some("/boot/initramfs-linux.img"), true).unwrap();
    assert!(done.iter().any(|d| d.contains("BOOTX64")), "{done:?}");
    assert!(position(&sys.calls(), &format!("cp -- {image} {DEFAULT_PATH}.tmp")).is_some());
}

#[test]
fn a_signed_boot_manager_is_a_problem_and_is_removed() {
    // systemd-stub adds a loader's initramfs to the embedded one, Secure Boot or not
    let sys = managed_base().path(BOOT_MANAGERS[0]);
    let p = verify(&sys).unwrap();
    assert!(p.iter().any(|p| p.contains("signed boot manager")), "{p:?}");
    sync(&sys, None, true).unwrap();
    assert!(sys
        .writes()
        .iter()
        .any(|(p, v)| p == BOOT_MANAGERS[0] && v == "<removed>"));
    let listed = managed_base().file(
        SBCTL_FILES,
        "{\"/usr/lib/systemd/boot/efi/systemd-bootx64.efi\":{}}",
    );
    assert!(verify(&listed)
        .unwrap()
        .iter()
        .any(|p| p.contains("sbctl is set")));
}

#[test]
fn only_the_mkinitcpio_hook_takes_an_initramfs_from_the_esp() {
    let sys = managed_base();
    sync(&sys, None, true).unwrap();
    let calls = sys.calls();
    assert!(
        position(&calls, "install -m600 /boot/").is_none(),
        "{calls:?}"
    );
    // a kernel newer than the stored initramfs keeps its previous image and says what to run
    let updated = Fake::default()
        .lenient()
        .cmd("id -u", 0, "0\n")
        .file(STATE, "default=linux\n")
        .path(DB_KEY)
        .file(CMDLINE, "root=UUID=a rw\n")
        .dir("/boot", &["vmlinuz-linux", "initramfs-linux.img"])
        .path("/boot/vmlinuz-linux")
        .path("/boot/initramfs-linux.img")
        .dir("/usr/lib/modules", &["8.0"])
        .file("/usr/lib/modules/8.0/pkgbase", "linux\n")
        .path("/var/lib/samurai/secureboot/initramfs-linux.img")
        .file(
            "/var/lib/samurai/secureboot/initramfs-linux.img.release",
            "7.0\n",
        )
        .cmd(&verify_cmd("/boot/vmlinuz-linux"), 1, "");
    let e = sync(&updated, None, true).unwrap_err();
    assert!(e.contains("mkinitcpio -P"), "{e}");
    assert!(position(&updated.calls(), "ukify").is_none());
}

#[test]
fn a_failed_build_keeps_the_previous_image() {
    let sys = managed_base().cmd(&verify_cmd("/boot/EFI/Linux/samurai-linux.efi.tmp"), 1, "");
    let err = sync(&sys, None, true).unwrap_err();
    assert!(err.contains("previous images are kept"), "{err}");
    let calls = sys.calls();
    assert!(position(&calls, "mv -f -- /boot/EFI/Linux/samurai-linux.efi.tmp").is_none());
    assert!(
        position(&calls, "BOOTX64").is_none_or(|i| !calls[i].starts_with("cp ")),
        "the loader must not change after a failed image: {calls:?}"
    );
}

#[test]
fn an_initramfs_outside_the_boot_chain_is_ignored() {
    let sys = managed_base();
    assert_eq!(sync(&sys, Some("/tmp/test.img"), true), Ok(Vec::new()));
    assert!(position(&sys.calls(), "ukify").is_none());
}

#[test]
fn only_images_of_removed_kernels_and_interrupted_writes_are_leftovers() {
    let sys = base()
        .file("/usr/lib/modules/8.0/pkgbase", "linux-zen\n")
        .dir("/usr/lib/modules", &["7.0", "8.0"])
        .dir(
            ESP_DIR,
            &[
                "samurai-linux.efi",
                "samurai-linux-zen.efi",
                "samurai-linux-lts.efi",
                "samurai-linux-lts-fallback.efi",
                "samurai-linux.efi.tmp",
                LAST_GOOD,
                "other.efi",
            ],
        );
    // linux-zen is installed but its initramfs is not built yet: its image stays
    let wanted = images(&boot::bootable_kernels(&sys));
    assert_eq!(
        leftovers(&sys, &wanted),
        [
            "samurai-linux-lts.efi",
            "samurai-linux-lts-fallback.efi",
            "samurai-linux.efi.tmp"
        ]
    );
}

#[test]
fn setup_refuses_what_would_not_boot_or_not_verify() {
    let refused = |sys: Fake, needle: &str| {
        let e = plan(&sys).unwrap_err();
        assert!(e.contains(needle), "{e}");
        assert!(sys.writes().is_empty());
    };
    refused(ready(OFF), "not in setup mode");
    refused(
        ready(OFF).path("/boot/EFI/samurai/install-owner"),
        "shared with another system",
    );
    refused(base().file(SETUPMODE_VAR, ON), "is missing");
    refused(
        ready(ON).file(SBCTL_FILES, "{\"/boot/vmlinuz-linux\":{}}"),
        "bare kernel",
    );
    let with_windows = format!("{LIMINE}\n/Windows\n    protocol: efi\n");
    refused(ready(ON).file(boot::LIMINE_CONF, &with_windows), "Windows");
    let full = base()
        .file(SETUPMODE_VAR, ON)
        .file(boot::LIMINE_CONF, LIMINE)
        .cmd("df -B1 --output=avail /boot", 0, "Avail\n10\n");
    let full = TOOLS.iter().fold(full, |s, t| s.path(t));
    refused(full, "not enough space");
}

#[test]
fn the_plan_copies_the_command_line_and_timeout() {
    let p = plan(&ready(ON)).unwrap();
    assert_eq!(p.cmdline, "root=UUID=a rw quiet");
    assert_eq!(
        p.settings,
        Settings {
            default: "linux".into(),
            timeout: 5
        }
    );
    assert!(p.preview.iter().any(|l| l.contains("Microsoft")));
    assert!(p.preview.iter().any(|l| l.contains("not encrypted")));
}

#[test]
fn a_failed_setup_hands_the_menu_back_and_enrols_nothing() {
    let sys = ready(ON).cmd(&verify_cmd("/boot/EFI/Linux/samurai-linux.efi.tmp"), 1, "");
    let p = plan(&sys).unwrap();
    let e = setup(&sys, &p).unwrap_err();
    assert!(e.contains("boot loader is unchanged"), "{e}");
    let calls = sys.calls();
    assert!(position(&calls, "enroll-keys").is_none());
    assert!(position(&calls, "BOOTX64").is_none(), "{calls:?}");
    assert!(sys
        .writes()
        .iter()
        .any(|(p, v)| p == STATE && v == "<removed>"));
}

#[test]
fn a_full_sync_enables_the_fallback_service_again() {
    // after a rollback to the snapshot `setup` took, the unit exists but is disabled
    let sys = managed_base().cmd(&format!("systemctl is-enabled {BLESS}"), 1, "disabled\n");
    let done = sync(&sys, None, true).unwrap();
    assert!(done.contains(&format!("enable {BLESS}")), "{done:?}");
    assert!(position(&sys.calls(), &format!("systemctl enable {BLESS}")).is_some());
    // the hook of a single initramfs leaves services alone
    let hook = managed_base().cmd(&format!("systemctl is-enabled {BLESS}"), 1, "disabled\n");
    sync(&hook, Some("/boot/initramfs-linux.img"), true).unwrap();
    assert!(position(&hook.calls(), "systemctl enable").is_none());
}

#[test]
fn bless_copies_only_the_image_that_booted() {
    let utf16 = |name: &str| {
        let wide: String = name.chars().flat_map(|c| [c, '\0']).collect();
        format!("\u{6}\0\0\0{wide}")
    };
    let other = managed_base().file(BOOTED_IMAGE, &utf16("\\EFI\\Microsoft\\bootmgfw.efi"));
    assert!(bless(&other).unwrap().contains("unchanged"));
    assert!(position(&other.calls(), LAST_GOOD).is_none());
}

#[test]
fn remove_refuses_while_the_firmware_enforces_secure_boot() {
    let sys = managed_base().file(SECUREBOOT_VAR, ON);
    assert!(remove(&sys, true)
        .unwrap_err()
        .contains("off in the firmware"));
    assert!(sys.writes().is_empty());
    let unknown = managed_base();
    assert!(remove(&unknown, true).is_err(), "unknown is not off");
}

#[test]
fn verify_reports_signed_bare_kernels_and_an_unmasked_hook() {
    let sys =
        base()
            .file(STATE, "default=linux\n")
            .cmd(&verify_cmd("/boot/vmlinuz-linux-x"), 0, "");
    let p = verify(&sys).unwrap();
    assert!(p.iter().any(|p| p.contains("not masked")), "{p:?}");
    assert!(p.iter().any(|p| p.contains("samurai-linux.efi: missing")));
    let signed_kernel = Fake::default()
        .lenient()
        .cmd("id -u", 0, "0\n")
        .dir("/boot", &["vmlinuz-linux", "initramfs-linux.img"])
        .path("/boot/vmlinuz-linux")
        .path("/boot/initramfs-linux.img")
        .dir("/usr/lib/modules", &["7.0"])
        .file("/usr/lib/modules/7.0/pkgbase", "linux\n");
    let p = verify(&signed_kernel).unwrap();
    assert!(
        p.iter().any(|p| p.contains("vmlinuz-linux is signed")),
        "{p:?}"
    );
}

#[test]
fn on_is_only_a_pass_when_the_chain_was_verified() {
    let state = |sys: Fake| {
        security::collect(&sys, false)
            .into_iter()
            .find(|i| i.id == "boot.secureboot")
            .unwrap()
            .state
    };
    let uefi = || {
        Fake::default()
            .path("/sys/firmware/efi")
            .file(SECUREBOOT_VAR, ON)
    };
    assert_eq!(state(uefi()), State::Warn, "on, but not ours");
    assert_eq!(
        state(uefi().cmd("id -u", 0, "1000\n").file(STATE, "")),
        State::Unknown
    );
    assert_eq!(
        state(managed_base().file(SECUREBOOT_VAR, ON)),
        State::Fail,
        "images are missing"
    );
}

#[test]
fn an_enabled_extension_service_is_a_problem() {
    let sys = managed_base().cmd(
        "systemctl is-enabled systemd-sysext.service",
        0,
        "enabled\n",
    );
    let p = verify(&sys).unwrap();
    assert!(
        p.iter()
            .any(|p| p.contains("systemd-sysext.service is enabled")),
        "{p:?}"
    );
}

#[test]
fn settings_and_firmware_listing() {
    let s = settings(&Fake::default().file(STATE, "# x\ndefault=linux-zen\ntimeout=9\n"));
    assert_eq!((s.default.as_str(), s.timeout), ("linux-zen", 9));
    let listing = "BootCurrent: 0001\nBootOrder: 0003,0001\nBoot0001* Samurai OS\tHD(1)\nBoot0002  Samurai OS (last good image)\tHD(1)\nBoot0003* UEFI QEMU\tPci\n";
    let found: Vec<String> = boot_entries(listing)
        .into_iter()
        .filter(|(_, l)| ours(l))
        .map(|(n, _)| n)
        .collect();
    assert_eq!(found, ["0001", "0002"]);
    assert_eq!(boot_order(listing), ["0003", "0001"]);
    assert!(!ours("SamuraiOS") && !ours("Windows Boot Manager"));
}

#[test]
fn another_system_the_user_put_first_stays_first() {
    let v = |s: &str| s.split(',').map(str::to_string).collect::<Vec<_>>();
    assert_eq!(
        new_order(&v("0000,0001"), &v("000A,000B"), true),
        v("000A,000B,0000,0001")
    );
    assert_eq!(
        new_order(&v("0005,000A,000B,0001"), &v("000A,000B,000C"), false),
        v("0005,000A,000B,000C,0001")
    );
}

#[test]
fn arguments() {
    let parse =
        |s: &str| security::parse_args(&s.split(' ').map(str::to_string).collect::<Vec<_>>());
    assert_eq!(
        parse("secureboot sync --initramfs /boot/initramfs-linux.img")
            .unwrap()
            .secureboot,
        Some(SecureBootCmd::Sync(Some(
            "/boot/initramfs-linux.img".into()
        )))
    );
    let setup = parse("secureboot setup --yes").unwrap();
    assert!(setup.yes && setup.secureboot == Some(SecureBootCmd::Setup));
    assert!(parse("secureboot status --yes").is_err());
    assert!(parse("secureboot enroll").is_err());
    assert!(parse("secureboot").unwrap().help);
}

#[test]
fn an_interrupted_enrolment_can_be_run_again() {
    // efivarfs marks a variable written by the first attempt immutable: only those are unlocked
    let sys = base().path(KEY_VARS[1]);
    unlock_key_vars(&sys).unwrap();
    assert_eq!(sys.calls().len(), 1, "{:?}", sys.calls());
    assert!(sys.calls()[0].contains(&format!("chattr -i {}", KEY_VARS[1])));
    let clean = base();
    unlock_key_vars(&clean).unwrap();
    assert!(clean.calls().is_empty());
}

#[test]
fn setup_cut_before_the_command_line_was_saved_reads_the_limine_menu() {
    // an empty or truncated file
    for half in ["", "\n"] {
        let sys = ready(ON)
            .file(STATE, "default=linux\ntimeout=5\n")
            .file(CMDLINE, half);
        assert_eq!(plan(&sys).unwrap().cmdline, "root=UUID=a rw quiet");
    }
}

#[test]
fn splash_survives_the_stubs_serial_console() {
    // systemd-stub adds console=ttyS/hvc0 to a command line without console=: the splash
    // would turn itself off
    assert_eq!(
        signed_cmdline("root=/dev/mapper/luks-x rw quiet splash"),
        "root=/dev/mapper/luks-x rw quiet splash systemd.import_credentials=no systemd.credentials_boot_policy=strict plymouth.ignore-serial-consoles\n"
    );
    // once only, and never without the splash
    assert_eq!(
        signed_cmdline("splash plymouth.ignore-serial-consoles")
            .matches("ignore-serial")
            .count(),
        1
    );
    assert!(!signed_cmdline("root=UUID=a rw").contains("plymouth"));
}
