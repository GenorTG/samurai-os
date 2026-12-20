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

// ---------------------------------------------------------------- export / import

use super::bundle;
use super::import;

fn tdir(name: &str) -> std::path::PathBuf {
    let d = std::env::temp_dir().join(format!("mig-{name}-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&d);
    std::fs::create_dir_all(&d).unwrap();
    d
}

#[test]
fn select_only_skip_and_info() {
    let mut a = Item::new("identity.tailscale", "identity", "t", How::Copy);
    a.default_on = true;
    let mut m = Item::new("identity.machine-id", "identity", "m", How::Copy);
    m.default_on = false;
    let info = Item::new("services.timers", "services", "i", How::Info);
    let b = Item::new("apps.browser-firefox", "apps", "f", How::Copy);
    let items = vec![a, m, info, b];
    let ids = |v: Vec<&Item>| v.iter().map(|i| i.id.clone()).collect::<Vec<_>>();
    assert_eq!(
        ids(bundle::select(&items, &[], &[])),
        vec!["identity.tailscale", "apps.browser-firefox"]
    );
    assert_eq!(
        ids(bundle::select(&items, &["identity".into()], &[])),
        vec!["identity.tailscale", "identity.machine-id"]
    );
    assert_eq!(
        ids(bundle::select(&items, &[], &["apps.browser".into()])),
        vec!["identity.tailscale"]
    );
}

#[test]
fn kept_paths_are_component_wise() {
    let keep = vec!["/home".to_string()];
    assert!(bundle::under_kept("/home/g/.ssh", &keep));
    assert!(!bundle::under_kept("/home2/x", &keep));
    assert!(!bundle::under_kept("/etc/ssh", &keep));
}

#[test]
fn manifest_roundtrip() {
    let mut inv = Inventory {
        host: "src".into(),
        ..Default::default()
    };
    let mut i = Item::new("identity.ssh-host-keys", "identity", "k", How::Copy);
    i.paths = vec!["/etc/ssh/ssh_host_ed25519_key".into()];
    inv.items.push(i);
    inv.packages = vec![
        (
            "vim".into(),
            Disposition::Keep {
                repo: "extra".into(),
            },
        ),
        (
            "yay-bin".into(),
            Disposition::Replace {
                with: "yay",
                why: "x",
            },
        ),
    ];
    let plan = bundle::Plan {
        items: vec![(
            "identity.ssh-host-keys".into(),
            vec!["/etc/ssh/ssh_host_ed25519_key".into()],
            vec![],
        )],
    };
    let text = bundle::manifest_json(&inv, &plan, &["/home".into()], &[], "now");
    let m = import::Manifest::parse(&text).expect("parses");
    assert_eq!(m.selected(), vec!["identity.ssh-host-keys"]);
    assert_eq!(
        m.copied("identity.ssh-host-keys"),
        vec!["/etc/ssh/ssh_host_ed25519_key"]
    );
    let (repo, aur, none) = import::wanted_packages(&m.packages());
    assert_eq!(repo, vec!["vim", "yay"]);
    assert!(aur.is_empty() && none.is_empty());
    assert!(import::Manifest::parse("{\"format\":\"other\"}").is_err());
}

#[test]
fn place_is_idempotent_and_respects_policy() {
    let d = tdir("place");
    let (src, dst) = (d.join("src"), d.join("dst"));
    std::fs::create_dir_all(src.join("sub")).unwrap();
    std::fs::write(src.join("a"), "new").unwrap();
    std::fs::write(src.join("sub/b"), "b").unwrap();
    std::os::unix::fs::PermissionsExt::set_mode(
        &mut std::fs::metadata(src.join("a")).unwrap().permissions(),
        0o600,
    );
    std::fs::set_permissions(
        src.join("a"),
        std::os::unix::fs::PermissionsExt::from_mode(0o600),
    )
    .unwrap();
    std::fs::create_dir_all(&dst).unwrap();
    std::fs::write(dst.join("a"), "newer-on-target").unwrap();
    // home policy: existing different file stays
    let mut c = import::Counts::default();
    import::place(&src, &dst, false, false, &mut c).unwrap();
    assert_eq!((c.new, c.kept, c.replaced), (1, 1, 0));
    assert_eq!(
        std::fs::read_to_string(dst.join("a")).unwrap(),
        "newer-on-target"
    );
    // dry run of the system policy changes nothing
    let mut c = import::Counts::default();
    import::place(&src, &dst, true, true, &mut c).unwrap();
    assert_eq!((c.replaced, c.same), (1, 1));
    assert_eq!(
        std::fs::read_to_string(dst.join("a")).unwrap(),
        "newer-on-target"
    );
    // system policy replaces and keeps the old one; mode preserved
    let mut c = import::Counts::default();
    import::place(&src, &dst, true, false, &mut c).unwrap();
    assert_eq!(std::fs::read_to_string(dst.join("a")).unwrap(), "new");
    assert_eq!(
        std::fs::read_to_string(dst.join("a.pre-migrate")).unwrap(),
        "newer-on-target"
    );
    use std::os::unix::fs::MetadataExt;
    assert_eq!(
        std::fs::metadata(dst.join("a")).unwrap().mode() & 0o777,
        0o600
    );
    // second run: all identical
    let mut c = import::Counts::default();
    import::place(&src, &dst, true, false, &mut c).unwrap();
    assert_eq!((c.new, c.replaced, c.same), (0, 0, 2));
    std::fs::remove_dir_all(&d).unwrap();
}

#[test]
fn fstab_carries_every_data_mount() {
    // fan-dragon's shape, plus what another machine may have
    let src = "UUID=E /boot/efi vfat umask=0077 0 2\n\
UUID=r / btrfs subvol=/@,noatime 0 0\n\
UUID=r /home btrfs subvol=/@home 0 0\n\
tmpfs /tmp tmpfs noatime 0 0\n\
UUID=a7324 /mnt/sata-ssd btrfs nofail 0 0\n\
UUID=g /mnt/games ext4 defaults,noatime 0 2\n\
nas:/srv/media /mnt/nas nfs _netdev,soft 0 0\n\
/mnt/games/lib /srv/lib none bind 0 0\n\
UUID=gone /mnt/old\\040disk ext4 defaults 0 2\n\
UUID=d /var/lib/docker ext4 defaults 0 2\n\
/swap/swapfile none swap defaults,pri=10 0 0\n";
    let dst = "UUID=r / btrfs subvol=/@,noatime 0 0\nUUID=r /home btrfs subvol=/@home 0 0\n\
UUID=r /var/lib/docker btrfs subvol=/@docker 0 0\n";
    let present = |s: &str| s != "UUID=gone";
    let m = import::fstab_merge(src, dst, &present);
    assert_eq!(
        m.add,
        vec![
            "UUID=a7324 /mnt/sata-ssd btrfs nofail 0 0",
            "UUID=g /mnt/games ext4 defaults,noatime 0 2",
            "nas:/srv/media /mnt/nas nfs _netdev,soft 0 0",
            "/mnt/games/lib /srv/lib none bind 0 0",
            "UUID=gone /mnt/old\\040disk ext4 defaults,nofail 0 2",
            "UUID=d /var/lib/docker ext4 defaults 0 2",
        ]
    );
    assert_eq!(m.replace, vec!["/var/lib/docker"]);
    let out = import::fstab_apply(dst, &m);
    assert!(out.contains("# replaced by the old system's drive: UUID=r /var/lib/docker"));
    assert!(!out.contains("swapfile") && !out.contains("UUID=E"));
    assert!(
        import::fstab_merge(src, &out, &present).add.is_empty(),
        "a second run adds nothing"
    );
}

#[test]
fn crypttab_carries_data_volumes_only() {
    let fstab = "/dev/mapper/sw none swap defaults 0 0\n";
    let src = "# c\nsw UUID=1 /dev/urandom swap\ndata UUID=2 /etc/keys/data luks\nusb UUID=gone none luks\nhave UUID=3 none\n";
    let add = import::crypttab_additions(src, "have UUID=3 none\n", fstab, &|s| s != "UUID=gone");
    assert_eq!(
        add,
        vec![
            "data UUID=2 /etc/keys/data luks",
            "usb UUID=gone none luks,nofail"
        ]
    );
}

#[test]
fn users_merge_same_uid_password_groups() {
    let sp = "root:x:0:0::/root:/bin/bash\ng:x:1000:1000::/home/g:/usr/bin/fish\n";
    let ss = "root:!:1::::::\ng:$6$old:1::::::\n";
    let sg = "root:x:0:\ng:x:1000:\nwheel:x:998:g\ndocker:x:970:g\ngarudaonly:x:901:g\n";
    let dp = "root:x:0:0::/root:/bin/bash\n";
    let ds = "root:!:1::::::\n";
    let dg = "root:x:0:\nwheel:x:998:\ndocker:x:966:\n";
    let m = import::merge_users([sp, ss, sg], [dp, ds, dg]);
    assert!(m.changed);
    assert!(m.passwd.contains("g:x:1000:1000::/home/g:/usr/bin/fish"));
    assert!(m.shadow.contains("g:$6$old:"));
    assert!(m.group.contains("g:x:1000:\n"));
    assert!(m.group.contains("wheel:x:998:g"));
    assert!(
        m.group.contains("docker:x:966:g"),
        "membership by group name, gid of the target"
    );
    assert!(!m.group.contains("garudaonly"));
    let again = import::merge_users([sp, ss, sg], [&m.passwd, &m.shadow, &m.group]);
    assert!(!again.changed, "idempotent: {:?}", again.notes);
    // a different uid under the same name is never renumbered
    let clash = import::merge_users([sp, ss, sg], ["g:x:1001:1001::/home/g:/bin/sh\n", "", ""]);
    assert!(!clash.passwd.contains(":1000:"));
}

/// config.users runs before packages.explicit, so a group a package creates (docker, libvirt,
/// sambashare) is missing on the first pass; the second pass, after the packages, must add it.
#[test]
fn users_merge_adds_memberships_of_groups_packages_created_later() {
    let sp = "root:x:0:0::/root:/bin/bash\ng:x:1000:1000::/home/g:/usr/bin/fish\n";
    let ss = "root:!:1::::::\ng:$6$old:1::::::\n";
    let sg = "root:x:0:\ng:x:1000:\nwheel:x:998:g\ndocker:x:970:g\nlibvirt:x:968:g\n";
    let dp = "root:x:0:0::/root:/bin/bash\n";
    let ds = "root:!:1::::::\n";
    let dg = "root:x:0:\nwheel:x:998:\n";
    let first = import::merge_users([sp, ss, sg], [dp, ds, dg]);
    assert!(first.group.contains("wheel:x:998:g"));
    assert!(!first.group.contains("docker"), "no docker group yet");
    // the packages step creates the groups, with the target's own gids and no members
    let after_pkgs = format!("{}docker:x:966:\nlibvirt:x:965:\n", first.group);
    let second = import::merge_users([sp, ss, sg], [&first.passwd, &first.shadow, &after_pkgs]);
    assert!(second.changed);
    assert!(second.group.contains("docker:x:966:g"), "{}", second.group);
    assert!(second.group.contains("libvirt:x:965:g"), "{}", second.group);
    let third = import::merge_users(
        [sp, ss, sg],
        [&second.passwd, &second.shadow, &second.group],
    );
    assert!(!third.changed, "idempotent: {:?}", third.notes);
}

#[test]
fn vdf_registration() {
    let vdf = "\"libraryfolders\"\n{\n\t\"0\"\n\t{\n\t\t\"path\"\t\t\"/home/g/.local/share/Steam\"\n\t}\n}\n";
    let (new, n) = import::vdf_add_libraries(
        vdf,
        &[
            "/home/g/.local/share/Steam".into(),
            "/mnt/games/SteamLibrary".into(),
        ],
    );
    assert_eq!(n, 1);
    assert_eq!(
        steam_library_paths(&new),
        vec!["/home/g/.local/share/Steam", "/mnt/games/SteamLibrary"]
    );
    assert!(new.contains("\"1\""));
    let (_, again) = import::vdf_add_libraries(&new, &["/mnt/games/SteamLibrary".into()]);
    assert_eq!(again, 0);
    let (fresh, n) = import::vdf_add_libraries("", &["/x".into()]);
    assert_eq!(
        (n, steam_library_paths(&fresh)),
        (1, vec!["/x".to_string()])
    );
}

#[test]
fn import_order_and_etc_policy() {
    let ids: Vec<String> = [
        "apps.steam",
        "services.system-enabled",
        "packages.explicit",
        "identity.user-ssh",
        "config.users",
        "identity.tailscale",
    ]
    .map(String::from)
    .to_vec();
    assert_eq!(
        import::ordered(&ids),
        vec![
            "config.users",
            // before any /etc copy: a copied package-owned file fails the transaction
            "packages.explicit",
            "identity.tailscale",
            "identity.user-ssh",
            "services.system-enabled",
            "apps.steam"
        ]
    );
    assert!(import::etc_takeover("/etc/bluetooth/main.conf"));
    assert!(!import::etc_takeover("/etc/pacman.conf"));
    assert!(!import::etc_takeover("/etc/garuda/garuda-update/config"));
    assert!(!import::etc_takeover("/etc/pam.d/sddm"));
}

#[test]
fn cli_args() {
    use super::{parse_args, Cmd};
    let a = |v: &[&str]| parse_args(&v.iter().map(|s| s.to_string()).collect::<Vec<_>>());
    assert!(
        matches!(a(&["export", "--out", "/b.age", "--keep", "/home/", "--only", "identity,apps.steam"]), Ok(Cmd::Export(o)) if o.keep == vec!["/home"] && o.only.len() == 2)
    );
    assert!(a(&["export"]).is_err());
    assert!(a(&["export", "--out", "x", "--keep", "rel"]).is_err());
    assert!(
        matches!(a(&["import", "/b.age", "--root", "/mnt", "--dry-run"]), Ok(Cmd::Import(o)) if o.dry_run && o.root == std::path::Path::new("/mnt"))
    );
    assert!(a(&["import"]).is_err());
}

#[test]
fn answers_drop_superseded_and_skipped_service_packages() {
    use super::answers::*;
    let keep = |r: &str| Disposition::Keep { repo: r.into() };
    let inv = Inventory {
        packages: [
            ("grub", keep("core")),
            ("grub-btrfs", keep("extra")),
            ("linux-zen", keep("extra")),
            ("linux-garuda-headers", Disposition::Chaotic),
            ("snapper-support", Disposition::Chaotic),
            ("ufw", keep("extra")),
            ("linux-cachyos", keep("cachyos")),
            ("docker", keep("extra")),
            ("docker-compose", keep("extra")),
            ("qemu-full", keep("extra")),
            ("vim", keep("extra")),
        ]
        .into_iter()
        .map(|(n, d)| (n.to_string(), d))
        .collect(),
        ..Default::default()
    };
    let mut ans = defaults(&inv);
    assert_eq!(
        ans.packages_keep,
        vec![
            "linux-cachyos",
            "docker",
            "docker-compose",
            "qemu-full",
            "vim"
        ]
    );
    for p in [
        "grub",
        "grub-btrfs",
        "linux-zen",
        "linux-garuda-headers",
        "snapper-support",
        "ufw",
    ] {
        assert!(ans.packages_drop.iter().any(|d| d == p), "{p}");
    }
    ans.items = vec!["services.docker".into(), "services.libvirt".into()];
    let c = Choices {
        skip: vec!["services.docker".into()],
        keep_pkgs: vec!["docker-compose".into()],
        ..Default::default()
    };
    apply(&mut ans, &c).unwrap();
    // docker goes with its service, an explicit --keep-pkg wins, libvirt (still on) keeps qemu
    assert!(ans.packages_drop.iter().any(|d| d == "docker"));
    assert!(ans.packages_keep.iter().any(|d| d == "docker-compose"));
    assert!(ans.packages_keep.iter().any(|d| d == "qemu-full"));
    let c = Choices {
        skip: vec!["services.libvirt".into()],
        ..Default::default()
    };
    apply(&mut ans, &c).unwrap();
    assert!(ans.packages_drop.iter().any(|d| d == "qemu-full"));
}

#[test]
fn answers_choices_apply_and_parse() {
    use super::answers::*;
    let mut ans = defaults(&Inventory::default());
    ans.items = vec![
        "identity.ssh".into(),
        "identity.tailscale".into(),
        "apps.steam".into(),
    ];
    ans.packages_keep = vec!["vim".into()];
    let c = Choices {
        desktop: Some("your-kde".into()),
        skip: vec!["identity".into()],
        add: vec!["apps.comfyui".into()],
        drop_pkgs: vec!["vim".into()],
        chaotic: Some(false),
        ..Default::default()
    };
    apply(&mut ans, &c).unwrap();
    assert_eq!(ans.items, vec!["apps.steam", "apps.comfyui"]);
    assert_eq!(ans.default_desktop, "your-kde");
    assert!(ans.packages_keep.is_empty() && ans.packages_drop == vec!["vim"]);
    assert!(!ans.chaotic);
    assert!(to_toml(&ans).contains("default = \"your-kde\""));
    // reencryption only with a confirmed backup; unknown desktops refused
    let enc = Choices {
        encryption: Some(Encryption::ReencryptInPlace),
        ..Default::default()
    };
    assert!(apply(&mut ans, &enc).is_err());
    let enc = Choices {
        backup_confirmed: true,
        ..enc
    };
    apply(&mut ans, &enc).unwrap();
    assert!(to_toml(&ans).contains("reencrypt-in-place"));
    let bad = Choices {
        desktop: Some("gnome".into()),
        ..Default::default()
    };
    assert!(apply(&mut ans, &bad).is_err());
    let a = |v: &[&str]| super::parse_args(&v.iter().map(|s| s.to_string()).collect::<Vec<_>>());
    assert!(
        matches!(a(&["answers", "--desktop", "your-kde", "--skip", "a,b", "--out", "/x"]),
        Ok(super::Cmd::Answers { out: Some(o), choices }) if o == "/x" && choices.skip == vec!["a", "b"])
    );
    assert!(a(&["answers", "--encryption", "luks"]).is_err());
    assert!(a(&["answers", "--bogus"]).is_err());
}

#[test]
fn answers_defaults_for_a_btrfs_machine() {
    use super::answers::*;
    let mut inv = Inventory {
        host: "stealth-dragon".into(),
        ..Default::default()
    };
    inv.subvolumes = vec![
        ("/@".into(), "/".into()),
        ("/@home".into(), "/home".into()),
        ("/@log".into(), "/var/log".into()),
        ("/".into(), "/run/media/g/qweqwe".into()),
    ];
    inv.distro_id = "garuda".into();
    let on = |d: &str| d.to_string();
    inv.volumes.push(Volume {
        fstype: "btrfs".into(),
        mounts: vec!["/".into()],
        uuid: "5ad4".into(),
        partuuid: "r".into(),
        disk: on("/dev/nvme1n1"),
        ..Default::default()
    });
    inv.volumes.push(Volume {
        fstype: "vfat".into(),
        esp: true,
        size: 300 << 20,
        partuuid: "e".into(),
        disk: on("/dev/nvme1n1"),
        ..Default::default()
    });
    inv.volumes.push(Volume {
        fstype: "swap".into(),
        size: 68 << 30,
        partuuid: "s".into(),
        disk: on("/dev/nvme1n1"),
        ..Default::default()
    });
    inv.volumes.push(Volume {
        fstype: "swap".into(),
        size: 1 << 30,
        partuuid: "other".into(),
        disk: on("/dev/nvme0n1"),
        ..Default::default()
    });
    inv.packages = vec![
        (
            "firefox".into(),
            Disposition::Keep {
                repo: "extra".into(),
            },
        ),
        ("garuda-icons".into(), Disposition::Drop { why: "x" }),
        ("brave-bin".into(), Disposition::Chaotic),
    ];
    let a = defaults(&inv);
    assert_eq!(a.source, Source::OldRoot);
    assert_eq!(
        (a.device.as_str(), a.root_partuuid.as_str()),
        ("/dev/nvme1n1", "r")
    );
    assert_eq!(
        a.esp,
        EspPlan::ReplaceSwap("s".into()),
        "300 MiB ESP is too small: same-disk swap"
    );
    assert_eq!(a.old_prefix, "@old-garuda");
    assert_eq!(a.old_root_subvol, "@");
    assert_eq!(
        a.keep_subvols,
        vec![("/@home".to_string(), "/home".to_string())]
    );
    assert!(a.chaotic && a.packages_drop == vec!["garuda-icons"]);
    let t = to_toml(&a);
    assert!(
        t.contains("source = \"old-root\"")
            && t.contains("btrfs_uuid = \"5ad4\"")
            && t.contains("subvol = \"/@home\"")
            && t.contains("esp = \"replace-swap\"")
    );
}

#[test]
fn no_swap_partition_means_the_root_is_shrunk() {
    use super::answers::{check_partitions, defaults, to_toml, EspPlan};
    let vol = |path: &str, fstype: &str, esp: bool, size: u64, part: &str| super::model::Volume {
        path: path.into(),
        disk: "/dev/nvme0n1".into(),
        fstype: fstype.into(),
        esp,
        size,
        partuuid: part.into(),
        uuid: "u".into(),
        mounts: if fstype == "btrfs" {
            vec!["/".into()]
        } else {
            vec![]
        },
        ..Default::default()
    };
    let mut inv = Inventory {
        volumes: vec![
            vol("/dev/nvme0n1p1", "vfat", true, 300 << 20, "e"),
            vol("/dev/nvme0n1p2", "btrfs", false, 954 << 30, "r"),
        ],
        ..Default::default()
    };
    inv.subvolumes = vec![("/@".into(), "/".into())];
    let a = defaults(&inv);
    assert_eq!(a.esp, EspPlan::ShrinkRoot("e".into()));
    assert!(to_toml(&a).contains("esp = \"shrink-root\""));
    assert!(check_partitions(&a).is_ok());
}

#[test]
fn sockets_and_pipes_are_not_copied() {
    let d = tdir("special");
    std::fs::create_dir_all(d.join("src")).unwrap();
    std::fs::write(d.join("src/data"), "x").unwrap();
    let _sock = std::os::unix::net::UnixListener::bind(d.join("src/msg.sock")).unwrap();
    assert!(std::process::Command::new("mkfifo")
        .arg(d.join("src/pipe"))
        .status()
        .unwrap()
        .success());
    let mut c = Default::default();
    import::place(&d.join("src"), &d.join("dst"), false, false, &mut c).unwrap();
    assert!(d.join("dst/data").is_file());
    assert!(!d.join("dst/msg.sock").exists() && !d.join("dst/pipe").exists());
    std::fs::remove_dir_all(&d).unwrap();
}

#[test]
fn units_and_libraries() {
    for u in [
        "systemd-homed.service",
        "systemd-boot-update.service",
        "pacman-init.service",
        "cloud-init-main.service",
        "garuda-pacman-lock.service",
        "getty@.service",
        "reboot.target",
        "machines.target",
        "plasmalogin.service",
        "ufw.service",
    ] {
        assert!(import::unit_skipped(u), "{u}");
    }
    for u in [
        "sshd.service",
        "docker.service",
        "tailscaled.service",
        "fixture-daemon.service",
    ] {
        assert!(!import::unit_skipped(u), "{u}");
    }
    let d = tdir("steamlib");
    std::fs::create_dir_all(d.join("client/steamapps")).unwrap();
    assert!(!import::is_library(&d.join("client")));
    std::fs::create_dir_all(d.join("lib/steamapps/common")).unwrap();
    assert!(import::is_library(&d.join("lib")));
    std::fs::remove_dir_all(&d).unwrap();
}

#[test]
fn parents_take_the_ancestors_owner() {
    use std::os::unix::fs::MetadataExt;
    let d = tdir("parents");
    import::make_parents(&d.join("home/.local/share/fish")).unwrap();
    let me = std::fs::metadata(&d).unwrap().uid();
    assert_eq!(
        std::fs::metadata(d.join("home/.local/share"))
            .unwrap()
            .uid(),
        me
    );
    assert!(d.join("home/.local/share/fish").is_dir());
    std::fs::remove_dir_all(&d).unwrap();
}

#[test]
fn prep_checks() {
    use super::prep::*;
    let sums = "aa  samurai-os-x-offline-x86_64.iso\nbb  samurai-os-x-online-x86_64.iso\ncc *samurai-os-x-offline-x86_64.iso.000\n";
    assert_eq!(
        expected_sum(sums, "samurai-os-x-online-x86_64.iso"),
        Some("bb")
    );
    assert_eq!(
        expected_sum(sums, "samurai-os-x-offline-x86_64.iso.000"),
        Some("cc")
    );
    assert_eq!(expected_sum(sums, "other"), None);
    let good =
        format!("[GNUPG:] GOODSIG X\n[GNUPG:] VALIDSIG SUB 2026 0 4 0 1 10 00 {BUILD_KEY_FPR}\n");
    assert!(signature_ok(&good));
    assert!(!signature_ok(
        "[GNUPG:] GOODSIG X\n[GNUPG:] VALIDSIG SUB 2026 0 4 0 1 10 00 0000\n"
    ));
    assert!(!signature_ok("[GNUPG:] BADSIG X\n"));
    assert_eq!(part_start(1874591744), 3661824);
    assert_eq!(part_mib(0), 64);
    assert_eq!(part_mib(100 << 20), 132);
    let api = r#"{"tag_name":"v1","assets":[{"name":"SHA256SUMS","browser_download_url":"https://x/S"}]}"#;
    assert_eq!(
        release_assets(api),
        vec![("SHA256SUMS".to_string(), "https://x/S".to_string())]
    );
}

#[test]
fn embedded_build_key_matches_the_keyring_package() {
    let pkg = include_str!("../../../../../pkgbuilds/samurai-keyring/build-key.txt");
    assert_eq!(super::prep::BUILD_KEY, pkg);
}

#[test]
fn prep_refuses_dangerous_targets() {
    use super::prep::*;
    let l = "PATH=\"/dev/sda\" TYPE=\"disk\" SIZE=\"500000000000\" RM=\"0\" TRAN=\"sata\" MOUNTPOINTS=\"\" MODEL=\"SSD\" PKNAME=\"\"\nPATH=\"/dev/sda1\" TYPE=\"part\" SIZE=\"1\" RM=\"0\" TRAN=\"\" MOUNTPOINTS=\"/\" MODEL=\"\" PKNAME=\"sda\"\nPATH=\"/dev/sdb\" TYPE=\"disk\" SIZE=\"16000000000\" RM=\"1\" TRAN=\"usb\" MOUNTPOINTS=\"\" MODEL=\"Stick\" PKNAME=\"\"\n";
    let sda = device_from_lsblk(l, "/dev/sda").unwrap();
    assert!(refuse(&sda, 1, true).unwrap().contains("mounted"));
    let sdb = device_from_lsblk(l, "/dev/sdb").unwrap();
    assert_eq!(refuse(&sdb, 2_000_000_000, false), None);
    assert!(refuse(&sdb, 20_000_000_000, false)
        .unwrap()
        .contains("too small"));
    assert!(
        device_from_lsblk(l, "/dev/sda1").is_none(),
        "a partition is never a target"
    );
    let mut fixed = sdb.clone();
    fixed.removable = false;
    fixed.tran = "nvme".into();
    assert!(refuse(&fixed, 1, false).is_some());
    assert_eq!(refuse(&fixed, 1, true), None);
    // the wizard's disk list: fixed disks never appear, a stick carries its refusal
    let devs = devices_from_lsblk(l);
    assert_eq!(devs.len(), 2);
    let j = disks_to_json(&devs, 2_000_000_000);
    assert!(
        !j.contains("/dev/sda\"") && j.contains("\"/dev/sdb\"") && j.contains("\"refused\": null")
    );
    assert!(disks_to_json(&devs, 20_000_000_000).contains("too small"));
    assert!(j.contains("\"model\": \"Stick\""));
}

#[test]
fn offline_manifest_from_an_old_root() {
    let d = tdir("oldroot");
    for (f, body) in [
        (
            "etc/os-release",
            "ID=garuda\nPRETTY_NAME=\"Garuda Linux\"\n",
        ),
        ("var/lib/systemd/linger/g", ""),
        ("etc/hostname", "stealth-dragon\n"),
        ("etc/passwd", "g:x:1000:1000::/home/g:/usr/bin/fish\n"),
        ("etc/ssh/ssh_host_ed25519_key", "k"),
        ("etc/ssh/ssh_host_ed25519_key.pub", "p"),
        ("var/lib/tailscale/tailscaled.state", "{}"),
        ("etc/systemd/system/oobabooga.service", "[Service]\n"),
        ("etc/machine-id", "abc\n"),
    ] {
        let p = d.join(f);
        std::fs::create_dir_all(p.parent().unwrap()).unwrap();
        std::fs::write(p, body).unwrap();
    }
    std::fs::create_dir_all(d.join("etc/systemd/system/comfyui.service.d")).unwrap();
    let text = super::offline::manifest(&d, &[], true);
    let m = import::Manifest::parse(&text).expect("valid manifest");
    let sel = m.selected();
    assert!(
        sel.contains(&"identity.tailscale".to_string())
            && sel.contains(&"identity.machine-id".to_string())
    );
    assert_eq!(
        m.copied("identity.tailscale"),
        vec!["/var/lib/tailscale/tailscaled.state"]
    );
    assert!(m
        .copied("identity.ssh-host-keys")
        .contains(&"/etc/ssh/ssh_host_ed25519_key".to_string()));
    assert_eq!(
        m.copied("services.system-custom"),
        vec![
            "/etc/systemd/system/comfyui.service.d",
            "/etc/systemd/system/oobabooga.service"
        ]
    );
    assert!(
        !sel.iter().any(|s| s.starts_with("apps.")),
        "home stays in place: no home items"
    );
    let no_mid = super::offline::manifest(&d, &[], false);
    assert!(!import::Manifest::parse(&no_mid)
        .unwrap()
        .selected()
        .contains(&"identity.machine-id".to_string()));
    // linger was only scanned on the live system, so a same-disk migration never applied it
    let linger = super::offline::manifest(&d, &["identity.linger".to_string()], false);
    assert!(linger.contains("/var/lib/systemd/linger/g"));
    std::fs::remove_dir_all(&d).unwrap();
}

#[test]
fn old_system_way_back() {
    use super::oldsys::*;
    let r = parse_renames("@=@old-garuda,@log=@old-garuda_log,bad=x");
    assert_eq!(
        r,
        vec![
            ("@".into(), "@old-garuda".into()),
            ("@log".into(), "@old-garuda_log".into())
        ]
    );
    let fstab = "# c\nUUID=x / btrfs subvol=/@,noatime 0 0\nUUID=x /home btrfs subvol=/@home,noatime 0 0\nUUID=x /var/log btrfs subvol=@log 0 0\n";
    let m = map_fstab(fstab, &r);
    assert!(
        m.contains("subvol=/@old-garuda,noatime")
            && m.contains("subvol=/@home,")
            && m.contains("subvol=@old-garuda_log")
    );
    assert_eq!(
        old_cmdline("GRUB_CMDLINE_LINUX_DEFAULT='quiet splash rootflags=subvol=@ ibt=off'\n"),
        "quiet splash ibt=off"
    );
    let k = old_kernels(
        &[
            "vmlinuz-linux-garuda",
            "initramfs-linux-garuda.img",
            "vmlinuz-linux-cachyos",
            "amd-ucode.img",
        ]
        .map(String::from),
    );
    assert_eq!(
        k,
        vec![OldKernel {
            name: "linux-garuda".into(),
            initramfs: "initramfs-linux-garuda.img".into()
        }]
    );
    let b = entry_block(
        "Garuda Linux",
        &k[0],
        "old-garuda",
        &["amd-ucode.img".into()],
        "U",
        "@old-garuda",
        "quiet",
    );
    assert!(b.starts_with("/Old system: Garuda Linux (linux-garuda)\n"));
    assert!(b.contains("cmdline: root=UUID=U rw rootflags=subvol=@old-garuda quiet"));
    assert!(
        b.find("amd-ucode").unwrap() < b.find("initramfs-linux-garuda").unwrap(),
        "microcode first"
    );
    let conf = "timeout: 3\n\n/Samurai OS (linux)\n    path: boot():/vmlinuz-linux\n";
    let once = with_old_entries(conf, std::slice::from_ref(&b));
    assert!(
        once.starts_with("timeout: 3\n\n/Samurai OS"),
        "Samurai stays first"
    );
    assert_eq!(
        with_old_entries(&once, std::slice::from_ref(&b)),
        once,
        "idempotent"
    );
    let back = rollback_conf(&once, "@old-garuda");
    assert!(back.starts_with("timeout: 3\n\n/Old system"), "{back}");
    assert!(back.contains("rootflags=subvol=@ quiet") && back.contains("/Samurai OS (linux)"));
    let steps = rollback_plan(
        &r,
        &["@", "@log", "@home", "@old-garuda", "@old-garuda_log"].map(String::from),
    )
    .unwrap();
    assert_eq!(
        steps,
        vec![
            ("@".into(), "@samurai-rolled-back".into()),
            ("@log".into(), "@samurai-rolled-back_log".into()),
            ("@old-garuda".into(), "@".into()),
            ("@old-garuda_log".into(), "@log".into())
        ]
    );
    assert!(rollback_plan(&r, &["@".to_string()]).is_err());
    let f = drop_missing(
        "UUID=a / btrfs x 0 0\nUUID=gone none swap defaults 0 0\ntmpfs /tmp tmpfs d 0 0\n",
        &|s| s != "UUID=gone",
    );
    assert_eq!(f, "UUID=a / btrfs x 0 0\n# removed by the Samurai OS migration (device gone): UUID=gone none swap defaults 0 0\ntmpfs /tmp tmpfs d 0 0\n");
}

#[test]
fn exclusion_moves_aside_never_deletes() {
    let d = tdir("exclude");
    let me = format!(
        "{}",
        std::fs::metadata(&d)
            .map(|m| std::os::unix::fs::MetadataExt::uid(&m))
            .unwrap()
    );
    std::fs::create_dir_all(d.join("etc")).unwrap();
    std::fs::write(
        d.join("etc/passwd"),
        format!("g:x:{}:{}::/home/g:/bin/fish\n", 1000, 1000),
    )
    .unwrap();
    let h = d.join("home/g");
    std::fs::create_dir_all(h.join(".config/systemd/user/default.target.wants")).unwrap();
    std::fs::create_dir_all(h.join(".openclaw/client")).unwrap();
    std::fs::write(h.join(".openclaw/client/credentials.sqlite"), "id").unwrap();
    std::fs::write(
        h.join(".config/systemd/user/openclaw-node.service"),
        "[Service]",
    )
    .unwrap();
    std::os::unix::fs::symlink(
        "../openclaw-node.service",
        h.join(".config/systemd/user/default.target.wants/openclaw-node.service"),
    )
    .unwrap();
    std::fs::write(h.join(".config/systemd/user/comfyui.service"), "[Service]").unwrap();
    let dry = import::exclude(&d, "openclaw-node", true);
    assert!(
        matches!(dry, import::Outcome::Applied(ref t) if t.starts_with("would move 3")),
        "{dry:?}"
    );
    assert!(h.join(".openclaw").exists());
    let o = import::exclude(&d, "openclaw-node", false);
    assert!(matches!(o, import::Outcome::Applied(_)), "{o:?}");
    let ex = h.join(".local/share/samurai-migrate/excluded/openclaw-node");
    assert_eq!(
        std::fs::read_to_string(ex.join("home/.openclaw/client/credentials.sqlite")).unwrap(),
        "id"
    );
    assert!(ex.join("systemd-user/openclaw-node.service").exists());
    assert!(
        !h.join(".openclaw").exists()
            && !h
                .join(".config/systemd/user/default.target.wants/openclaw-node.service")
                .exists()
    );
    assert!(
        h.join(".config/systemd/user/comfyui.service").exists(),
        "other units untouched"
    );
    assert!(matches!(
        import::exclude(&d, "openclaw-node", false),
        import::Outcome::Already(_)
    ));
    let _ = me;
    std::fs::remove_dir_all(&d).unwrap();
}

#[test]
fn defaults_samba_syncthing() {
    let mime = "[Added Associations]\nx-scheme-handler/https=chromium.desktop;\n[Default Applications]\nx-scheme-handler/http=brave-browser.desktop;\nx-scheme-handler/https=firefox.desktop;\n";
    assert_eq!(
        default_browser(mime, "").as_deref(),
        Some("firefox.desktop")
    );
    assert_eq!(
        default_browser(
            "",
            "[General]\nBrowserApplication=!vivaldi-stable.desktop\n"
        )
        .as_deref(),
        Some("vivaldi-stable.desktop")
    );
    assert_eq!(default_browser("", ""), None);
    assert_eq!(browser_catalog_id("firefox.desktop"), Some("firefox"));
    assert_eq!(browser_catalog_id("brave-browser.desktop"), Some("brave"));
    assert_eq!(browser_catalog_id("weird.desktop"), None);
    let smb = "[global]\n workgroup = WG\n[homes]\n path = /home\n[media]\n path = /home/g/Media\n; path = /nope\n[Games]\npath=/mnt/games\n";
    assert_eq!(
        samba_shares(smb),
        vec![
            ("media".to_string(), "/home/g/Media".to_string()),
            ("Games".to_string(), "/mnt/games".to_string())
        ]
    );
    let xml = r#"<configuration><folder id="a" label="x" path="/home/g/Sync" type="sendreceive"></folder><folder path="/srv/a&amp;b" id="b"></folder></configuration>"#;
    assert_eq!(syncthing_folders(xml), vec!["/home/g/Sync", "/srv/a&b"]);
}

#[test]
fn stick_tools_are_checked_before_writing() {
    use super::prep::missing_tools;
    assert_eq!(missing_tools(&|_| true), "");
    let m = missing_tools(&|p| p != "mkfs.fat" && p != "mcopy");
    assert!(m.starts_with("missing mkfs.fat, mcopy:"), "{m}");
    assert!(
        m.contains("pacman -S dosfstools mtools") && m.contains("nothing was written"),
        "{m}"
    );
}

#[test]
fn leftover_finds_unowned_state_grouped() {
    use super::leftover;
    let d = std::env::temp_dir().join(format!("mig-leftover-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&d);
    let files = [
        "opt/myapp/bin/run", // wholly unowned app: one entry
        "opt/myapp/lib/x.so",
        "opt/pkgapp/owned", // a package's /opt dir with one extra file
        "opt/pkgapp/extra.conf",
        "usr/local/bin/tool",
        "usr/local/bin/samurai",   // our own command: never carried
        "etc/myservice.conf",      // new /etc file nobody owns
        "etc/pacman.conf",         // owned
        "etc/pacman.d/mirrorlist", // regenerated
        "var/lib/myservice/db.sqlite",
        "var/lib/pacman/local/x",
        "var/lib/docker/image/x",
        "var/lib/docker/volumes/db/_data/f",
        "var/lib/foo-cache/blob",
        "usr/lib/systemd/system/mine.service",
    ];
    for f in files {
        let p = d.join(f);
        std::fs::create_dir_all(p.parent().unwrap()).unwrap();
        std::fs::write(&p, vec![b'x'; 2048]).unwrap();
    }
    let ql = "pacman /etc/pacman.conf\npkgapp /opt/pkgapp/\npkgapp /opt/pkgapp/owned\nfs /usr/local/bin/\nfs /etc/\nfs /opt/\nfs /var/lib/\ndocker /var/lib/docker/\n";
    let found = leftover::find(&d, ql);
    let paths: Vec<&str> = found.paths.iter().map(|(p, _)| p.as_str()).collect();
    assert!(paths.contains(&"/opt/myapp"), "{paths:?}");
    assert!(paths.contains(&"/opt/pkgapp/extra.conf"));
    assert!(!paths.iter().any(|p| p.starts_with("/opt/pkgapp/owned")));
    assert!(paths.contains(&"/usr/local/bin/tool"));
    assert!(!paths.contains(&"/usr/local/bin/samurai"));
    assert!(paths.contains(&"/etc/myservice.conf"));
    assert!(!paths.iter().any(|p| p.starts_with("/etc/pacman")));
    assert!(paths.contains(&"/var/lib/myservice"));
    assert!(!paths.iter().any(|p| p.starts_with("/var/lib/pacman")));
    let items = leftover::items(&found);
    let get = |id: &str| items.iter().find(|i| i.id == id);
    assert_eq!(get("leftover.opt.myapp").unwrap().bytes, Some(4096));
    assert!(get("leftover.var-lib.myservice").unwrap().default_on);
    assert!(!get("leftover.var-lib.foo-cache").unwrap().default_on);
    assert!(get("leftover.units").is_some() && get("leftover.etc").is_some());
    // container layers are never copied: they stay in the old root, named in one info row;
    // volumes are copied
    let dv = get("leftover.var-lib.docker").unwrap();
    assert!(dv
        .paths
        .iter()
        .all(|p| p.starts_with("/var/lib/docker/volumes")));
    let stays = get("leftover.stays").unwrap();
    assert!(stays
        .detail
        .iter()
        .any(|d| d.starts_with("/var/lib/docker")));
    assert!(!stays.default_on || stays.how == How::Info);
    let _ = std::fs::remove_dir_all(&d);
}

#[test]
fn leftover_hides_tiny_empty_and_orphaned_state() {
    use super::leftover;
    let d = std::env::temp_dir().join(format!("mig-hidden-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&d);
    for (f, n) in [
        ("var/lib/real/db", 4096usize),
        ("var/lib/stub/x", 1),
        ("var/lib/waydroid/data", 4096),
        ("var/lib/iwd/net.psk", 4096),
        ("opt/tiny/x", 861),
    ] {
        let p = d.join(f);
        std::fs::create_dir_all(p.parent().unwrap()).unwrap();
        std::fs::write(&p, vec![b'x'; n]).unwrap();
    }
    std::fs::create_dir_all(d.join("var/lib/emptydir")).unwrap();
    let found = leftover::find(&d, "fs /var/lib/\nfs /opt/\nsomepkg /usr/bin/x\n");
    let paths: Vec<&str> = found.paths.iter().map(|(p, _)| p.as_str()).collect();
    assert_eq!(paths, vec!["/var/lib/real"], "{paths:?}");
    let hidden = found.dropped.join("\n");
    assert!(
        hidden.contains("/var/lib/stub") && hidden.contains("/var/lib/emptydir"),
        "{hidden}"
    );
    assert!(
        hidden.contains("waydroid") && hidden.contains("/opt/tiny"),
        "{hidden}"
    );
    assert!(
        !hidden.contains("iwd"),
        "iwd is skipped, not hidden: {hidden}"
    );
    let items = leftover::items(&found);
    assert!(items.iter().any(|i| i.id == "leftover.hidden"));
    let _ = std::fs::remove_dir_all(&d);
}

#[test]
fn leftover_keeps_tiny_state_named_by_a_custom_unit() {
    use super::leftover;
    let d = std::env::temp_dir().join(format!("mig-unitkeep-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&d);
    for (f, body) in [
        ("var/lib/mine/state.db", "x".to_string()),
        ("var/lib/stub/x", "x".to_string()),
        (
            "etc/systemd/system/mine.service",
            "[Service]\nExecStart=/bin/true\nStateDirectory=x\nReadWritePaths=/var/lib/mine\n"
                .to_string(),
        ),
    ] {
        let p = d.join(f);
        std::fs::create_dir_all(p.parent().unwrap()).unwrap();
        std::fs::write(&p, body).unwrap();
    }
    let found = leftover::find(&d, "fs /var/lib/\nsomepkg /usr/bin/x\n");
    let paths: Vec<&str> = found.paths.iter().map(|(p, _)| p.as_str()).collect();
    assert!(paths.contains(&"/var/lib/mine"), "{paths:?}");
    assert!(!paths.contains(&"/var/lib/stub"), "{paths:?}");
    let _ = std::fs::remove_dir_all(&d);
}

// ---------------------------------------------------------------- wizard detail (apps.rs)

fn scratch(name: &str) -> std::path::PathBuf {
    let d = std::env::temp_dir().join(format!("mig-{name}-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&d);
    std::fs::create_dir_all(&d).unwrap();
    d
}

#[test]
fn venv_summary_names_python_and_key_packages() {
    let d = scratch("venv");
    let sp = d.join("lib/python3.12/site-packages");
    for p in [
        "torch-2.8.0.dist-info",
        "numpy-2.1.0.dist-info",
        "xformers-0.0.30.dist-info",
    ] {
        std::fs::create_dir_all(sp.join(p)).unwrap();
    }
    std::fs::write(d.join("pyvenv.cfg"), "home = /usr/bin\nversion = 3.12.7\n").unwrap();
    let s = super::apps::venv_summary(&d);
    assert_eq!(
        s,
        "Python 3.12.7, 3 packages (torch 2.8.0, xformers 0.0.30)"
    );
    let _ = std::fs::remove_dir_all(&d);
}

#[test]
fn cli_tools_and_chat_apps_are_listed_by_name() {
    let home = scratch("clihome");
    for p in [".local/bin/yt-dlp", ".cargo/bin/ripgrep"] {
        std::fs::create_dir_all(home.join(p).parent().unwrap()).unwrap();
        std::fs::write(home.join(p), "").unwrap();
    }
    std::fs::create_dir_all(home.join(".local/share/pipx/venvs/httpie")).unwrap();
    std::fs::create_dir_all(home.join(".config/vesktop")).unwrap();
    std::fs::create_dir_all(home.join(".var/app/org.signal.Signal")).unwrap();
    let mut inv = Inventory::default();
    super::apps::cli_tools(&home, false, &mut inv);
    super::apps::chat_apps(&home, false, &mut inv);
    // one item per source, one part per tool
    let cli = inv
        .items
        .iter()
        .find(|i| i.id == "apps.cli-local-bin")
        .unwrap();
    assert_eq!(cli.how, How::Keep);
    assert_eq!(cli.parts[0].label, "yt-dlp");
    assert_eq!(
        cli.parts[0].entry,
        home.join(".local/bin/yt-dlp").display().to_string()
    );
    let cargo = inv
        .items
        .iter()
        .find(|i| i.id == "apps.cli-cargo-install")
        .unwrap();
    assert_eq!(cargo.parts[0].label, "ripgrep");
    let pipx = inv.items.iter().find(|i| i.id == "apps.cli-pipx").unwrap();
    assert_eq!(pipx.parts[0].label, "httpie");
    // one item per chat app, its folders are the parts
    let vesk = inv
        .items
        .iter()
        .find(|i| i.id == "apps.chat-vesktop-discord")
        .unwrap();
    assert_eq!(vesk.how, How::Copy);
    assert_eq!(vesk.parts[0].label, "~/.config/vesktop");
    assert_eq!(
        vesk.paths,
        vec![home.join(".config/vesktop").display().to_string()]
    );
    let sig = inv
        .items
        .iter()
        .find(|i| i.id == "apps.chat-signal")
        .unwrap();
    assert_eq!(sig.parts[0].group, "Flatpak data");
    let _ = std::fs::remove_dir_all(&home);
}

#[test]
fn unit_summary_shows_description_and_command() {
    let d = scratch("pt-units");
    let u = d.join("comfyui.service");
    std::fs::write(
        &u,
        "[Unit]\nDescription=ComfyUI server\n[Service]\nExecStart=-%h/ComfyUI/venv/bin/python main.py --port 8188\n",
    )
    .unwrap();
    assert_eq!(
        super::scan::unit_summary(&u),
        "comfyui.service \u{2014} ComfyUI server \u{2014} runs: %h/ComfyUI/venv/bin/python main.py --port 8188"
    );
    let dropin = d.join("tailscaled.service.d");
    std::fs::create_dir_all(&dropin).unwrap();
    std::fs::write(dropin.join("override.conf"), "").unwrap();
    assert_eq!(
        super::scan::unit_summary(&dropin),
        "tailscaled.service \u{2014} override of the packaged unit (override.conf)"
    );
    let _ = std::fs::remove_dir_all(&d);
}

// ------------------------------------------------------------ conflict check + entry omit

#[test]
fn conflicts_classify_paths() {
    use super::conflicts::{classify, Level};
    let lv = |id: &str, e: &str| classify(id, e).map(|f| (f.level, f.area));
    let etc = "config.etc-modified";
    assert_eq!(
        lv(etc, "/etc/pipewire/pipewire.conf"),
        Some((Level::Base, "audio"))
    );
    assert_eq!(lv(etc, "/etc/wireplumber"), Some((Level::Base, "audio")));
    assert_eq!(lv(etc, "/etc/asound.conf"), Some((Level::Base, "audio")));
    // a sibling name is not "below" the rule's path
    assert_eq!(lv(etc, "/etc/pipewire-extra.conf"), None);
    assert_eq!(
        lv(etc, "/etc/sddm.conf.d/kde_settings.conf"),
        Some((Level::Base, "display"))
    );
    assert_eq!(
        lv(etc, "/etc/lightdm/lightdm.conf"),
        Some((Level::Conflict, "display"))
    );
    assert_eq!(
        lv(etc, "/etc/X11/xorg.conf.d/20-nvidia.conf"),
        Some((Level::Base, "gpu"))
    );
    assert_eq!(
        lv(etc, "/etc/X11/xorg.conf.d/00-keyboard.conf"),
        Some((Level::Review, "display"))
    );
    assert_eq!(
        lv(etc, "/etc/modprobe.d/nvidia.conf"),
        Some((Level::Base, "gpu"))
    );
    assert_eq!(
        lv(etc, "/etc/modprobe.d/blacklist.conf"),
        Some((Level::Review, "boot"))
    );
    assert_eq!(
        lv(etc, "/etc/NetworkManager/conf.d/wifi_backend.conf"),
        Some((Level::Base, "network"))
    );
    assert_eq!(lv(etc, "/etc/tlp.conf"), Some((Level::Conflict, "power")));
    assert_eq!(
        lv(etc, "/etc/systemd/journald.conf"),
        Some((Level::Base, "systemd"))
    );
    assert_eq!(
        lv(etc, "/etc/systemd/logind.conf"),
        Some((Level::Review, "systemd"))
    );
    assert_eq!(
        lv(etc, "/etc/ufw/ufw.conf"),
        Some((Level::Conflict, "firewall"))
    );
    assert_eq!(lv(etc, "/etc/sudoers"), Some((Level::Review, "security")));
    // ETC_NEVER files say "never taken over"
    assert_eq!(lv(etc, "/etc/hostname"), Some((Level::Base, "distro")));
    // a unit override in /etc/systemd/system is judged by its unit
    assert_eq!(
        lv(
            "services.system-custom",
            "/etc/systemd/system/tlp.service.d"
        ),
        Some((Level::Conflict, "power"))
    );
    // plain user files and unflagged items
    assert_eq!(lv(etc, "/etc/samba/smb.conf"), None);
    assert_eq!(
        lv("identity.ssh-host-keys", "/etc/ssh/ssh_host_ed25519_key"),
        None
    );
    assert_eq!(
        lv(
            "config.networkmanager",
            "/etc/NetworkManager/system-connections/x"
        ),
        None
    );
}

#[test]
fn conflicts_classify_units() {
    use super::conflicts::{classify, Level};
    let lv = |u: &str| classify("services.system-enabled", u).map(|f| f.level);
    assert_eq!(lv("pulseaudio.service"), Some(Level::Conflict));
    assert_eq!(lv("sddm.service"), Some(Level::Base));
    assert_eq!(lv("lightdm.service"), Some(Level::Conflict));
    assert_eq!(lv("NetworkManager.service"), Some(Level::Base));
    assert_eq!(lv("NetworkManager-dispatcher.service"), Some(Level::Base));
    assert_eq!(lv("iwd.service"), Some(Level::Conflict));
    assert_eq!(lv("tlp.service"), Some(Level::Conflict));
    assert_eq!(lv("firewalld.service"), Some(Level::Base));
    assert_eq!(lv("ufw.service"), Some(Level::Conflict));
    assert_eq!(lv("ananicy-cpp.service"), Some(Level::Base));
    assert_eq!(lv("earlyoom.service"), Some(Level::Conflict));
    assert_eq!(lv("thermald.service"), Some(Level::Review));
    // `ly` must not swallow other names
    assert_eq!(lv("lyrics.service"), None);
    // the import's own skip list shows as base
    assert_eq!(lv("systemd-timesyncd.service"), Some(Level::Base));
    assert_eq!(lv("garuda-update.timer"), Some(Level::Base));
    assert_eq!(lv("docker.service"), None);
    assert_eq!(lv("tailscaled.service"), None);
}

#[test]
fn conflicts_home_item() {
    let d = std::env::temp_dir().join(format!("samurai-home-flags-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&d);
    std::fs::create_dir_all(d.join(".config/wireplumber")).unwrap();
    std::fs::write(d.join(".asoundrc"), "x").unwrap();
    let it = super::conflicts::home_item(&d).expect("item");
    assert_eq!(it.id, "home.base-overrides");
    assert_eq!(it.how, How::Info);
    assert_eq!(it.flags.len(), 2);
    let empty = d.join("empty");
    std::fs::create_dir_all(&empty).unwrap();
    assert!(super::conflicts::home_item(&empty).is_none());
    let _ = std::fs::remove_dir_all(&d);
}

fn flagged_inventory() -> Inventory {
    let mut etc = Item::new("config.etc-modified", "config", "etc", How::Copy);
    etc.paths = vec![
        "/etc/pipewire/pipewire.conf".into(),
        "/etc/samba/smb.conf".into(),
        "/etc/sudoers".into(),
    ];
    let mut en = Item::new("services.system-enabled", "services", "units", How::Copy);
    en.detail = vec!["tlp.service".into(), "docker.service".into()];
    let mut inv = Inventory {
        items: vec![etc, en],
        ..Default::default()
    };
    super::conflicts::flag_items(&mut inv.items);
    inv
}

#[test]
fn answers_omit_defaults_and_choices() {
    use super::answers::*;
    let inv = flagged_inventory();
    let mut a = defaults(&inv);
    assert_eq!(
        a.omit,
        vec![
            "config.etc-modified:/etc/pipewire/pipewire.conf".to_string(),
            "services.system-enabled:tlp.service".to_string()
        ]
    );
    // json carries flags with their keys
    let j = item_json(&inv.items[0]);
    assert!(
        j.contains("\"key\":\"config.etc-modified:/etc/pipewire/pipewire.conf\""),
        "{j}"
    );
    assert!(j.contains("\"level\":\"review\""), "{j}");
    let c = Choices {
        keep_entry: vec!["services.system-enabled:tlp.service".into()],
        omit: vec!["config.etc-modified:/etc/a,b.conf".into()],
        ..Default::default()
    };
    apply(&mut a, &c).unwrap();
    assert_eq!(
        a.omit,
        vec![
            "config.etc-modified:/etc/pipewire/pipewire.conf".to_string(),
            "config.etc-modified:/etc/a,b.conf".to_string()
        ]
    );
    let t = to_toml(&a);
    assert!(
        t.contains("omit = [\"config.etc-modified:/etc/pipewire/pipewire.conf\", \"config.etc-modified:/etc/a,b.conf\"]"),
        "{t}"
    );
    let bad = Choices {
        omit: vec!["nocolon".into()],
        ..Default::default()
    };
    assert!(apply(&mut a, &bad).is_err());
    let nl = Choices {
        omit: vec!["a:b\nc".into()],
        ..Default::default()
    };
    assert!(apply(&mut a, &nl).is_err());
}

#[test]
fn cli_omit_is_repeatable_and_never_comma_split() {
    let args: Vec<String> = [
        "answers",
        "--omit",
        "config.etc-modified:/etc/a,b",
        "--omit",
        "x:y",
        "--keep-entry",
        "s:t",
    ]
    .iter()
    .map(|s| s.to_string())
    .collect();
    match super::parse_args(&args).unwrap() {
        super::Cmd::Answers { choices, .. } => {
            assert_eq!(
                choices.omit,
                vec!["config.etc-modified:/etc/a,b".to_string(), "x:y".into()]
            );
            assert_eq!(choices.keep_entry, vec!["s:t".to_string()]);
        }
        o => panic!("{o:?}"),
    }
    let imp: Vec<String> = [
        "import",
        "--from-root",
        "/old",
        "--omit",
        "a:b",
        "--omit",
        "c:d",
    ]
    .iter()
    .map(|s| s.to_string())
    .collect();
    match super::parse_args(&imp).unwrap() {
        super::Cmd::Import(o) => assert_eq!(o.omit, vec!["a:b".to_string(), "c:d".into()]),
        o => panic!("{o:?}"),
    }
    let bad: Vec<String> = ["answers", "--omit", "nocolon"]
        .iter()
        .map(|s| s.to_string())
        .collect();
    assert!(super::parse_args(&bad).is_err());
}

#[test]
fn manifest_omit_filters_copied_and_units() {
    let inv = flagged_inventory();
    let plan = bundle::Plan {
        items: vec![
            (
                "config.etc-modified".into(),
                vec![
                    "/etc/pipewire/pipewire.conf".into(),
                    "/etc/samba/smb.conf".into(),
                ],
                vec![],
            ),
            ("services.system-enabled".into(), vec![], vec![]),
        ],
    };
    let omit = vec!["services.system-enabled:tlp.service".to_string()];
    let text = bundle::manifest_json(&inv, &plan, &[], &omit, "now");
    let m = import::Manifest::parse(&text)
        .unwrap()
        .with_omit(&["config.etc-modified:/etc/pipewire".to_string()]);
    // a directory key leaves everything below it out
    assert_eq!(
        m.copied("config.etc-modified"),
        vec!["/etc/samba/smb.conf".to_string()]
    );
    assert_eq!(
        m.item_detail("services.system-enabled"),
        vec!["docker.service".to_string()]
    );
    // another item's same-named entry is untouched
    assert!(!bundle::omitted(
        &omit,
        "services.user-enabled",
        "tlp.service"
    ));
}

#[test]
fn export_plan_honours_omit() {
    let d = std::env::temp_dir().join(format!("samurai-plan-omit-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&d);
    std::fs::create_dir_all(&d).unwrap();
    let (a, b) = (d.join("a.conf"), d.join("b.conf"));
    std::fs::write(&a, "1").unwrap();
    std::fs::write(&b, "2").unwrap();
    let mut it = Item::new("config.etc-modified", "config", "etc", How::Copy);
    it.paths = vec![a.display().to_string(), b.display().to_string()];
    let inv = Inventory {
        items: vec![it],
        ..Default::default()
    };
    let opts = bundle::ExportOpts {
        out: "/x".into(),
        only: vec![],
        skip: vec![],
        keep: vec![],
        encrypt: bundle::Encrypt::Passphrase,
        dry_run: true,
        omit: vec![format!("config.etc-modified:{}", a.display())],
    };
    let p = bundle::plan(&inv, &opts, &d);
    assert_eq!(p.items[0].1, vec![b.display().to_string()]);
    let _ = std::fs::remove_dir_all(&d);
}

fn ctx_for(home: &std::path::Path) -> super::scan::Ctx {
    super::scan::Ctx {
        home: home.to_path_buf(),
        user: "t".into(),
        sizes: false,
    }
}

fn touch(p: &std::path::Path) {
    std::fs::create_dir_all(p.parent().unwrap()).unwrap();
    std::fs::write(p, "x").unwrap();
}

#[test]
fn dotfiles_are_listed_per_folder_and_other_owners_keep_theirs() {
    let home = scratch("pt-dots");
    for f in [
        ".config/kitty/kitty.conf",
        ".config/pipewire/pipewire.conf",
        ".config/discord/Local Storage/x",
        ".config/autostart/a.desktop",
        ".config/systemd/user/x.service",
        ".config/systemd/other/y",
        ".local/share/fonts/f.ttf",
        ".local/share/plasma/plasmoids/p/metadata.json",
        ".local/share/plasma/desktoptheme/t/metadata.json",
        ".local/share/nvim/shada",
    ] {
        touch(&home.join(f));
    }
    let rel: Vec<String> = super::scan::dotfile_paths(&home)
        .iter()
        .map(|p| p.strip_prefix(&home).unwrap().display().to_string())
        .collect();
    for want in [
        ".config/kitty",
        ".config/pipewire",
        ".config/systemd/other",
        ".local/share/plasma/plasmoids",
        ".local/share/nvim",
    ] {
        assert!(rel.contains(&want.to_string()), "{want} missing in {rel:?}");
    }
    for gone in [
        ".config/discord",
        ".config/autostart",
        ".config/systemd",
        ".config/systemd/user",
        ".local/share/fonts",
        ".local/share/plasma/desktoptheme",
    ] {
        assert!(
            !rel.contains(&gone.to_string()),
            "{gone} must belong to another item"
        );
    }
    let parts = super::parts::dotfile_parts(&ctx_for(&home), &super::scan::dotfile_paths(&home));
    let pw = parts
        .iter()
        .find(|p| p.label == "~/.config/pipewire")
        .unwrap();
    assert!(pw.note.contains("kept whole"), "{}", pw.note);
    assert_eq!(pw.group, "~/.config");
    assert_eq!(
        parts
            .iter()
            .find(|p| p.label == "~/.local/share/nvim")
            .unwrap()
            .group,
        "~/.local/share"
    );
    let _ = std::fs::remove_dir_all(&home);
}

#[test]
fn one_path_one_decision_across_user_items_but_not_etc() {
    let omit = vec!["apps.chat-discord:/home/g/.config/discord".to_string()];
    assert!(bundle::omitted(
        &omit,
        "apps.dotfiles",
        "/home/g/.config/discord"
    ));
    assert!(bundle::omitted(
        &omit,
        "apps.dotfiles",
        "/home/g/.config/discord/x/y"
    ));
    assert!(!bundle::omitted(
        &omit,
        "apps.dotfiles",
        "/home/g/.config/discord2"
    ));
    // /etc items and identity keep their own keys
    assert!(!bundle::omitted(
        &omit,
        "config.etc-modified",
        "/home/g/.config/discord"
    ));
    let etc = vec!["config.etc-modified:/etc/hosts".to_string()];
    assert!(!bundle::omitted(&etc, "leftover.etc-x", "/etc/hosts"));
    // names (no slash) never cross items
    let name = vec!["apps.cli-pipx:pip:foo".to_string()];
    assert!(bundle::omitted(&name, "apps.cli-pipx", "pip:foo"));
    assert!(!bundle::omitted(&name, "apps.cli-cargo", "pip:foo"));
}

#[test]
fn set_parts_makes_a_copy_item_carry_exactly_its_parts() {
    let mut it = Item::new("identity.user-ssh", "identity", "ssh", How::Copy);
    it.paths = vec!["/home/g/.ssh".into()];
    it.set_parts(vec![
        Part::new("/home/g/.ssh/id_ed25519", "id", "private keys"),
        Part::new("/home/g/.ssh/config", "config", "config and access"),
    ]);
    assert_eq!(
        it.paths,
        vec!["/home/g/.ssh/id_ed25519", "/home/g/.ssh/config"]
    );
    // no parts found (unreadable folder): the item keeps its folder path
    let mut it = Item::new("config.networkmanager", "c", "nm", How::Copy);
    it.paths = vec!["/etc/NetworkManager/system-connections".into()];
    it.set_parts(vec![]);
    assert_eq!(it.paths.len(), 1);
    // a Keep item keeps its registered paths
    let mut k = Item::new("apps.steam", "apps", "s", How::Keep);
    k.paths = vec!["/lib".into()];
    k.set_parts(vec![Part::new("/lib/g", "g", "games")]);
    assert_eq!(k.paths, vec!["/lib"]);
    // JSON carries the parts with their omit key
    let j = item_json(&k);
    assert!(
        j.contains("\"parts\":[{\"entry\":\"/lib/g\",\"key\":\"apps.steam:/lib/g\""),
        "{j}"
    );
}

#[test]
fn browser_ssh_and_gnupg_parts() {
    let home = scratch("pt-keys");
    for f in [
        ".mozilla/firefox/abc.default/prefs.js",
        ".mozilla/firefox/def.work/prefs.js",
        ".mozilla/firefox/profiles.ini",
        ".config/chromium/Default/Preferences",
        ".config/chromium/Profile 1/Preferences",
        ".config/chromium/Local State",
        ".ssh/id_ed25519",
        ".ssh/id_ed25519.pub",
        ".ssh/config",
        ".ssh/known_hosts",
        ".gnupg/pubring.kbx",
        ".gnupg/private-keys-v1.d/k.key",
        ".gnupg/S.gpg-agent",
        ".gnupg/gpg.conf",
    ] {
        touch(&home.join(f));
    }
    let ctx = ctx_for(&home);
    let ff = super::parts::browser_parts(&ctx, &home.join(".mozilla/firefox"));
    let profiles: Vec<&str> = ff
        .iter()
        .filter(|p| p.group == "profiles")
        .map(|p| p.label.as_str())
        .collect();
    assert_eq!(profiles, vec!["abc.default", "def.work"]);
    assert!(ff
        .iter()
        .any(|p| p.label == "profiles.ini" && p.group == "browser-wide files"));
    let ch = super::parts::browser_parts(&ctx, &home.join(".config/chromium"));
    assert_eq!(ch.iter().filter(|p| p.group == "profiles").count(), 2);
    let ssh = super::parts::ssh_parts(&home.join(".ssh"), &|_| "SHA256:fp".into());
    let g = |n: &str| {
        ssh.iter()
            .find(|p| p.label.starts_with(n))
            .unwrap()
            .group
            .clone()
    };
    assert_eq!(g("id_ed25519.pub"), "public keys");
    assert!(ssh.iter().any(|p| p.label == "id_ed25519.pub SHA256:fp"));
    assert_eq!(g("config"), "config and access");
    assert_eq!(g("known_hosts"), "known hosts");
    assert_eq!(
        ssh.iter().find(|p| p.label == "id_ed25519").unwrap().group,
        "private keys"
    );
    let gpg = super::parts::gnupg_parts(&ctx, &home.join(".gnupg"));
    assert!(
        gpg.iter().all(|p| !p.label.starts_with("S.")),
        "sockets are never carried"
    );
    assert_eq!(
        gpg.iter()
            .find(|p| p.label == "private-keys-v1.d")
            .unwrap()
            .group,
        "private keys"
    );
    assert_eq!(
        gpg.iter().find(|p| p.label == "gpg.conf").unwrap().group,
        "config"
    );
    let _ = std::fs::remove_dir_all(&home);
}

#[test]
fn comfy_and_steam_parts_never_open_private_dirs() {
    let home = scratch("pt-comfy");
    let dir = home.join("ComfyUI");
    for f in [
        "main.py",
        "comfy/x.py",
        "models/checkpoints/m.safetensors",
        "models/loras/l.safetensors",
        "custom_nodes/node-a/__init__.py",
        "custom_nodes/__pycache__/x",
        "extra_model_paths.yaml",
        "user/default/workflows/secret.json",
        "input/photo.png",
        "output/out.png",
    ] {
        touch(&dir.join(f));
    }
    touch(&home.join("venv/pyvenv.cfg"));
    let unit = home.join(".config/systemd/user/comfy.service");
    touch(&unit);
    let ctx = ctx_for(&home);
    let parts = super::parts::comfy_parts(
        &ctx,
        &dir,
        &[home.join("venv")],
        std::slice::from_ref(&unit),
    );
    let groups: Vec<&str> = parts.iter().map(|p| p.group.as_str()).collect();
    for g in [
        "install folder",
        "Python environment",
        "config",
        "models",
        "custom nodes",
        "service",
    ] {
        assert!(groups.contains(&g), "{g} in {groups:?}");
    }
    assert_eq!(parts.iter().filter(|p| p.group == "models").count(), 2);
    assert_eq!(
        parts.iter().filter(|p| p.group == "custom nodes").count(),
        1
    );
    for p in &parts {
        for private in ["/user", "/input", "/output", "/temp"] {
            assert!(
                !p.entry.contains(&format!("ComfyUI{private}")),
                "{}",
                p.entry
            );
        }
    }
    // steam: a library part and one part per game, grouped by library
    let lib = home.join("SteamLibrary");
    std::fs::create_dir_all(lib.join("steamapps/common/Game One")).unwrap();
    std::fs::write(
        lib.join("steamapps/appmanifest_10.acf"),
        "\"AppState\"\n{\n\t\"name\"\t\t\"Game One\"\n\t\"installdir\"\t\t\"Game One\"\n\t\"SizeOnDisk\"\t\t\"1000\"\n}\n",
    )
    .unwrap();
    let l = lib.display().to_string();
    let sp = super::parts::steam_parts(std::slice::from_ref(&l), &|p| {
        std::fs::read_to_string(p).unwrap_or_default()
    });
    assert_eq!(sp[0].group, "libraries");
    assert_eq!(sp[1].label, "Game One");
    assert_eq!(sp[1].bytes, Some(1000));
    assert_eq!(sp[1].group, format!("games in {l}"));
    // a library left out takes its games with it (path prefix), a single game goes alone
    let omit = vec![format!("apps.steam:{l}")];
    assert!(bundle::omitted(&omit, "apps.steam", &sp[1].entry));
    let one = vec![format!("apps.steam:{}", sp[1].entry)];
    assert!(bundle::omitted(&one, "apps.steam", &sp[1].entry));
    assert!(!bundle::omitted(&one, "apps.steam", &l));
    let _ = std::fs::remove_dir_all(&home);
}

#[test]
fn new_part_items_fonts_themes_autostart() {
    let home = scratch("pt-own");
    for f in [
        ".local/share/fonts/Inter/Inter.ttf",
        ".fonts/old.ttf",
        ".local/share/icons/Papirus/index.theme",
        ".themes/Nord/index.theme",
        ".local/share/color-schemes/Dark.colors",
        ".config/autostart/x.desktop",
    ] {
        touch(&home.join(f));
    }
    std::fs::write(
        home.join(".config/autostart/x.desktop"),
        "[Desktop Entry]\nName=Ex App\n",
    )
    .unwrap();
    let ctx = ctx_for(&home);
    let fonts = super::parts::fonts(&ctx).unwrap();
    assert_eq!(fonts.how, How::Copy);
    assert_eq!(fonts.parts.len(), 2);
    assert_eq!(fonts.paths.len(), 2);
    let themes = super::parts::themes(&ctx).unwrap();
    assert_eq!(themes.parts.len(), 3);
    let auto = super::parts::autostart(&ctx).unwrap();
    assert_eq!(auto.parts[0].label, "Ex App (x.desktop)");
    assert!(super::parts::fonts(&ctx_for(&scratch("pt-empty"))).is_none());
    let _ = std::fs::remove_dir_all(&home);
}

#[test]
fn nm_parts_read_name_and_type_never_secrets() {
    let d = scratch("pt-nm");
    std::fs::write(
        d.join("home.nmconnection"),
        "[connection]\nid=Home WiFi\ntype=802-11-wireless\n[wifi-security]\npsk=hunter2\n",
    )
    .unwrap();
    std::fs::write(
        d.join("work.nmconnection"),
        "[connection]\nid=Work\ntype=wireguard\n",
    )
    .unwrap();
    let parts = super::parts::nm_parts(&d);
    let j: String = parts
        .iter()
        .map(|p| format!("{}|{}|{};", p.label, p.group, p.note))
        .collect();
    assert_eq!(j, "Home WiFi|Wi-Fi|;Work|VPN|;");
    assert!(!j.contains("hunter2"));
    let _ = std::fs::remove_dir_all(&d);
}

#[test]
fn flatpak_container_and_unit_parts() {
    let fp = super::parts::flatpak_parts(&["org.a.App\tsystem".into(), "org.b.App\tuser".into()]);
    assert_eq!(fp[1].entry, "org.b.App");
    assert_eq!(fp[1].group, "user installation");
    let c = super::parts::container_parts(&["web nginx:1 running".into()]);
    assert_eq!(c[0].entry, "web");
    assert_eq!(c[0].label, "web (nginx:1, running)");
    let d = scratch("pt-units");
    touch(&d.join("a.service"));
    touch(&d.join("a.timer"));
    std::fs::create_dir_all(d.join("b.service.d")).unwrap();
    std::fs::create_dir_all(d.join("default.target.wants")).unwrap();
    std::os::unix::fs::symlink(
        d.join("a.service"),
        d.join("default.target.wants/a.service"),
    )
    .unwrap();
    let ctx = ctx_for(&d);
    let files = vec![
        d.join("a.service"),
        d.join("a.timer"),
        d.join("b.service.d"),
    ];
    let parts = super::parts::unit_parts(&ctx, &files);
    let groups: Vec<&str> = parts.iter().map(|p| p.group.as_str()).collect();
    assert_eq!(groups, vec!["services", "timers", "overrides (drop-ins)"]);
    let w = super::parts::wants_links(&d);
    assert_eq!(w[0].group, "enabled at login");
    assert_eq!(w[0].label, "a.service (default.target)");
    let _ = std::fs::remove_dir_all(&d);
}

#[test]
fn export_plan_honours_part_omit_and_manifest_names_left_out() {
    let home = scratch("pt-planparts");
    touch(&home.join(".mozilla/firefox/a.default/prefs.js"));
    touch(&home.join(".mozilla/firefox/b.work/prefs.js"));
    let ctx = ctx_for(&home);
    let dir = home.join(".mozilla/firefox");
    let mut it = Item::new("apps.browser-firefox", "apps", "Firefox", How::Copy);
    it.paths = vec![dir.display().to_string()];
    it.set_parts(super::parts::browser_parts(&ctx, &dir));
    let work = home.join(".mozilla/firefox/b.work").display().to_string();
    let inv = Inventory {
        items: vec![it],
        ..Default::default()
    };
    let opts = bundle::ExportOpts {
        out: "/x".into(),
        only: vec![],
        skip: vec![],
        keep: vec![],
        encrypt: bundle::Encrypt::Passphrase,
        dry_run: true,
        omit: vec![format!("apps.browser-firefox:{work}")],
    };
    let p = bundle::plan(&inv, &opts, &home);
    assert_eq!(p.items[0].1.len(), 1, "{:?}", p.items[0].1);
    assert!(p.items[0].1[0].ends_with("a.default"));
    let text = bundle::manifest_json(&inv, &p, &[], &opts.omit, "now");
    let m = import::Manifest::parse(&text).unwrap();
    assert_eq!(m.parts("apps.browser-firefox").len(), 2);
    assert_eq!(
        m.left_out("apps.browser-firefox"),
        vec!["b.work".to_string()]
    );
    let _ = std::fs::remove_dir_all(&home);
}

#[test]
fn service_account_with_shell_is_carried_and_ownership_follows_the_name() {
    let sp = "root:x:0:0::/root:/bin/bash\ngit:x:960:960:git:/:/usr/bin/git-shell\ndeluge:x:947:947::/srv/deluge:/usr/bin/nologin\ng:x:1000:1000::/home/g:/bin/bash\n";
    let sg = "git:x:960:\ndeluge:x:947:\ng:x:1000:\n";
    let dp = "root:x:0:0::/root:/bin/bash\nsys:x:960:960::/:/usr/bin/nologin\n";
    let dg = "sys:x:960:\n";
    let m = import::merge_users([sp, "", sg], [dp, "", dg]);
    assert!(
        m.passwd.contains("git:x:999:"),
        "uid 960 taken, next free: {}",
        m.passwd
    );
    assert!(
        !m.passwd.contains("deluge"),
        "nologin accounts belong to their package"
    );
    let again = import::merge_users([sp, "", sg], [&m.passwd, "", &m.group]);
    assert!(!again.changed, "{:?}", again.notes);
    let map = import::id_map(
        sp,
        sg,
        "git:x:999:999::/:/usr/bin/git-shell\ndeluge:x:955:955::/:/bin/nologin\n",
        "git:x:999:\ndeluge:x:955:\n",
    );
    assert_eq!(map.uid.get(&960), Some(&999));
    assert_eq!(map.uid.get(&947), Some(&955));
    assert_eq!(map.gid.get(&947), Some(&955));
    assert!(!map.uid.contains_key(&1000));
}

#[test]
fn answers_show_reads_back_what_to_toml_wrote() {
    let t = "format = \"x\"\n[disk]\nencryption = \"none\"\n[items]\nselected = [\"a.b\", \"c\"]\nomit = [\"a.b:/p,q\"]\n[packages]\nkeep = [\"k\"]\ndrop = [\"d\"]\n[desktop]\ndefault = \"your-kde\"\n";
    let j = super::answers::show_json(t).unwrap();
    assert!(
        j.contains("\"selected\": [\"a.b\", \"c\"]") && j.contains("\"desktop\": \"your-kde\""),
        "{j}"
    );
    assert!(
        j.contains("\"omit\": [\"a.b:/p,q\"]") && j.contains("\"keep\": [\"k\"]"),
        "{j}"
    );
    assert!(super::answers::show_json("nope").is_err());
}

#[test]
fn answers_without_partition_ids_are_refused() {
    let mut a = super::answers::defaults(&super::model::Inventory::default());
    a.source = super::answers::Source::OldRoot;
    a.root_partuuid = String::new();
    a.esp = super::answers::EspPlan::ReplaceSwap(String::new());
    assert!(super::answers::check_partitions(&a).is_err());
    a.root_partuuid = "461c401b-fd9f-49b0-9a0a-a07961e9bb4b".into();
    a.esp = super::answers::EspPlan::ReplaceSwap("4b5411d6-56f0-4d56-a4f7-f3fe2b625bf0".into());
    assert!(super::answers::check_partitions(&a).is_ok());
}

#[test]
fn units_waiting_for_their_package_are_enabled_once_it_is_there() {
    let listing = "opensnitchd.service disabled disabled\nsshd.service enabled disabled\n";
    let (now, later) = import::split_pending(
        listing,
        "opensnitchd.service\nsshd.service\nnot-yet.service\n",
    );
    assert_eq!(now, vec!["opensnitchd.service".to_string()]);
    assert_eq!(later, vec!["not-yet.service".to_string()]);
}
