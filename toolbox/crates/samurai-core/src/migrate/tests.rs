use super::model::*;
use super::parse::*;
use super::pkgmap::*;
use std::collections::BTreeMap;

#[test]
fn lsblk_pairs_unescape_newlines() {
    let f = lsblk_pairs(
        r#"PATH="/dev/sda1" TYPE="part" FSTYPE="btrfs" MOUNTPOINTS="/\x0a/home" LABEL="my disk""#,
    );
    assert_eq!(f["PATH"], "/dev/sda1");
    assert_eq!(f["MOUNTPOINTS"], "/\n/home");
    assert_eq!(f["LABEL"], "my disk");
}

#[test]
fn modified_backup_files_only_modified() {
    let qii = "Name            : openssh\nVersion : 1\nBackup Files    : /etc/ssh/sshd_config [modified]\n                  /etc/ssh/ssh_config [unmodified]\nExtended Data : x\n\nName            : pacman\nBackup Files    : /etc/pacman.conf [modified]\n";
    assert_eq!(
        modified_backup_files(qii),
        vec![
            ("openssh".to_string(), "/etc/ssh/sshd_config".to_string()),
            ("pacman".to_string(), "/etc/pacman.conf".to_string())
        ]
    );
}

#[test]
fn steam_vdf_paths_and_acf() {
    let vdf = "\"libraryfolders\"\n{\n\t\"0\"\n\t{\n\t\t\"path\"\t\t\"/home/g/.local/share/Steam\"\n\t}\n\t\"1\"\n\t{\n\t\t\"path\"\t\t\"/mnt/games/SteamLibrary\"\n\t\t\"apps\" {}\n\t}\n}\n";
    assert_eq!(
        steam_library_paths(vdf),
        vec!["/home/g/.local/share/Steam", "/mnt/games/SteamLibrary"]
    );
    assert_eq!(
        acf_field("\t\"SizeOnDisk\"\t\t\"1234\"\n", "SizeOnDisk"),
        Some("1234")
    );
}

#[test]
fn firefox_profiles_ini() {
    let ini = "[Install4F96D1932A9F858E]\nDefault=abc.default-release\n[Profile0]\nName=default-release\nIsRelative=1\nPath=abc.default-release\n[Profile1]\nIsRelative=0\nPath=/data/ff\n[General]\nVersion=2\n";
    assert_eq!(
        firefox_profiles(ini),
        vec![
            ("abc.default-release".into(), true),
            ("/data/ff".into(), false)
        ]
    );
}

#[test]
fn port_and_hosts() {
    assert_eq!(
        port_flag("ExecStart=/x/venv/bin/python main.py --listen 0.0.0.0 --port 8189"),
        Some(8189)
    );
    assert_eq!(port_flag("python main.py --port=7000"), Some(7000));
    assert_eq!(port_flag("python main.py"), None);
    assert_eq!(
        ssh_hosts("Host pi5 fan-dragon\n  HostName x\nHost *\nhost gpu?\n"),
        vec!["pi5", "fan-dragon"]
    );
}

#[test]
fn tailscale_plain_vs_sealed() {
    assert!(tailscale_state_plain(b"  {\"_machinekey\""));
    assert!(!tailscale_state_plain(b"tpmseal:abc"));
}

#[test]
fn package_mapping() {
    let idx = sync_index("core linux 6.1-1\nextra firefox 1\ncachyos-v3 linux-cachyos 1\nchaotic-aur brave-bin 1\nendeavouros eos-hooks 1\nendeavouros yay 1\nfooos foo-tool 1\nextra yay 99\n");
    assert_eq!(idx["yay"], vec!["endeavouros", "extra"]);
    let m: BTreeMap<String, Disposition> = map_all(
        &[
            "linux",
            "firefox",
            "linux-cachyos",
            "brave-bin",
            "eos-hooks",
            "yay",
            "foo-tool",
            "my-aur-thing",
            "cachyos-keyring",
            "garuda-fish-config",
        ]
        .map(String::from),
        &idx,
    )
    .into_iter()
    .collect();
    assert_eq!(
        m["linux"],
        Disposition::Keep {
            repo: "core".into()
        }
    );
    assert_eq!(
        m["linux-cachyos"],
        Disposition::Keep {
            repo: "cachyos".into()
        }
    );
    assert_eq!(m["brave-bin"], Disposition::Chaotic);
    assert_eq!(m["eos-hooks"].kind(), "drop");
    assert_eq!(m["yay"].kind(), "replace");
    assert_eq!(
        m["foo-tool"],
        Disposition::Unmapped {
            repo: "fooos".into()
        }
    );
    assert_eq!(m["my-aur-thing"], Disposition::Aur);
    assert_eq!(
        m["cachyos-keyring"],
        Disposition::Aur,
        "not in the index here: kept by name, AUR fallback"
    );
    assert_eq!(m["garuda-fish-config"].kind(), "drop");
}

#[test]
fn distro_repo_shadowing_and_metas() {
    let idx = sync_index("garuda dracut 1\nextra dracut 1\ngaruda linux-garuda 1\ngaruda linux-garuda-headers 1\ngaruda printer-support 1\ngaruda grub-garuda 1\ngaruda beautyline 1\n");
    let m: BTreeMap<String, Disposition> = map_all(
        &[
            "dracut",
            "linux-garuda",
            "linux-garuda-headers",
            "printer-support",
            "grub-garuda",
            "beautyline",
        ]
        .map(String::from),
        &idx,
    )
    .into_iter()
    .collect();
    assert_eq!(
        m["dracut"],
        Disposition::Keep {
            repo: "extra".into()
        }
    );
    assert!(matches!(
        m["linux-garuda"],
        Disposition::Replace {
            with: "linux-cachyos",
            ..
        }
    ));
    assert!(matches!(
        m["linux-garuda-headers"],
        Disposition::Replace {
            with: "linux-cachyos-headers",
            ..
        }
    ));
    assert_eq!(m["printer-support"].kind(), "drop");
    assert!(matches!(
        m["grub-garuda"],
        Disposition::Replace { with: "limine", .. }
    ));
    assert_eq!(
        m["beautyline"],
        Disposition::Unmapped {
            repo: "garuda".into()
        }
    );
}

#[test]
fn adopt_verdicts() {
    assert!(adopt_supported("endeavouros", "arch").is_ok());
    assert!(adopt_supported("cachyos", "arch").is_ok());
    assert!(adopt_supported("somearch", "arch").is_ok());
    assert!(adopt_supported("manjaro", "arch").is_err());
    assert!(adopt_supported("debian", "").is_err());
}

#[test]
fn roles() {
    assert_eq!(
        super::scan::role_of("vfat", &["/boot".into()], "EFI System"),
        "system"
    );
    assert_eq!(
        super::scan::role_of("btrfs", &["/".into(), "/home".into()], ""),
        "system"
    );
    assert_eq!(
        super::scan::role_of("ext4", &["/mnt/games".into()], ""),
        "data"
    );
    assert_eq!(super::scan::role_of("ntfs", &[], ""), "other");
}

#[test]
fn comfyui_detection_never_enters_private_dirs() {
    let d = std::env::temp_dir().join(format!("mig-comfy-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&d);
    let c = d.join("ai/ComfyUI");
    for s in [
        "comfy",
        "custom_nodes/Impact",
        "models/checkpoints",
        "output/ComfyUI-nested/comfy",
    ] {
        std::fs::create_dir_all(c.join(s)).unwrap();
    }
    std::fs::write(c.join("main.py"), "").unwrap();
    // a decoy checkout inside output/: found only if the walker entered output/
    std::fs::write(c.join("output/ComfyUI-nested/main.py"), "").unwrap();
    std::fs::create_dir_all(c.join("output/ComfyUI-nested/models")).unwrap();
    let mut found = Vec::new();
    super::scan::find_comfyui(&d, 4, &mut found);
    assert_eq!(found, vec![c.clone()]);
    std::fs::remove_dir_all(&d).unwrap();
}

#[test]
fn json_escapes_and_shape() {
    assert_eq!(jstr("a\"b\\\n"), "\"a\\\"b\\\\\\n\"");
    let mut inv = Inventory {
        host: "h".into(),
        ..Default::default()
    };
    inv.adopt_blocker = Some("x".into());
    let mut i = Item::new("identity.tailscale", "identity", "t", How::Copy);
    i.secret = true;
    inv.items.push(i);
    let j = inventory_json(&inv);
    let parsed = crate::security::json::parse(&j).expect("valid json");
    assert_eq!(parsed.get("host").and_then(|v| v.text()), Some("h"));
}
