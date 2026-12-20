//! The installer's view of the old system: its root subvolume mounted read-only at install
//! time (same-disk btrfs migration). Nothing goes stale between preparing the stick and
//! installing, and no secret ever leaves the disk: the old root IS the stage `import` copies
//! from. Home directories are not items here: `/home` is a kept subvolume, already in place.

use super::bundle::{self, Plan};
use super::model::{How, Inventory, Item};
use super::{parse, pkgmap, scan};
use std::fs;
use std::path::{Path, PathBuf};

fn rooted(root: &Path, abs: &str) -> PathBuf {
    root.join(abs.trim_start_matches('/'))
}

fn exists(root: &Path, abs: &str) -> bool {
    fs::symlink_metadata(rooted(root, abs)).is_ok()
}

fn pacman(old: &Path, args: &[&str]) -> String {
    let (r, db) = (
        old.display().to_string(),
        old.join("var/lib/pacman").display().to_string(),
    );
    let mut a = vec!["pacman", "--root", &r, "--dbpath", &db];
    a.extend_from_slice(args);
    scan::run(&a).unwrap_or_default()
}

fn item(
    id: &str,
    cat: &'static str,
    label: &str,
    paths: &[&str],
    old: &Path,
    secret: bool,
) -> Item {
    let mut it = Item::new(id, cat, label, How::Copy);
    it.paths = paths
        .iter()
        .filter(|p| exists(old, p))
        .map(|p| p.to_string())
        .collect();
    it.secret = secret;
    it
}

fn names_in(dir: &Path) -> Vec<String> {
    let mut v: Vec<String> = fs::read_dir(dir)
        .map(|rd| {
            rd.flatten()
                .map(|e| e.file_name().to_string_lossy().into_owned())
                .collect()
        })
        .unwrap_or_default();
    v.sort();
    v
}

/// The system-level inventory of the old root at `old`.
pub fn inventory(old: &Path, keep_machine_id: bool) -> Inventory {
    let mut inv = Inventory::default();
    let os = parse::os_release(&fs::read_to_string(old.join("etc/os-release")).unwrap_or_default());
    inv.distro = os.get("PRETTY_NAME").cloned().unwrap_or_default();
    inv.distro_id = os.get("ID").cloned().unwrap_or_default();
    inv.host = fs::read_to_string(old.join("etc/hostname"))
        .unwrap_or_default()
        .trim()
        .into();

    // packages, mapped with the old system's own sync databases (as the live scan does)
    let explicit: Vec<String> = pacman(old, &["-Qqe"])
        .lines()
        .map(str::to_string)
        .filter(|l| !l.is_empty())
        .collect();
    let index = pkgmap::sync_index(&pacman(old, &["-Sl"]));
    inv.packages = pkgmap::map_all(&explicit, &index);
    inv.items.push(Item::new(
        "packages.explicit",
        "packages",
        "explicitly installed packages",
        How::Copy,
    ));

    let users = [
        "/etc/passwd",
        "/etc/group",
        "/etc/shadow",
        "/etc/gshadow",
        "/etc/subuid",
        "/etc/subgid",
    ];
    inv.items.push(item(
        "config.users",
        "system config",
        "users, groups and uids",
        &users,
        old,
        true,
    ));
    let locale = [
        "/etc/hostname",
        "/etc/locale.conf",
        "/etc/vconsole.conf",
        "/etc/localtime",
    ];
    inv.items.push(item(
        "config.locale",
        "system config",
        "hostname, locale, keymap, timezone",
        &locale,
        old,
        false,
    ));
    inv.items.push(item(
        "config.fstab",
        "system config",
        "fstab/crypttab entries of kept drives",
        &["/etc/fstab", "/etc/crypttab"],
        old,
        false,
    ));
    let mut etc = Item::new(
        "config.etc-modified",
        "system config",
        "/etc files you changed",
        How::Copy,
    );
    etc.paths = parse::modified_backup_files(&pacman(old, &["-Qii"]))
        .into_iter()
        .map(|(_, p)| format!("/{}", p.trim_start_matches('/')))
        .collect();
    inv.items.push(etc);
    inv.items.push(item(
        "config.networkmanager",
        "system config",
        "NetworkManager connections",
        &["/etc/NetworkManager/system-connections"],
        old,
        true,
    ));
    inv.items.push(item(
        "config.opensnitch",
        "system config",
        "OpenSnitch rules and config",
        &["/etc/opensnitchd"],
        old,
        false,
    ));
    inv.items.push(item(
        "config.firewall",
        "system config",
        "firewall rules",
        &["/etc/firewalld", "/etc/ufw", "/etc/nftables.conf"],
        old,
        false,
    ));

    let mut keys: Vec<String> = names_in(&old.join("etc/ssh"))
        .into_iter()
        .filter(|n| n.starts_with("ssh_host_"))
        .map(|n| format!("/etc/ssh/{n}"))
        .collect();
    keys.extend(
        ["/etc/ssh/sshd_config".to_string()]
            .into_iter()
            .filter(|p| exists(old, p)),
    );
    keys.extend(
        names_in(&old.join("etc/ssh/sshd_config.d"))
            .into_iter()
            .map(|n| format!("/etc/ssh/sshd_config.d/{n}")),
    );
    let mut it = Item::new(
        "identity.ssh-host-keys",
        "identity",
        "sshd host keys",
        How::Copy,
    );
    it.paths = keys;
    it.secret = true;
    inv.items.push(it);
    inv.items.push(item(
        "identity.tailscale",
        "identity",
        "Tailscale node state",
        &["/var/lib/tailscale/tailscaled.state"],
        old,
        true,
    ));
    let mut mid = item(
        "identity.machine-id",
        "identity",
        "machine-id",
        &["/etc/machine-id"],
        old,
        false,
    );
    mid.default_on = keep_machine_id;
    inv.items.push(mid);

    let users = names_in(&old.join("var/lib/systemd/linger"));
    if !users.is_empty() {
        let mut it = Item::new(
            "identity.linger",
            "identity",
            "user lingering (their user services keep running without a login)",
            How::Copy,
        );
        it.paths = users
            .iter()
            .map(|u| format!("/var/lib/systemd/linger/{u}"))
            .collect();
        it.detail = users;
        inv.items.push(it);
    }

    let mut custom = Item::new(
        "services.system-custom",
        "services",
        "your own system units",
        How::Copy,
    );
    let unit_dir = old.join("etc/systemd/system");
    custom.paths = fs::read_dir(&unit_dir)
        .map(|rd| {
            rd.flatten()
                .filter(|e| {
                    let n = e.file_name().to_string_lossy().into_owned();
                    let t = e.file_type();
                    (t.as_ref().is_ok_and(|t| t.is_file())
                        && [".service", ".timer", ".socket", ".mount", ".path"]
                            .iter()
                            .any(|x| n.ends_with(x)))
                        || (t.is_ok_and(|t| t.is_dir()) && n.ends_with(".d"))
                })
                .map(|e| format!("/etc/systemd/system/{}", e.file_name().to_string_lossy()))
                .collect()
        })
        .unwrap_or_default();
    custom.paths.sort();
    inv.items.push(custom);
    let mut en = Item::new(
        "services.system-enabled",
        "services",
        "enabled system units",
        How::Copy,
    );
    en.detail = parse::enabled_units(
        &scan::run(&[
            "systemctl",
            &format!("--root={}", old.display()),
            "list-unit-files",
            "--no-legend",
            "--no-pager",
            "--state=enabled",
        ])
        .unwrap_or_default(),
    );
    inv.items.push(en);
    inv.items.push(item(
        "services.libvirt",
        "services",
        "libvirt VM definitions",
        &["/etc/libvirt/qemu"],
        old,
        false,
    ));
    for (id, label, dirs) in [
        (
            "services.docker",
            "Docker containers, images and volumes",
            &["var/lib/docker", "var/lib/containerd"][..],
        ),
        (
            "services.podman",
            "Podman containers",
            &["var/lib/containers"][..],
        ),
    ] {
        if dirs.iter().any(|d| old.join(d).is_dir()) {
            inv.items.push(Item::new(id, "services", label, How::Keep));
        }
    }
    let mut fp = Item::new(
        "packages.flatpak",
        "packages",
        "Flatpak apps (after the first boot)",
        How::Copy,
    );
    fp.detail = names_in(&old.join("var/lib/flatpak/app"));
    if !fp.detail.is_empty() {
        inv.items.push(fp);
    }
    inv.items.extend(super::leftover::scan(old));
    super::parts::leftover_parts(&mut inv);
    inv
}

/// The manifest `import` reads, for the items the wizard selected (`selected` empty: all).
pub fn manifest(old: &Path, selected: &[String], keep_machine_id: bool) -> String {
    let inv = inventory(old, keep_machine_id);
    let chosen =
        |i: &Item| (selected.is_empty() && i.default_on) || selected.iter().any(|s| s == &i.id);
    let plan = Plan {
        items: inv
            .items
            .iter()
            .filter(|i| chosen(i) || (i.id == "identity.machine-id" && keep_machine_id))
            .map(|i| {
                (
                    i.id.clone(),
                    i.paths.iter().filter(|p| exists(old, p)).cloned().collect(),
                    vec![],
                )
            })
            .collect(),
    };
    bundle::manifest_json(&inv, &plan, &[], &[], "install-time")
}
