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

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Answers {
    pub host: String,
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
        "\n[items]\nselected = {}\nkeep_machine_id = {}\n",
        list(&a.items),
        a.keep_machine_id
    ));
    o.push_str(&format!(
        "\n[packages]\nchaotic = {}\nkeep = {}\ndrop = {}\n",
        a.chaotic,
        list(&a.packages_keep),
        list(&a.packages_drop)
    ));
    o.push_str(&format!(
        "\n[desktop]\ndefault = {}\nsessions = [\"samurai\", \"your-kde\"]\n",
        q(&a.default_desktop)
    ));
    o
}
