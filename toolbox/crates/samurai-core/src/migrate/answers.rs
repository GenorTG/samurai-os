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
            None => EspPlan::Undecided(match small {
                Some(e) => format!("the boot partition {} is smaller than 1 GiB and there is no swap partition to turn into a new one", e.path),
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
        "\n[items]\nselected = {}\nkeep_machine_id = {}\nexclude = {}\n",
        list(&a.items),
        a.keep_machine_id,
        list(&a.exclude)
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
