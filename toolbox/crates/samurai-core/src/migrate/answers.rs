//! `answers.toml`: every choice the migration wizard collects, read by the installer's
//! migration mode from the `SAMURAI-MIGRATE` partition of the prepared USB stick.
//!
//! No secrets live here: identity files come from the old root subvolume (same-disk btrfs) or
//! from the encrypted bundle (another disk or machine).

use super::model::{How, Inventory};
use super::pkgmap::Disposition;

pub const FORMAT: &str = "samurai-migrate-answers/1";

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Source {
    /// Same disk, btrfs: the installer creates a new root subvolume beside the old one and
    /// reads the selected state from the old root at install time.
    OldRoot,
    /// Another disk or machine: the state comes from the encrypted bundle on the stick.
    Bundle,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Encryption {
    None,
    /// `cryptsetup reencrypt --encrypt` of the whole btrfs partition (docs/MIGRATION.md).
    ReencryptInPlace,
}

/// Samurai keeps kernels on the ESP and needs at least 1 GiB there (installer planner).
pub const ESP_MIN: u64 = 1 << 30;
pub const NEW_ESP_MIB: u64 = 2048;

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum EspPlan {
    /// the existing ESP is large enough: share it
    Keep(String),
    /// the ESP is too small: this swap partition on the same disk becomes a new 2 GiB ESP
    ReplaceSwap(String),
    /// the ESP is too small and there is no swap partition: the installer makes the btrfs
    /// partition smaller and creates a new ESP in the freed room (the value: the old ESP,
    /// which is left as it is)
    ShrinkRoot(String),
    /// no way found: the wizard must ask (or the target is another disk)
    Undecided(String),
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Answers {
    pub host: String,
    /// whole disk holding the old root, its btrfs partition, and how /boot is provided
    pub device: String,
    pub root_partuuid: String,
    pub esp: EspPlan,
    /// what the old system subvolumes are renamed to (`@old-garuda`)
    pub old_prefix: String,
    pub source: Source,
    /// btrfs UUID of the partition that holds the old root (OldRoot)
    pub btrfs_uuid: String,
    pub old_root_subvol: String,
    pub new_root_subvol: String,
    /// subvolumes kept and mounted at the same path: (subvol, mount)
    pub keep_subvols: Vec<(String, String)>,
    pub items: Vec<String>,
    pub packages_keep: Vec<String>,
    pub packages_drop: Vec<String>,
    pub encryption: Encryption,
    /// "samurai" or "your-kde"
    pub default_desktop: String,
    pub keep_machine_id: bool,
    pub chaotic: bool,
    /// installs on kept drives the new system must not take over (`openclaw-node`)
    pub exclude: Vec<String>,
    /// catalog id of the old default browser: the installer's "Default browser" choice
    pub default_browser: Option<String>,
    /// entries left out of selected items: `<item-id>:<entry>` (a path, or a unit name)
    pub omit: Vec<String>,
}

fn system_subvol(mount: &str) -> bool {
    matches!(mount, "/" | "/var/cache" | "/var/log" | "/var/tmp" | "/tmp")
        || mount.starts_with("/run/")
}

/// The defaults the wizard starts from.
pub fn defaults(inv: &Inventory) -> Answers {
    let root = inv.subvolumes.iter().find(|(_, m)| m == "/");
    let btrfs_uuid = inv
        .volumes
        .iter()
        .find(|v| v.fstype == "btrfs" && v.mounts.iter().any(|m| m == "/"))
        .map(|v| v.uuid.clone())
        .unwrap_or_default();
    let root_vol = inv
        .volumes
        .iter()
        .find(|v| v.fstype == "btrfs" && v.mounts.iter().any(|m| m == "/"));
    let device = root_vol.map(|v| v.disk.clone()).unwrap_or_default();
    let same_disk = |v: &&super::model::Volume| !device.is_empty() && v.disk == device;
    let esp = match inv.volumes.iter().filter(same_disk).find(|v| v.esp) {
        Some(e) if e.size >= ESP_MIN => EspPlan::Keep(e.partuuid.clone()),
        small => match inv
            .volumes
            .iter()
            .filter(same_disk)
            .filter(|v| v.fstype == "swap" && v.size >= (NEW_ESP_MIB << 20))
            .max_by_key(|v| v.size)
        {
            Some(sw) => EspPlan::ReplaceSwap(sw.partuuid.clone()),
            None if small.is_some() && !btrfs_uuid.is_empty() => {
                EspPlan::ShrinkRoot(small.map(|e| e.partuuid.clone()).unwrap_or_default())
            }
            None => EspPlan::Undecided(match small {
                Some(e) => format!("the boot partition {} is smaller than 1 GiB and there is no btrfs or swap partition to make room for a new one", e.path),
                None => "no EFI system partition on the old system's disk".into(),
            }),
        },
    };
    let keep_subvols = inv
        .subvolumes
        .iter()
        .filter(|(s, m)| !system_subvol(m) && s != "/")
        .cloned()
        .collect();
    let (mut keep, mut drop) = (Vec::new(), Vec::new());
    for (n, d) in &inv.packages {
        match d {
            Disposition::Drop { .. } | Disposition::Unmapped { .. } => drop.push(n.clone()),
            _ if superseded_by_samurai(n) => drop.push(n.clone()),
            _ => keep.push(n.clone()),
        }
    }
    Answers {
        host: inv.host.clone(),
        device,
        root_partuuid: root_vol.map(|v| v.partuuid.clone()).unwrap_or_default(),
        esp,
        old_prefix: format!(
            "@old-{}",
            if inv.distro_id.is_empty() {
                "system"
            } else {
                &inv.distro_id
            }
        ),
        source: if root.is_some() && !btrfs_uuid.is_empty() {
            Source::OldRoot
        } else {
            Source::Bundle
        },
        btrfs_uuid,
        old_root_subvol: root
            .map(|r| r.0.trim_start_matches('/').to_string())
            .unwrap_or_default(),
        new_root_subvol: "@samurai".into(),
        keep_subvols,
        items: inv
            .items
            .iter()
            .filter(|i| i.default_on && i.how != How::Info)
            .map(|i| i.id.clone())
            .collect(),
        packages_keep: keep,
        chaotic: inv.packages.iter().any(|(_, d)| *d == Disposition::Chaotic),
        packages_drop: drop,
        encryption: Encryption::None,
        default_desktop: "samurai".into(),
        keep_machine_id: true,
        exclude: vec![],
        default_browser: inv
            .default_browser
            .as_deref()
            .and_then(super::parse::browser_catalog_id)
            .map(str::to_string),
        // conservative: whatever Samurai sets up itself or would fight with stays behind
        // (it is still on the old root); review entries are kept
        omit: inv
            .items
            .iter()
            .flat_map(|i| {
                i.flags
                    .iter()
                    .filter(|f| f.level.omitted_by_default())
                    .map(|f| super::conflicts::omit_key(&i.id, &f.entry))
            })
            .collect(),
    }
}

/// Packages a Samurai install replaces whatever repository they come from: Samurai boots with
/// Limine and the CachyOS kernels and takes snapshots itself, and firewalld is its firewall.
/// Kept, they would install a second boot loader, kernel or firewall (stealth-dragon, 2026-12-08).
pub fn superseded_by_samurai(name: &str) -> bool {
    matches!(
        name,
        "grub" | "update-grub" | "snapper-support" | "snapper-tools" | "ufw" | "gufw"
    ) || name.starts_with("grub-")
        || name.starts_with("os-prober")
        || name.starts_with("linux-garuda")
        || name.starts_with("linux-zen")
}

/// Packages that only serve a service item: skipping the item drops them too, unless the user
/// keeps one by name (`--keep-pkg`). (item id, exact names, name prefixes)
const SERVICE_PACKAGES: &[(&str, &[&str], &[&str])] = &[
    (
        "services.docker",
        &[
            "docker",
            "containerd",
            "nvidia-container-toolkit",
            "lazydocker",
        ],
        &["docker-"],
    ),
    ("services.podman", &["podman", "buildah"], &["podman-"]),
    (
        "services.libvirt",
        &[
            "libvirt",
            "virt-manager",
            "virt-viewer",
            "virt-install",
            "edk2-ovmf",
        ],
        &["qemu-", "libvirt-"],
    ),
];

fn serves(name: &str, exact: &[&str], prefixes: &[&str]) -> bool {
    exact.contains(&name) || prefixes.iter().any(|p| name.starts_with(p))
}

/// The service item a package belongs to: dropped with it when that item is skipped.
pub fn service_of(name: &str) -> Option<&'static str> {
    SERVICE_PACKAGES
        .iter()
        .find(|(_, exact, prefixes)| serves(name, exact, prefixes))
        .map(|(item, _, _)| *item)
}

/// The wizard's choices on top of [`defaults`] (`samurai migrate answers --desktop … --skip …`).
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Choices {
    pub desktop: Option<String>,
    pub encryption: Option<Encryption>,
    /// item ids or prefixes removed from the selection
    pub skip: Vec<String>,
    /// item ids added to the selection
    pub add: Vec<String>,
    pub drop_pkgs: Vec<String>,
    pub keep_pkgs: Vec<String>,
    pub chaotic: Option<bool>,
    pub exclude: Vec<String>,
    /// the user confirmed a backup of irreplaceable data (required for reencryption)
    pub backup_confirmed: bool,
    /// entries to leave out (`<item-id>:<entry>`)
    pub omit: Vec<String>,
    /// entries to keep although the conflict check omits them by default
    pub keep_entry: Vec<String>,
}

pub fn parse_encryption(v: &str) -> Result<Encryption, String> {
    match v {
        "none" => Ok(Encryption::None),
        "reencrypt-in-place" => Ok(Encryption::ReencryptInPlace),
        o => Err(format!("--encryption: none|reencrypt-in-place, not {o}")),
    }
}

fn matches_id(id: &str, pat: &str) -> bool {
    id == pat || id.starts_with(&format!("{pat}."))
}

/// Apply the wizard's choices; errors name the choice that cannot be honoured.
pub fn apply(a: &mut Answers, c: &Choices) -> Result<(), String> {
    if let Some(d) = &c.desktop {
        if d != "samurai" && d != "your-kde" {
            return Err(format!("--desktop: samurai|your-kde, not {d}"));
        }
        a.default_desktop = d.clone();
    }
    if let Some(e) = c.encryption {
        if e == Encryption::ReencryptInPlace && !c.backup_confirmed {
            return Err("encrypting in place rewrites the whole partition: confirm a backup of anything irreplaceable (--backup-confirmed)".into());
        }
        a.encryption = e;
    }
    a.items.retain(|i| !c.skip.iter().any(|p| matches_id(i, p)));
    for i in &c.add {
        if !a.items.contains(i) {
            a.items.push(i.clone());
        }
    }
    // a skipped service takes its packages along ("Docker packages kept while Docker is skipped")
    for (item, exact, prefixes) in SERVICE_PACKAGES {
        let skipped =
            c.skip.iter().any(|p| matches_id(item, p)) && !a.items.iter().any(|i| i == item);
        if !skipped {
            continue;
        }
        // its data under /var/lib stays behind as well
        if let Some((_, data)) = super::leftover::SERVICE_DATA
            .iter()
            .find(|(i, _)| i == item)
        {
            a.items.retain(|i| !data.contains(&i.as_str()));
        }
        let gone: Vec<String> = a
            .packages_keep
            .iter()
            .filter(|p| serves(p, exact, prefixes))
            .cloned()
            .collect();
        a.packages_keep.retain(|p| !gone.contains(p));
        for p in gone {
            if !a.packages_drop.contains(&p) {
                a.packages_drop.push(p);
            }
        }
    }
    for p in &c.drop_pkgs {
        a.packages_keep.retain(|k| k != p);
        if !a.packages_drop.contains(p) {
            a.packages_drop.push(p.clone());
        }
    }
    for p in &c.keep_pkgs {
        a.packages_drop.retain(|k| k != p);
        if !a.packages_keep.contains(p) {
            a.packages_keep.push(p.clone());
        }
    }
    if let Some(ch) = c.chaotic {
        a.chaotic = ch;
    }
    for e in &c.exclude {
        if !a.exclude.contains(e) {
            a.exclude.push(e.clone());
        }
    }
    for k in c.omit.iter().chain(&c.keep_entry) {
        valid_omit_key(k)?;
    }
    a.omit.retain(|k| !c.keep_entry.contains(k));
    for k in &c.omit {
        if !a.omit.contains(k) && !c.keep_entry.contains(k) {
            a.omit.push(k.clone());
        }
    }
    Ok(())
}

/// `<item-id>:<entry>`, one line, no NUL (the installer passes each one as an argument).
pub fn valid_omit_key(k: &str) -> Result<(), String> {
    match k.split_once(':') {
        Some((id, e)) if !id.is_empty() && !e.is_empty() && !k.contains(['\n', '\0']) => Ok(()),
        _ => Err(format!(
            "entry key must be <item-id>:<entry> on one line, not {k:?}"
        )),
    }
}

fn q(s: &str) -> String {
    super::model::jstr(s) // a JSON string is a valid TOML basic string
}

fn list(v: &[String]) -> String {
    format!(
        "[{}]",
        v.iter().map(|s| q(s)).collect::<Vec<_>>().join(", ")
    )
}

pub fn to_toml(a: &Answers) -> String {
    let mut o = format!("format = {}\nhost = {}\n\n[disk]\n", q(FORMAT), q(&a.host));
    let (esp_action, esp_part) = match &a.esp {
        EspPlan::Keep(p) => ("keep", p.as_str()),
        EspPlan::ReplaceSwap(p) => ("replace-swap", p.as_str()),
        EspPlan::ShrinkRoot(p) => ("shrink-root", p.as_str()),
        EspPlan::Undecided(why) => ("undecided", why.as_str()),
    };
    o.push_str(&format!(
        "device = {}\nroot_partuuid = {}\nesp = {}\nesp_partuuid = {}\nold_prefix = {}\n",
        q(&a.device),
        q(&a.root_partuuid),
        q(esp_action),
        q(esp_part),
        q(&a.old_prefix)
    ));
    o.push_str(&format!(
        "source = {}\nbtrfs_uuid = {}\nold_root = {}\nnew_root = {}\nencryption = {}\n",
        q(match a.source {
            Source::OldRoot => "old-root",
            Source::Bundle => "bundle",
        }),
        q(&a.btrfs_uuid),
        q(&a.old_root_subvol),
        q(&a.new_root_subvol),
        q(match a.encryption {
            Encryption::None => "none",
            Encryption::ReencryptInPlace => "reencrypt-in-place",
        }),
    ));
    for (s, m) in &a.keep_subvols {
        o.push_str(&format!(
            "\n[[disk.keep]]\nsubvol = {}\nmount = {}\n",
            q(s),
            q(m)
        ));
    }
    o.push_str(&format!(
        "\n[items]\nselected = {}\nkeep_machine_id = {}\nexclude = {}\nomit = {}\n",
        list(&a.items),
        a.keep_machine_id,
        list(&a.exclude),
        list(&a.omit)
    ));
    o.push_str(&format!(
        "\n[packages]\nchaotic = {}\nkeep = {}\ndrop = {}\n",
        a.chaotic,
        list(&a.packages_keep),
        list(&a.packages_drop)
    ));
    if let Some(b) = &a.default_browser {
        o.push_str(&format!("\n[apps]\ndefault_browser = {}\n", q(b)));
    }
    o.push_str(&format!(
        "\n[desktop]\ndefault = {}\nsessions = [\"samurai\", \"your-kde\"]\n",
        q(&a.default_desktop)
    ));
    o
}

/// The wizard-relevant part of a saved `answers.toml` as JSON, so the app can load it again.
/// Every list is written as a one-line JSON array by [`to_toml`], so a line is its own JSON.
pub fn show_json(text: &str) -> Result<String, String> {
    let val = |key: &str| -> Option<&str> {
        text.lines()
            .find_map(|l| l.strip_prefix(key).and_then(|r| r.strip_prefix(" = ")))
    };
    let arr = |key: &str| val(key).filter(|v| v.starts_with('[')).unwrap_or("[]");
    let s = |key: &str, d: &str| val(key).map(str::to_string).unwrap_or_else(|| q(d));
    if val("format").is_none() {
        return Err("not a Samurai answers file".into());
    }
    Ok(format!(
        "{{\"selected\": {}, \"omit\": {}, \"keep\": {}, \"drop\": {}, \"desktop\": {}, \"encryption\": {}}}",
        arr("selected"),
        arr("omit"),
        arr("keep"),
        arr("drop"),
        s("default", "samurai"),
        s("encryption", "none")
    ))
}

/// Answers for an in-place migration name the root partition and the one that becomes the boot
/// partition by PARTUUID. An empty one (a scan that could not read them) would only fail much
/// later, in the installer, with no reason shown: refuse it where the answers are written.
pub fn check_partitions(a: &Answers) -> Result<(), String> {
    if a.source != Source::OldRoot {
        return Ok(());
    }
    let esp_empty = match &a.esp {
        EspPlan::Keep(p) | EspPlan::ReplaceSwap(p) => p.is_empty(),
        // only informative: the old ESP is not touched
        EspPlan::ShrinkRoot(_) => false,
        EspPlan::Undecided(_) => false,
    };
    if a.root_partuuid.is_empty() || esp_empty {
        return Err("the scan could not read the partition IDs (PARTUUID) of the root or boot \
                    partition: scan again as administrator (the app's first button) and save the answers again"
            .into());
    }
    Ok(())
}
