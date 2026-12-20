//! `samurai migrate scan`: a read-only inventory of an Arch-based system.
//!
//! Rules (MIGRATION.md "Scanner rules"): nothing is written; secret files are listed by path,
//! size and public fingerprint only, never read for their contents; ComfyUI's `user/`, `input/`,
//! `output/` and `temp/` directories are never opened (only `models/` and `custom_nodes/`).

use super::model::{How, Inventory, Item, Volume};
use super::parse;
use super::pkgmap;
use std::fs;
use std::path::{Path, PathBuf};
use std::process::Command;

/// ComfyUI subdirectories the scanner must never open (privacy rule).
pub const COMFY_PRIVATE: &[&str] = &["user", "input", "output", "temp"];

pub struct Ctx {
    pub home: PathBuf,
    pub user: String,
    /// Run `du` for sizes (off: faster, sizes left empty).
    pub sizes: bool,
}

impl Ctx {
    pub fn from_env() -> Ctx {
        // The account the scan is for: `sudo` sets SUDO_USER; the GUI's pkexec helper clears the
        // environment and passes only PKEXEC_UID (HOME is /root there), so resolve that too.
        let sudo_user = std::env::var("SUDO_USER")
            .ok()
            .filter(|u| !u.is_empty() && u != "root")
            .or_else(|| {
                let uid = std::env::var("PKEXEC_UID").ok()?;
                passwd_user_of_uid(&uid)
            });
        let user = sudo_user
            .clone()
            .or_else(|| std::env::var("USER").ok())
            .unwrap_or_default();
        let home = sudo_user
            .and_then(|u| passwd_home(&u))
            .or_else(|| std::env::var("HOME").ok().map(PathBuf::from))
            .unwrap_or_else(|| PathBuf::from("/root"));
        Ctx {
            home,
            user,
            sizes: true,
        }
    }
}

fn passwd_user_of_uid(uid: &str) -> Option<String> {
    fs::read_to_string("/etc/passwd")
        .ok()?
        .lines()
        .find_map(|l| {
            let f: Vec<&str> = l.split(':').collect();
            (f.len() > 5 && f[2] == uid && f[0] != "root").then(|| f[0].to_string())
        })
}

fn passwd_home(user: &str) -> Option<PathBuf> {
    fs::read_to_string("/etc/passwd")
        .ok()?
        .lines()
        .find_map(|l| {
            let f: Vec<&str> = l.split(':').collect();
            (f.len() > 5 && f[0] == user).then(|| PathBuf::from(f[5]))
        })
}

pub fn run(argv: &[&str]) -> Option<String> {
    let out = Command::new(argv[0])
        .args(&argv[1..])
        .env("LC_ALL", "C")
        .stdin(std::process::Stdio::null())
        .stderr(std::process::Stdio::null())
        .output()
        .ok()?;
    out.status
        .success()
        .then(|| String::from_utf8_lossy(&out.stdout).into_owned())
}

/// Apparent size of a tree on one file system; None when it cannot be read.
pub fn du(paths: &[&Path]) -> Option<u64> {
    if paths.is_empty() {
        return Some(0);
    }
    let mut argv = vec!["du", "-sxb", "--"];
    let owned: Vec<String> = paths.iter().map(|p| p.display().to_string()).collect();
    argv.extend(owned.iter().map(String::as_str));
    let out = Command::new("timeout")
        .arg("120")
        .args(&argv)
        .env("LC_ALL", "C")
        .stderr(std::process::Stdio::null())
        .output()
        .ok()?;
    let text = String::from_utf8_lossy(&out.stdout);
    let total: u64 = text
        .lines()
        .filter_map(|l| l.split_whitespace().next()?.parse::<u64>().ok())
        .sum();
    (!text.trim().is_empty()).then_some(total)
}

fn size_of(ctx: &Ctx, paths: &[PathBuf]) -> Option<u64> {
    if !ctx.sizes {
        return None;
    }
    let refs: Vec<&Path> = paths
        .iter()
        .map(PathBuf::as_path)
        .filter(|p| p.exists())
        .collect();
    du(&refs)
}

fn exists(p: &Path) -> bool {
    fs::symlink_metadata(p).is_ok()
}

fn read(p: impl AsRef<Path>) -> String {
    fs::read_to_string(p).unwrap_or_default()
}

fn lines(s: Option<String>) -> Vec<String> {
    s.unwrap_or_default()
        .lines()
        .map(str::trim)
        .filter(|l| !l.is_empty())
        .map(str::to_string)
        .collect()
}

pub fn scan(ctx: &Ctx) -> Inventory {
    let mut inv = Inventory::default();
    let root = std::fs::metadata("/proc/self")
        .map(|m| std::os::unix::fs::MetadataExt::uid(&m) == 0)
        .unwrap_or(false);
    eprintln!(
        "» scanning for user '{}', home {} ({})",
        ctx.user,
        ctx.home.display(),
        if root {
            "as administrator"
        } else {
            "as this user: root-only parts are skipped"
        }
    );
    // progress goes to stderr, one line per phase and per thing found: the wizard streams it
    // into its log while stdout carries only the JSON report
    let mut shown = 0;
    let mut phase = |inv: &mut Inventory, name: &str, f: &dyn Fn(&mut Inventory)| {
        eprintln!("» {name}…");
        f(inv);
        for it in &inv.items[shown..] {
            let size = it.bytes.filter(|b| *b > 0).map(parse::human);
            eprintln!(
                "   found: {}{}",
                it.label,
                size.map(|s| format!(" ({s})")).unwrap_or_default()
            );
        }
        shown = inv.items.len();
    };
    phase(&mut inv, "system, boot loader and kernel", &|i| system(i));
    eprintln!(
        "   {} · {} · boot: {}",
        inv.distro, inv.host, inv.bootloader
    );
    phase(&mut inv, "disks and btrfs subvolumes", &|i| volumes(i));
    phase(&mut inv, "installed packages", &|i| packages(i));
    eprintln!("   {} explicitly installed packages", inv.packages.len());
    phase(&mut inv, "system configuration (/etc)", &|i| config(ctx, i));
    phase(&mut inv, "services, timers, containers, VMs", &|i| {
        services(ctx, i)
    });
    phase(
        &mut inv,
        "identity: users, SSH, keyrings, Tailscale",
        &|i| identity(ctx, i),
    );
    phase(
        &mut inv,
        "apps: browsers, Steam, ComfyUI, chat, CLI tools (sizes take a while)",
        &|i| apps(ctx, i),
    );
    // nothing left behind: what no package owns on the root file system
    phase(
        &mut inv,
        "files on / that no package owns (/opt, /usr/local, /var/lib, /etc)",
        &|i| {
            i.items.extend(super::leftover::scan(Path::new("/")));
            super::parts::leftover_parts(i);
        },
    );
    // conflict check: per-entry flags plus home overrides of the base audio/session setup
    inv.items.extend(super::conflicts::home_item(&ctx.home));
    super::conflicts::flag_items(&mut inv.items);
    let n: usize = inv.items.iter().map(|i| i.flags.len()).sum();
    eprintln!(
        "» scan finished: {} items, {n} entries flagged",
        inv.items.len()
    );
    inv
}

/// `name — Description — runs: ExecStart` for a unit file (or `name (override)` for a drop-in).
pub fn unit_summary(p: &Path) -> String {
    let name = p
        .file_name()
        .unwrap_or_default()
        .to_string_lossy()
        .into_owned();
    if p.is_dir() {
        let files: Vec<String> = files_in(p)
            .iter()
            .filter_map(|f| f.file_name().map(|n| n.to_string_lossy().into_owned()))
            .collect();
        return format!(
            "{} — override of the packaged unit ({})",
            name.trim_end_matches(".d"),
            files.join(", ")
        );
    }
    let text = read(p);
    let field = |k: &str| {
        text.lines()
            .map(str::trim)
            .find_map(|l| l.strip_prefix(k))
            .map(|v| v.trim_start_matches(['=', ' ']).trim().to_string())
            .filter(|v| !v.is_empty())
    };
    let mut s = name;
    if let Some(d) = field("Description") {
        s.push_str(&format!(" — {d}"));
    }
    if let Some(e) = field("ExecStart") {
        let e = e.trim_start_matches(['-', '@', '+', '!']).to_string();
        let short: String = e.chars().take(140).collect();
        s.push_str(&format!(
            " — runs: {short}{}",
            if e.chars().count() > 140 { "…" } else { "" }
        ));
    }
    s
}

// ---------------------------------------------------------------- system

fn system(inv: &mut Inventory) {
    let os = parse::os_release(&read("/etc/os-release"));
    inv.distro = os.get("PRETTY_NAME").cloned().unwrap_or_default();
    inv.distro_id = os.get("ID").cloned().unwrap_or_default();
    inv.distro_like = os.get("ID_LIKE").cloned().unwrap_or_default();
    inv.host = read("/etc/hostname").trim().to_string();
    if inv.host.is_empty() {
        inv.host = run(&["uname", "-n"]).unwrap_or_default().trim().to_string();
    }
    inv.kernel = run(&["uname", "-r"]).unwrap_or_default().trim().to_string();
    inv.adopt_blocker = pkgmap::adopt_supported(&inv.distro_id, &inv.distro_like)
        .err()
        .map(str::to_string);
    let boot = [
        ("/boot/limine.conf", "limine"),
        ("/boot/limine/limine.conf", "limine"),
        ("/efi/limine.conf", "limine"),
        ("/boot/EFI/limine/limine.conf", "limine"),
        ("/boot/grub/grub.cfg", "grub"),
        ("/boot/loader/loader.conf", "systemd-boot"),
        ("/efi/loader/loader.conf", "systemd-boot"),
        ("/boot/refind_linux.conf", "refind"),
    ];
    let found: Vec<&str> = boot
        .iter()
        .filter(|(p, _)| exists(Path::new(p)))
        .map(|(_, n)| *n)
        .collect();
    let mut found = found;
    found.dedup();
    inv.bootloader = if found.is_empty() {
        "unknown (ESP not readable?)".into()
    } else {
        found.join("+")
    };
    if !Path::new("/sys/firmware/efi").exists() {
        inv.bootloader.push_str(" (BIOS boot)");
        inv.warnings
            .push("BIOS boot: Samurai installs UEFI only; reinstall needs UEFI mode".into());
    }
    let cmdline = read("/proc/cmdline");
    if let Some(r) = cmdline.split_whitespace().find(|w| w.starts_with("root=")) {
        inv.root_fs = r.to_string();
    }
}

// ---------------------------------------------------------------- volumes

/// device path -> PARTUUID from the /dev/disk/by-partuuid symlinks: world-readable, unlike the
/// udev database `lsblk` reads (as a normal user on Garuda every PARTUUID came back empty and
/// the migration profile then named no partition: "profile validation failed", 2026-12-17).
fn partuuids_by_link() -> std::collections::HashMap<String, String> {
    links_in("/dev/disk/by-partuuid")
}

/// device path -> file system UUID from /dev/disk/by-uuid (same reason).
fn uuids_by_link() -> std::collections::HashMap<String, String> {
    links_in("/dev/disk/by-uuid")
}

fn links_in(dirname: &str) -> std::collections::HashMap<String, String> {
    let mut m = std::collections::HashMap::new();
    if let Ok(dir) = std::fs::read_dir(dirname) {
        for e in dir.flatten() {
            if let Ok(t) = std::fs::canonicalize(e.path()) {
                m.insert(
                    t.display().to_string(),
                    e.file_name().to_string_lossy().to_lowercase(),
                );
            }
        }
    }
    m
}

/// device path -> file system type of everything mounted, from `findmnt` (which a normal user
/// may run; `lsblk` and `blkid` answer nothing for them on Garuda). Btrfs sources look like
/// `/dev/nvme1n1p2[/@home]`.
fn mounted_fstypes() -> std::collections::HashMap<String, String> {
    let mut m = std::collections::HashMap::new();
    for l in run(&["findmnt", "-rn", "-o", "SOURCE,FSTYPE"])
        .unwrap_or_default()
        .lines()
    {
        let mut w = l.split_whitespace();
        if let (Some(src), Some(ty)) = (w.next(), w.next()) {
            let dev = src.split('[').next().unwrap_or(src);
            if dev.starts_with("/dev/") {
                m.entry(dev.to_string()).or_insert_with(|| ty.to_string());
            }
        }
    }
    m
}

fn volumes(inv: &mut Inventory) {
    let links = partuuids_by_link();
    let uuid_links = uuids_by_link();
    let mounted = mounted_fstypes();
    let listing = run(&[
        "lsblk",
        "-P",
        "-b",
        "-o",
        "PATH,TYPE,FSTYPE,SIZE,FSUSED,MOUNTPOINTS,UUID,LABEL,PARTTYPENAME,PARTUUID,PKNAME",
    ])
    .unwrap_or_default();
    for line in listing.lines() {
        let f = parse::lsblk_pairs(line);
        let get = |k: &str| f.get(k).cloned().unwrap_or_default();
        let kind = get("TYPE");
        if kind == "loop" || kind == "rom" {
            continue;
        }
        let (mut fstype, mut uuid, mut label) = (get("FSTYPE"), get("UUID"), get("LABEL"));
        if fstype.is_empty() && kind != "disk" {
            // lsblk reads these from the udev db, which an unprivileged user may not see;
            // blkid answers from its cache or probes the device
            let b = parse::os_release(
                &run(&["blkid", "-o", "export", &get("PATH")]).unwrap_or_default(),
            );
            fstype = b.get("TYPE").cloned().unwrap_or_default();
            uuid = b.get("UUID").cloned().unwrap_or(uuid);
            label = b.get("LABEL").cloned().unwrap_or(label);
        }
        if uuid.is_empty() {
            uuid = uuid_links.get(&get("PATH")).cloned().unwrap_or_default();
        }
        if fstype.is_empty() && kind != "disk" {
            fstype = mounted.get(&get("PATH")).cloned().unwrap_or_default();
        }
        if fstype.is_empty() && kind != "disk" {
            fstype = "unknown".into();
        }
        if fstype == "crypto_LUKS" {
            inv.encryption.push(format!("LUKS on {}", get("PATH")));
        }
        let mounts: Vec<String> = get("MOUNTPOINTS")
            .split('\n')
            .filter(|m| !m.is_empty())
            .map(str::to_string)
            .collect();
        if fstype == "unknown" && mounts.iter().any(|m| m == "[SWAP]") {
            fstype = "swap".into();
        }
        let partuuid = Some(get("PARTUUID"))
            .filter(|u| !u.is_empty())
            .or_else(|| links.get(&get("PATH")).cloned())
            .unwrap_or_default();
        // the partition type is unreadable for a normal user too: the mounted boot partition
        // is the ESP
        let esp = get("PARTTYPENAME").contains("EFI System")
            || (fstype == "vfat"
                && mounts
                    .iter()
                    .any(|m| m == "/boot/efi" || m == "/efi" || m == "/boot"));
        let role = role_of(&fstype, &mounts, &get("PARTTYPENAME"));
        inv.volumes.push(Volume {
            path: get("PATH"),
            kind,
            fstype,
            size: get("SIZE").parse().unwrap_or(0),
            used: get("FSUSED").parse().ok(),
            mounts,
            uuid,
            label,
            role,
            partuuid,
            disk: if get("PKNAME").is_empty() {
                String::new()
            } else {
                format!("/dev/{}", get("PKNAME"))
            },
            esp,
        });
    }
    let mounts =
        run(&["findmnt", "-rn", "-t", "btrfs", "-o", "TARGET,OPTIONS"]).unwrap_or_default();
    for l in mounts.lines() {
        let mut w = l.split_whitespace();
        let (Some(target), Some(opts)) = (w.next(), w.next()) else {
            continue;
        };
        if let Some(sv) = opts.split(',').find_map(|o| o.strip_prefix("subvol=")) {
            inv.subvolumes.push((sv.to_string(), target.to_string()));
        }
    }
    if let Some(root) = inv.subvolumes.iter().find(|(_, m)| m == "/") {
        inv.root_fs = format!("btrfs subvol {} ({})", root.0, inv.root_fs);
    }
}

pub fn role_of(fstype: &str, mounts: &[String], parttype: &str) -> &'static str {
    let system = ["/", "/boot", "/efi", "/boot/efi", "[SWAP]"];
    if fstype == "swap" || parttype.contains("EFI System") {
        return "system";
    }
    if mounts.iter().any(|m| system.contains(&m.as_str())) {
        // a btrfs root also carries /home etc. as subvolumes: reported separately
        return "system";
    }
    if mounts
        .iter()
        .any(|m| !m.starts_with("/run/") && !m.is_empty())
    {
        return "data";
    }
    if fstype.is_empty() {
        return "disk";
    }
    "other"
}

// ---------------------------------------------------------------- packages

fn packages(inv: &mut Inventory) {
    let native = lines(run(&["pacman", "-Qqen"]));
    let foreign = lines(run(&["pacman", "-Qqem"]));
    let index = pkgmap::sync_index(&run(&["pacman", "-Sl"]).unwrap_or_default());
    let mut all = native;
    all.extend(foreign);
    all.sort();
    inv.packages = pkgmap::map_all(&all, &index);
    let mut it = Item::new(
        "packages.explicit",
        "packages",
        "explicitly installed packages",
        How::Copy,
    );
    it.detail.push(format!(
        "{} packages, mapping in `packages`",
        inv.packages.len()
    ));
    inv.items.push(it);
    if let Some(fp) = run(&[
        "flatpak",
        "list",
        "--app",
        "--columns=application,installation",
    ]) {
        let apps = lines(Some(fp));
        if !apps.is_empty() {
            let mut it = Item::new(
                "packages.flatpak",
                "packages",
                "Flatpak apps (reinstalled; their data is in ~/.var)",
                How::Copy,
            );
            it.detail = apps;
            inv.items.push(it);
        }
    }
}

// ---------------------------------------------------------------- /etc and system config

fn config(ctx: &Ctx, inv: &mut Inventory) {
    let qii = run(&["pacman", "-Qii"]).unwrap_or_default();
    let modified = parse::modified_backup_files(&qii);
    let mut it = Item::new(
        "config.etc-modified",
        "system config",
        "/etc files you changed (pacman backup files marked modified)",
        How::Copy,
    );
    // identity, boot and packaging files of the old distro are never taken over, and libvirt's
    // nwfilter XMLs are package defaults it rewrites: listed on an info item, not tickable
    let (mine, theirs): (Vec<String>, Vec<String>) = modified
        .iter()
        .map(|(_, p)| format!("/{}", p.trim_start_matches('/')))
        .partition(|p| super::import::etc_takeover(p) && !p.starts_with("/etc/libvirt/nwfilter/"));
    it.detail = modified
        .iter()
        .filter(|(_, p)| mine.contains(&format!("/{}", p.trim_start_matches('/'))))
        .map(|(k, p)| format!("{p}  ({k})"))
        .collect();
    it.paths = mine;
    if !theirs.is_empty() {
        let mut info = Item::new(
            "config.etc-distro",
            "system config",
            format!(
                "{} modified /etc files never taken over (old distro's own, or package defaults)",
                theirs.len()
            ),
            How::Info,
        );
        info.detail = theirs;
        inv.items.push(info);
    }
    it.secret = it
        .paths
        .iter()
        .any(|p| p.contains("shadow") || p.contains("sudoers") || p.contains("crypttab"));
    inv.items.push(it);
    for (id, label, paths, secret) in [
        (
            "config.fstab",
            "fstab/crypttab entries of kept drives",
            vec!["/etc/fstab", "/etc/crypttab"],
            true,
        ),
        (
            "config.locale",
            "hostname, locale, keymap, timezone",
            vec![
                "/etc/hostname",
                "/etc/locale.conf",
                "/etc/vconsole.conf",
                "/etc/localtime",
            ],
            false,
        ),
        (
            "config.users",
            "users, groups and uids",
            vec![
                "/etc/passwd",
                "/etc/group",
                "/etc/shadow",
                "/etc/gshadow",
                "/etc/subuid",
                "/etc/subgid",
            ],
            true,
        ),
    ] {
        let mut it = Item::new(id, "system config", label, How::Copy);
        it.paths = paths
            .into_iter()
            .filter(|p| exists(Path::new(p)))
            .map(str::to_string)
            .collect();
        it.secret = secret;
        inv.items.push(it);
    }
    if let Some(users) = Some(read("/etc/passwd")) {
        let human: Vec<String> = users
            .lines()
            .filter_map(|l| {
                let f: Vec<&str> = l.split(':').collect();
                let uid: u32 = f.get(2)?.parse().ok()?;
                ((1000..60000).contains(&uid))
                    .then(|| format!("{} uid {} shell {}", f[0], uid, f.get(6).unwrap_or(&"")))
            })
            .collect();
        if let Some(it) = inv.items.iter_mut().find(|i| i.id == "config.users") {
            it.detail = human;
        }
    }
    let tz = run(&["timedatectl", "show", "-p", "Timezone", "--value"]).unwrap_or_default();
    let lc = read("/etc/locale.conf").replace('\n', " ");
    if let Some(it) = inv.items.iter_mut().find(|i| i.id == "config.locale") {
        it.detail
            .push(format!("timezone {} · {}", tz.trim(), lc.trim()));
    }
    let nm = lines(run(&[
        "nmcli",
        "-t",
        "-f",
        "NAME,TYPE",
        "connection",
        "show",
    ]));
    if !nm.is_empty() || Path::new("/etc/NetworkManager/system-connections").is_dir() {
        let mut it = Item::new(
            "config.networkmanager",
            "system config",
            "NetworkManager connections (with Wi-Fi/VPN secrets)",
            How::Copy,
        );
        it.paths = vec!["/etc/NetworkManager/system-connections".into()];
        it.secret = true;
        it.detail = nm
            .into_iter()
            .filter(|l| !l.ends_with(":loopback"))
            .collect();
        inv.items.push(it);
    }
    // OpenSnitch is its own item: it runs beside firewalld (both use nftables), never instead
    if exists(Path::new("/etc/opensnitchd")) {
        let mut it = Item::new(
            "config.opensnitch",
            "system config",
            "OpenSnitch application firewall: rules, config, UI autostart (runs beside firewalld)",
            How::Copy,
        );
        it.paths = ["/etc/opensnitchd".to_string()]
            .into_iter()
            .chain(
                [
                    ".config/autostart/opensnitch_ui.desktop",
                    ".config/opensnitch",
                ]
                .iter()
                .map(|r| ctx.home.join(r).display().to_string()),
            )
            .filter(|p| exists(Path::new(p)))
            .collect();
        let rules = files_in(Path::new("/etc/opensnitchd/rules")).len();
        it.detail.push(format!("{rules} rule file(s)"));
        inv.items.push(it);
    }
    let fw: Vec<String> = ["firewalld", "ufw", "nftables", "iptables"]
        .iter()
        .filter(|u| {
            run(&["systemctl", "is-enabled", &format!("{u}.service")])
                .is_some_and(|s| s.trim() == "enabled")
        })
        .map(|u| u.to_string())
        .collect();
    let mut it = Item::new(
        "config.firewall",
        "system config",
        "firewall rules",
        How::Copy,
    );
    it.detail.push(if fw.is_empty() {
        "no firewall service enabled".into()
    } else {
        format!("enabled: {}", fw.join(", "))
    });
    it.paths = [
        "/etc/firewalld",
        "/etc/ufw",
        "/etc/nftables.conf",
        "/etc/opensnitchd",
    ]
    .iter()
    .filter(|p| exists(Path::new(p)))
    .map(|p| p.to_string())
    .collect();
    it.default_on = !fw.is_empty();
    inv.items.push(it);
    let _ = ctx;
}

// ---------------------------------------------------------------- services

fn custom_units(dir: &Path) -> Vec<PathBuf> {
    let Ok(rd) = fs::read_dir(dir) else {
        return vec![];
    };
    let mut v: Vec<PathBuf> = rd
        .flatten()
        .filter(|e| e.file_type().is_ok_and(|t| t.is_file()))
        .map(|e| e.path())
        .filter(|p| {
            p.extension().is_some_and(|x| {
                ["service", "timer", "socket", "mount", "path", "target"]
                    .iter()
                    .any(|k| x == *k)
            })
        })
        .collect();
    // drop-in dirs (`foo.service.d/`) carry overrides of packaged units
    if let Ok(rd) = fs::read_dir(dir) {
        v.extend(
            rd.flatten()
                .filter(|e| {
                    e.file_type().is_ok_and(|t| t.is_dir())
                        && e.file_name().to_string_lossy().ends_with(".d")
                })
                .map(|e| e.path()),
        );
    }
    v.sort();
    v
}

fn services(ctx: &Ctx, inv: &mut Inventory) {
    let sys = parse::enabled_units(
        &run(&[
            "systemctl",
            "list-unit-files",
            "--no-legend",
            "--no-pager",
            "--state=enabled",
        ])
        .unwrap_or_default(),
    );
    let mut it = Item::new(
        "services.system-enabled",
        "services",
        "enabled system units (re-enabled after import)",
        How::Copy,
    );
    it.detail = sys;
    inv.items.push(it);
    let custom = custom_units(Path::new("/etc/systemd/system"));
    let mut it = Item::new(
        "services.system-custom",
        "services",
        "your own system units and overrides in /etc/systemd/system",
        How::Copy,
    );
    it.paths = custom.iter().map(|p| p.display().to_string()).collect();
    it.detail = custom.iter().map(|p| unit_summary(p)).collect();
    it.bytes = size_of(ctx, &custom);
    inv.items.push(it);
    let udir = ctx.home.join(".config/systemd/user");
    let ucustom = custom_units(&udir);
    let mut it = Item::new(
        "services.user-custom",
        "services",
        "your user units (~/.config/systemd/user)",
        How::Copy,
    );
    it.paths = ucustom.iter().map(|p| p.display().to_string()).collect();
    it.detail = ucustom.iter().map(|p| unit_summary(p)).collect();
    // enabled user units are the symlinks in *.wants/ below this directory
    if let Ok(rd) = fs::read_dir(&udir) {
        for e in rd
            .flatten()
            .filter(|e| e.file_name().to_string_lossy().ends_with(".wants"))
        {
            if let Ok(w) = fs::read_dir(e.path()) {
                it.detail.extend(
                    w.flatten()
                        .map(|x| format!("enabled: {}", x.file_name().to_string_lossy())),
                );
            }
        }
    }
    inv.items.push(it);
    let timers: Vec<String> = lines(run(&[
        "systemctl",
        "list-timers",
        "--all",
        "--no-legend",
        "--no-pager",
    ]))
    .iter()
    .filter_map(|l| {
        l.split_whitespace()
            .find(|w| w.ends_with(".timer"))
            .map(str::to_string)
    })
    .collect();
    let mut it = Item::new("services.timers", "services", "timers", How::Info);
    it.detail = timers;
    inv.items.push(it);
    let docker = lines(run(&[
        "docker",
        "ps",
        "-a",
        "--format",
        "{{.Names}} {{.Image}} {{.State}}",
    ]));
    let docker_root = Path::new("/var/lib/docker");
    if !docker.is_empty() || exists(docker_root) || exists(Path::new("/var/lib/containerd")) {
        let mut it = Item::new(
            "services.docker",
            "services",
            "Docker containers, images and volumes (/var/lib/docker)",
            How::Keep,
        );
        it.paths = vec![docker_root.display().to_string()];
        it.detail = if docker.is_empty() {
            vec!["containers not listable as this user (run with sudo)".into()]
        } else {
            docker
        };
        it.bytes = size_of(ctx, &[docker_root.to_path_buf()]);
        inv.items.push(it);
    }
    let podman = lines(run(&[
        "podman",
        "ps",
        "-a",
        "--format",
        "{{.Names}} {{.Image}} {{.State}}",
    ]));
    if !podman.is_empty() {
        let mut it = Item::new(
            "services.podman",
            "services",
            "Podman containers (user)",
            How::Keep,
        );
        it.paths = vec![ctx
            .home
            .join(".local/share/containers")
            .display()
            .to_string()];
        it.detail = podman;
        inv.items.push(it);
    }
    let vms = lines(run(&[
        "virsh",
        "-c",
        "qemu:///system",
        "list",
        "--all",
        "--name",
    ]));
    if !vms.is_empty() || exists(Path::new("/etc/libvirt/qemu")) {
        let mut it = Item::new(
            "services.libvirt",
            "services",
            "libvirt VMs (definitions; disks stay where they are)",
            How::Copy,
        );
        it.paths = vec!["/etc/libvirt/qemu".into(), "/var/lib/libvirt".into()];
        it.detail = vms;
        inv.items.push(it);
    }
    let ports = lines(run(&["ss", "-tlnH"]));
    let mut seen: Vec<String> = ports
        .iter()
        .filter_map(|l| l.split_whitespace().nth(3).map(str::to_string))
        .collect();
    seen.sort();
    seen.dedup();
    let mut it = Item::new(
        "services.listening",
        "services",
        "listening TCP ports",
        How::Info,
    );
    it.detail = seen;
    inv.items.push(it);
}

// ---------------------------------------------------------------- identity

fn files_in(dir: &Path) -> Vec<PathBuf> {
    let Ok(rd) = fs::read_dir(dir) else {
        return vec![];
    };
    let mut v: Vec<PathBuf> = rd.flatten().map(|e| e.path()).collect();
    v.sort();
    v
}

fn identity(ctx: &Ctx, inv: &mut Inventory) {
    // Tailscale: the node key in tailscaled.state is the identity (IP + name)
    let ts_dir = Path::new("/var/lib/tailscale");
    if exists(ts_dir) || run(&["tailscale", "version"]).is_some() {
        let mut it = Item::new(
            "identity.tailscale",
            "identity",
            "Tailscale node state (same node, IP and name)",
            How::Copy,
        );
        it.paths = vec![ts_dir.join("tailscaled.state").display().to_string()];
        it.secret = true;
        if let Some(st) = run(&["tailscale", "status", "--self", "--peers=false", "--json"]) {
            if let Some(j) = crate::security::json::parse(&st) {
                if let Some(s) = j.get("Self") {
                    let name = s.get("HostName").and_then(|v| v.text()).unwrap_or("?");
                    let dns = s.get("DNSName").and_then(|v| v.text()).unwrap_or("");
                    let ips = match s.get("TailscaleIPs") {
                        Some(crate::security::json::Json::List(l)) => l
                            .iter()
                            .filter_map(|v| v.text())
                            .collect::<Vec<_>>()
                            .join(" "),
                        _ => String::new(),
                    };
                    it.detail.push(format!("node {name} {dns} {ips}"));
                }
            }
        }
        let flags = read("/etc/default/tailscaled");
        let state = ts_dir.join("tailscaled.state");
        match fs::File::open(&state) {
            Ok(mut f) => {
                use std::io::Read;
                let mut head = [0u8; 16];
                let n = f.read(&mut head).unwrap_or(0);
                it.bytes = fs::metadata(&state).ok().map(|m| m.len());
                if parse::tailscale_state_plain(&head[..n]) {
                    it.detail.push("state is plain (copyable)".into());
                } else {
                    it.detail
                        .push("state is TPM-encrypted: only this machine's TPM opens it".into());
                    inv.warnings.push("Tailscale state is TPM-sealed (--encrypt-state): copy works only on the same machine with its TPM untouched; otherwise re-login is needed".into());
                }
            }
            Err(_) => {
                it.detail.push(
                    "state not readable as this user (run with sudo to check encryption)".into(),
                );
                if flags.contains("--encrypt-state") {
                    it.detail
                        .push("tailscaled runs with --encrypt-state".into());
                }
            }
        }
        inv.items.push(it);
    }
    // sshd host keys: public halves give the fingerprints that must stay identical
    let hostkeys: Vec<PathBuf> = files_in(Path::new("/etc/ssh"))
        .into_iter()
        .filter(|p| {
            p.file_name()
                .is_some_and(|n| n.to_string_lossy().starts_with("ssh_host_"))
        })
        .collect();
    if !hostkeys.is_empty() {
        let mut it = Item::new(
            "identity.ssh-host-keys",
            "identity",
            "sshd host keys (clients keep trusting this host)",
            How::Copy,
        );
        it.secret = true;
        it.paths = hostkeys.iter().map(|p| p.display().to_string()).collect();
        for p in hostkeys
            .iter()
            .filter(|p| p.extension().is_some_and(|x| x == "pub"))
        {
            if let Some(fp) = run(&["ssh-keygen", "-lf", &p.display().to_string()]) {
                it.detail.push(fp.trim().to_string());
            }
        }
        let cfgs: Vec<PathBuf> = std::iter::once(PathBuf::from("/etc/ssh/sshd_config"))
            .chain(files_in(Path::new("/etc/ssh/sshd_config.d")))
            .collect();
        it.paths.extend(
            cfgs.iter()
                .filter(|p| exists(p))
                .map(|p| p.display().to_string()),
        );
        inv.items.push(it);
    }
    let ssh = ctx.home.join(".ssh");
    if exists(&ssh) {
        let mut it = Item::new(
            "identity.user-ssh",
            "identity",
            "~/.ssh (keys, config, known_hosts)",
            How::Copy,
        );
        it.secret = true;
        it.paths = vec![ssh.display().to_string()];
        it.bytes = size_of(ctx, std::slice::from_ref(&ssh));
        for f in files_in(&ssh) {
            let n = f
                .file_name()
                .unwrap_or_default()
                .to_string_lossy()
                .into_owned();
            let sz = fs::metadata(&f).map(|m| m.len()).unwrap_or(0);
            let fp = if n.ends_with(".pub") {
                run(&["ssh-keygen", "-lf", &f.display().to_string()])
                    .map(|s| s.trim().to_string())
                    .unwrap_or_default()
            } else {
                String::new()
            };
            it.detail
                .push(format!("{n} ({sz} B) {fp}").trim_end().to_string());
        }
        let hosts = parse::ssh_hosts(&read(ssh.join("config")));
        if !hosts.is_empty() {
            it.detail.push(format!("config hosts: {}", hosts.join(" ")));
        }
        inv.items.push(it);
    }
    for (id, label, rel) in [
        ("identity.gnupg", "GnuPG keyrings (~/.gnupg)", ".gnupg"),
        (
            "identity.keyring",
            "GNOME keyring / Secret Service (Chromium cookie and password key)",
            ".local/share/keyrings",
        ),
        (
            "identity.kwallet",
            "KWallet (Chromium on KDE keeps its key here)",
            ".local/share/kwalletd",
        ),
        (
            "identity.password-store",
            "pass password store",
            ".password-store",
        ),
    ] {
        let p = ctx.home.join(rel);
        if exists(&p) {
            let mut it = Item::new(id, "identity", label, How::Copy);
            it.secret = true;
            it.paths = vec![p.display().to_string()];
            it.bytes = size_of(ctx, &[p]);
            inv.items.push(it);
        }
    }
    let mut it = Item::new(
        "identity.machine-id",
        "identity",
        "machine-id (journal history and DHCP identity keep matching)",
        How::Copy,
    );
    it.paths = vec!["/etc/machine-id".into()];
    it.default_on = false;
    it.detail.push("off by default: a reinstall normally gets a new one; turn on to keep DHCP leases and journal continuity".into());
    inv.items.push(it);
    // lingering users keep their user services (timers, servers) running without a login
    let linger: Vec<String> = fs::read_dir("/var/lib/systemd/linger")
        .map(|d| {
            d.flatten()
                .map(|e| {
                    format!(
                        "/var/lib/systemd/linger/{}",
                        e.file_name().to_string_lossy()
                    )
                })
                .collect()
        })
        .unwrap_or_default();
    if !linger.is_empty() {
        let mut it = Item::new(
            "identity.linger",
            "identity",
            "user lingering (their user services keep running without a login)",
            How::Copy,
        );
        it.detail = linger
            .iter()
            .map(|p| p.rsplit('/').next().unwrap_or("").to_string())
            .collect();
        it.paths = linger;
        inv.items.push(it);
    }
}

// ---------------------------------------------------------------- apps

/// (id, label, dir under $HOME, Chromium-family?)
const BROWSERS: &[(&str, &str, &str, bool)] = &[
    ("firefox", "Firefox", ".mozilla/firefox", false),
    // Firefox 147+ creates new profiles in the XDG directory
    ("firefox-xdg", "Firefox", ".config/mozilla/firefox", false),
    ("librewolf", "LibreWolf", ".librewolf", false),
    ("floorp", "Floorp", ".floorp", false),
    ("zen", "Zen", ".zen", false),
    ("waterfox", "Waterfox", ".waterfox", false),
    ("chromium", "Chromium", ".config/chromium", true),
    ("chrome", "Google Chrome", ".config/google-chrome", true),
    (
        "brave",
        "Brave",
        ".config/BraveSoftware/Brave-Browser",
        true,
    ),
    ("vivaldi", "Vivaldi", ".config/vivaldi", true),
    ("edge", "Microsoft Edge", ".config/microsoft-edge", true),
    ("thorium", "Thorium", ".config/thorium", true),
    ("thunderbird", "Thunderbird (mail)", ".thunderbird", false),
];

fn apps(ctx: &Ctx, inv: &mut Inventory) {
    for (id, label, rel, chromium) in BROWSERS {
        let p = ctx.home.join(rel);
        if !p.is_dir() {
            continue;
        }
        let mut it = Item::new(
            &format!("apps.browser-{id}"),
            "apps",
            format!("{label} profile (history, tabs, logins, extensions)"),
            How::Copy,
        );
        it.secret = true;
        it.paths = vec![p.display().to_string()];
        it.bytes = size_of(ctx, std::slice::from_ref(&p));
        if !chromium {
            let ini = read(p.join("profiles.ini"));
            for (path, _) in parse::firefox_profiles(&ini) {
                it.detail.push(format!("profile {path}"));
            }
        } else {
            it.detail.push("passwords/cookies are encrypted with a key in the OS keyring: carry identity.keyring or identity.kwallet too".into());
        }
        if run(&[
            "pgrep",
            "-u",
            &ctx.user,
            "-f",
            rel.rsplit('/').next().unwrap_or(rel),
        ])
        .is_some()
        {
            it.detail.push("running now: close it before export".into());
        }
        inv.items.push(it);
    }
    let dot = dotfile_paths(&ctx.home);
    let mut it = Item::new(
        "apps.dotfiles",
        "apps",
        "~/.config and ~/.local/share, one part per folder (minus browsers, Steam, chat apps, fonts, themes, autostart, units and caches)",
        How::Copy,
    );
    it.bytes = size_of(ctx, &dot);
    it.set_parts(super::parts::dotfile_parts(ctx, &dot));
    it.secret = true;
    it.detail
        .push("skipped by export: Steam, browser dirs (own items), Trash, baloo, caches".into());
    inv.items.push(it);
    steam(ctx, inv);
    shared_services(ctx, inv);
    comfyui(ctx, inv);
    super::apps::chat_apps(&ctx.home, ctx.sizes, inv);
    super::apps::cli_tools(&ctx.home, ctx.sizes, inv);
    // parts of the items built whole elsewhere, and the part-only items (fonts, themes, cron…)
    super::parts::enrich(ctx, inv);
}

/// Not part of `apps.dotfiles`: own items (browsers, Steam, keyrings) or regenerable.
pub const DOTFILE_EXCLUDE: &[&str] = &[
    ".local/share/Steam",
    ".local/share/Trash",
    ".local/share/baloo",
    ".local/share/keyrings",
    ".local/share/kwalletd",
    ".local/share/containers",
    ".local/share/pnpm",
    ".local/share/umu",
    ".config/mozilla",
    ".config/chromium",
    ".config/google-chrome",
    ".config/BraveSoftware",
    ".config/vivaldi",
    ".config/microsoft-edge",
    ".config/thorium",
];

/// Folders other items own (one owner each: fonts, themes, autostart; units are `services.*`).
const DOTFILE_OWNED: &[&str] = &[
    ".config/autostart",
    ".local/share/fonts",
    ".local/share/icons",
    ".local/share/themes",
    ".local/share/color-schemes",
    ".local/share/aurorae",
];

/// Folders carried child by child: (folder, children another item owns).
const DOTFILE_SPLIT: &[(&str, &[&str])] = &[
    (".config/systemd", &["user"]),
    (".local/share/plasma", &["desktoptheme", "look-and-feel"]),
];

/// Top-level children of ~/.config and ~/.local/share that `apps.dotfiles` carries.
pub fn dotfile_paths(home: &Path) -> Vec<PathBuf> {
    let chat = super::apps::chat_rels();
    let mut v = Vec::new();
    for base in [".config", ".local/share"] {
        for c in files_in(&home.join(base)) {
            let rel = c
                .strip_prefix(home)
                .map(|r| r.display().to_string())
                .unwrap_or_default();
            if DOTFILE_EXCLUDE.contains(&rel.as_str())
                || DOTFILE_OWNED.contains(&rel.as_str())
                || chat.contains(&rel.as_str())
            {
                continue;
            }
            if let Some((_, owned)) = DOTFILE_SPLIT.iter().find(|(r, _)| *r == rel) {
                v.extend(
                    files_in(&c)
                        .into_iter()
                        .filter(|k| !owned.contains(&super::parts::fname(k).as_str())),
                );
            } else {
                v.push(c);
            }
        }
    }
    v
}

/// Samba, Syncthing, Sunshine: they must keep working without being set up again.
fn shared_services(ctx: &Ctx, inv: &mut Inventory) {
    inv.default_browser = parse::default_browser(
        &read(ctx.home.join(".config/mimeapps.list")),
        &read(ctx.home.join(".config/kdeglobals")),
    );
    if let Some(b) = &inv.default_browser {
        let mut it = Item::new(
            "apps.default-apps",
            "apps",
            "default browser and apps (mimeapps.list, kdeglobals: in the kept home)",
            How::Info,
        );
        it.detail.push(format!(
            "default browser {b} -> installer choice {}",
            parse::browser_catalog_id(b).unwrap_or("(not in the catalog)")
        ));
        inv.items.push(it);
    }
    let smb = read("/etc/samba/smb.conf");
    if !smb.is_empty() {
        let mut it = Item::new(
            "config.samba",
            "system config",
            "Samba: smb.conf, shares, Samba users (passdb)",
            How::Copy,
        );
        it.paths = ["/etc/samba", "/var/lib/samba/private"]
            .iter()
            .filter(|p| exists(Path::new(p)))
            .map(|p| p.to_string())
            .collect();
        it.secret = true;
        for (name, path) in parse::samba_shares(&smb) {
            let kept = !on_root_mount(Path::new(&path));
            it.detail.push(format!(
                "share [{name}] {path}{}",
                if kept {
                    ""
                } else {
                    " — ON THE ROOT SUBVOLUME: not kept by a reinstall"
                }
            ));
        }
        inv.items.push(it);
    }
    for rel in [
        ".local/state/syncthing/config.xml",
        ".config/syncthing/config.xml",
    ] {
        let cfg = ctx.home.join(rel);
        if cfg.is_file() {
            let mut it = Item::new(
                "apps.syncthing",
                "apps",
                "Syncthing: identity and folders (config in the kept home)",
                How::Keep,
            );
            it.paths = vec![cfg.parent().unwrap_or(&cfg).display().to_string()];
            it.secret = true;
            for f in parse::syncthing_folders(&read(&cfg)) {
                let kept = !on_root_mount(Path::new(&f));
                it.detail.push(format!(
                    "folder {f}{}",
                    if kept {
                        ""
                    } else {
                        " — ON THE ROOT SUBVOLUME"
                    }
                ));
            }
            inv.items.push(it);
            break;
        }
    }
    let sun = ctx.home.join(".config/sunshine");
    if sun.is_dir() {
        let mut it = Item::new(
            "apps.sunshine",
            "apps",
            "Sunshine: pairing, apps, credentials (config in the kept home)",
            How::Keep,
        );
        it.paths = vec![sun.display().to_string()];
        it.secret = true;
        it.detail
            .push("needs the sunshine package (AUR) and its user unit; pairings stay valid".into());
        inv.items.push(it);
    }
}

fn steam(ctx: &Ctx, inv: &mut Inventory) {
    let roots = [
        ctx.home.join(".local/share/Steam"),
        ctx.home.join(".steam/steam"),
        ctx.home.join(".var/app/com.valvesoftware.Steam/data/Steam"),
    ];
    let Some(root) = roots.iter().find(|r| r.join("steamapps").is_dir()) else {
        return;
    };
    let root = fs::canonicalize(root).unwrap_or_else(|_| root.clone());
    let vdf = read(root.join("steamapps/libraryfolders.vdf"));
    let mut libs = parse::steam_library_paths(&vdf);
    if libs.is_empty() {
        libs.push(root.display().to_string());
    }
    let mut it = Item::new(
        "apps.steam",
        "apps",
        "Steam libraries (registered again, nothing re-downloaded)",
        How::Keep,
    );
    it.paths = libs.clone();
    let mut total = 0u64;
    for lib in &libs {
        let apps = Path::new(lib).join("steamapps");
        let (mut n, mut sz) = (0u64, 0u64);
        if let Ok(rd) = fs::read_dir(&apps) {
            for e in rd.flatten() {
                let name = e.file_name().to_string_lossy().into_owned();
                if name.starts_with("appmanifest_") && name.ends_with(".acf") {
                    n += 1;
                    sz += parse::acf_field(&read(e.path()), "SizeOnDisk")
                        .and_then(|v| v.parse().ok())
                        .unwrap_or(0);
                }
            }
        }
        total += sz;
        let on_root = on_root_mount(Path::new(lib));
        it.detail.push(format!(
            "{lib}: {n} games, {}{}",
            parse::human(sz),
            if on_root {
                " — ON THE ROOT FILE SYSTEM (keep /home or move it before a reinstall)"
            } else {
                ""
            }
        ));
    }
    it.bytes = Some(total);
    it.parts = super::parts::steam_parts(&libs, &|p| read(p));
    let mut cfg = Item::new(
        "apps.steam-client",
        "apps",
        "Steam client state (login, settings, compat tools; not the games)",
        How::Copy,
    );
    cfg.secret = true;
    cfg.paths = ["config", "userdata", "compatibilitytools.d"]
        .iter()
        .map(|s| root.join(s))
        .filter(|p| exists(p))
        .map(|p| p.display().to_string())
        .collect();
    let cfg_paths: Vec<PathBuf> = cfg.paths.iter().map(PathBuf::from).collect();
    cfg.bytes = size_of(ctx, &cfg_paths);
    // the client folders, and each Steam user's data and compatibility tool separately
    let mut cparts = Vec::new();
    for rel in ["config", "userdata", "compatibilitytools.d"] {
        let d = root.join(rel);
        if rel == "config" {
            if exists(&d) {
                cparts.push(
                    super::model::Part::new(
                        d.display().to_string(),
                        "config (login, library list)",
                        "client",
                    )
                    .sized(size_of(ctx, std::slice::from_ref(&d))),
                );
            }
        } else {
            let group = if rel == "userdata" {
                "accounts (userdata)"
            } else {
                "compatibility tools"
            };
            cparts.extend(super::parts::child_parts(ctx, &d, group, &|_| false));
        }
    }
    cfg.set_parts(cparts);
    inv.items.push(it);
    inv.items.push(cfg);
}

/// Lives in the mount at `/` (a btrfs subvolume such as `@home` has its own mount and survives a
/// new root subvolume; st_dev cannot tell, every btrfs subvolume has its own).
pub fn on_root_mount(p: &Path) -> bool {
    run(&[
        "findmnt",
        "-no",
        "TARGET",
        "--target",
        &p.display().to_string(),
    ])
    .is_some_and(|t| t.trim() == "/")
}

/// A ComfyUI checkout: `main.py` + `comfy/` + `custom_nodes/` or `models/`.
pub fn is_comfyui(dir: &Path) -> bool {
    dir.join("main.py").is_file()
        && dir.join("comfy").is_dir()
        && (dir.join("custom_nodes").is_dir() || dir.join("models").is_dir())
}

/// Directories below `root` (depth-limited, no symlinks) that are ComfyUI checkouts.
/// A found checkout is never descended into: its private dirs are never listed.
pub fn find_comfyui(root: &Path, depth: usize, out: &mut Vec<PathBuf>) {
    if is_comfyui(root) {
        out.push(root.to_path_buf());
        return;
    }
    if depth == 0 {
        return;
    }
    let Ok(rd) = fs::read_dir(root) else { return };
    for e in rd.flatten() {
        let Ok(t) = e.file_type() else { continue };
        if !t.is_dir() {
            continue;
        }
        let n = e.file_name().to_string_lossy().into_owned();
        if n.starts_with('.')
            || [
                "node_modules",
                "steamapps",
                "proc",
                "sys",
                "dev",
                "snapshots",
                ".snapshots",
                "lost+found",
                "site-packages",
                "__pycache__",
                "venv",
            ]
            .contains(&n.as_str())
        {
            continue;
        }
        find_comfyui(&e.path(), depth - 1, out);
    }
}

fn comfyui(ctx: &Ctx, inv: &mut Inventory) {
    let mut found = Vec::new();
    find_comfyui(&ctx.home, 4, &mut found);
    for r in ["/opt", "/srv"] {
        find_comfyui(Path::new(r), 3, &mut found);
    }
    for v in &inv.volumes {
        for m in &v.mounts {
            if v.role == "data" && m != "/home" && !ctx.home.starts_with(m) {
                find_comfyui(Path::new(m), 3, &mut found);
            }
        }
    }
    found.sort();
    found.dedup();
    // units that run an instance: ExecStart/WorkingDirectory naming its path
    let mut unit_files: Vec<PathBuf> = custom_units(Path::new("/etc/systemd/system"));
    unit_files.extend(custom_units(&ctx.home.join(".config/systemd/user")));
    for (n, dir) in found.iter().enumerate() {
        let d = dir.display().to_string();
        let mut it = Item::new(
            &format!("apps.comfyui-{}", n + 1),
            "apps",
            format!("ComfyUI at {d}"),
            How::Keep,
        );
        it.paths = vec![d.clone()];
        // the install folder and its parent (`~/ComfyUI/{ComfyUI,venv}` layouts)
        let roots: Vec<&Path> = std::iter::once(dir.as_path()).chain(dir.parent()).collect();
        let mut venv_found = false;
        let mut venv_list: Vec<PathBuf> = Vec::new();
        let mut service_list: Vec<PathBuf> = Vec::new();
        for r in &roots {
            // any child folder that is a virtual environment (venv, .venv, comfy-env, …)
            let mut venvs: Vec<PathBuf> = fs::read_dir(r)
                .map(|rd| rd.flatten().map(|e| e.path()).collect())
                .unwrap_or_default();
            venvs.retain(|v| v.join("pyvenv.cfg").is_file());
            venvs.sort();
            for venv in venvs {
                venv_found = true;
                venv_list.push(venv.clone());
                let py = super::apps::venv_summary(&venv);
                it.detail.push(format!(
                    "Python environment {}: {py} (stays in place, used as is)",
                    venv.display()
                ));
                if !it.paths.contains(&venv.display().to_string()) && !venv.starts_with(dir) {
                    it.paths.push(venv.display().to_string());
                }
            }
        }
        if !venv_found {
            it.detail
                .push("no Python virtual environment found next to it (system Python?)".into());
        }
        if let Some(g) = super::apps::git_summary(dir) {
            it.detail.push(format!("git: {g}"));
        }
        let models = dir.join("models");
        if let Ok(rd) = fs::read_dir(&models) {
            let mut kinds: Vec<String> = Vec::new();
            let mut total = 0;
            for e in rd.flatten() {
                let s = if ctx.sizes {
                    du(&[&e.path()]).unwrap_or(0)
                } else {
                    0
                };
                total += s;
                if !ctx.sizes {
                    kinds.push(e.file_name().to_string_lossy().into_owned());
                } else if s > 0 {
                    kinds.push(format!(
                        "{} {}",
                        e.file_name().to_string_lossy(),
                        parse::human(s)
                    ));
                }
            }
            it.bytes = ctx.sizes.then_some(total);
            it.detail.push(format!(
                "models: {}",
                if kinds.is_empty() {
                    "(empty)".into()
                } else {
                    kinds.join(", ")
                }
            ));
        }
        if dir.join("extra_model_paths.yaml").is_file() {
            it.detail.push(
                "extra_model_paths.yaml present (models elsewhere: keep those drives too)".into(),
            );
        }
        if let Ok(rd) = fs::read_dir(dir.join("custom_nodes")) {
            let mut nodes: Vec<String> = rd
                .flatten()
                .filter(|e| e.path().is_dir())
                .map(|e| e.file_name().to_string_lossy().into_owned())
                .filter(|n| !n.starts_with('.') && n != "__pycache__")
                .collect();
            nodes.sort();
            it.detail.push(format!(
                "custom_nodes ({}): {}",
                nodes.len(),
                nodes.join(" ")
            ));
        }
        let home = ctx.home.display().to_string();
        for u in &unit_files {
            // units name it as an absolute path, `%h/…` or `~/…`
            let text = read(u)
                .replace("%h", &home)
                .replace("~/", &format!("{home}/"));
            let parent = dir.parent().map(|p| p.display().to_string());
            let names_it = text.contains(&d)
                || parent.as_ref().is_some_and(|p| {
                    p != &home
                        && text.lines().any(|l| {
                            (l.starts_with("ExecStart") || l.starts_with("WorkingDirectory"))
                                && l.contains(p.as_str())
                        })
                });
            if names_it {
                service_list.push(u.clone());
                let port = text
                    .lines()
                    .filter(|l| l.trim_start().starts_with("ExecStart"))
                    .find_map(parse::port_flag)
                    .unwrap_or(8188);
                it.detail.push(format!(
                    "started by service {} on port {port} (service carried with your units)",
                    u.file_name().unwrap_or_default().to_string_lossy()
                ));
            }
        }
        it.parts = super::parts::comfy_parts(ctx, dir, &venv_list, &service_list);
        let on_root = on_root_mount(dir);
        if on_root {
            it.detail.push(
                "on the root file system: a reinstall that formats / loses it unless /home is kept"
                    .into(),
            );
        }
        inv.items.push(it);
    }
}
