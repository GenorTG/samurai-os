//! Map the source system's explicitly installed packages onto what Samurai can install.
//!
//! Samurai's package sources (spec 02): Arch core/extra/multilib, CachyOS below Arch, the signed
//! [samurai] repo, opt-in Chaotic-AUR, and the AUR through yay. A package keeps its name when its
//! source repository is one of those; a distro's own repository (EndeavourOS, Garuda, ...) holds
//! branding and helpers that are either dropped or replaced by a Samurai equivalent.

use std::collections::BTreeMap;

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Disposition {
    /// Same name from the same kind of repository.
    Keep { repo: String },
    /// Needs Chaotic-AUR enabled on Samurai (`samurai adopt --with chaotic`).
    Chaotic,
    /// A distro package with a Samurai/Arch equivalent.
    Replace {
        with: &'static str,
        why: &'static str,
    },
    /// Distro branding/tooling Samurai replaces wholesale; nothing is installed for it.
    Drop { why: &'static str },
    /// Not in any repository (AUR or a local build): rebuilt with yay, reported to the user.
    Aur,
    /// A repository Samurai does not know: reported, never guessed.
    Unmapped { repo: String },
}

impl Disposition {
    pub fn kind(&self) -> &'static str {
        match self {
            Disposition::Keep { .. } => "keep",
            Disposition::Chaotic => "chaotic",
            Disposition::Replace { .. } => "replace",
            Disposition::Drop { .. } => "drop",
            Disposition::Aur => "aur",
            Disposition::Unmapped { .. } => "unmapped",
        }
    }
}

const ARCH_REPOS: &[&str] = &[
    "core",
    "extra",
    "multilib",
    "core-testing",
    "extra-testing",
    "multilib-testing",
];

/// Exact-name replacements: (source package, Samurai package, why).
const REPLACE: &[(&str, &str, &str)] = &[
    ("yay", "yay", "Samurai ships yay in [samurai]"),
    ("yay-bin", "yay", "Samurai ships yay in [samurai]"),
    ("garuda-update", "samurai-tools", "samurai update"),
    (
        "eos-update-notifier",
        "samurai-tools",
        "samurai update notifier",
    ),
    ("cachyos-hello", "samurai-tools", "samurai welcome"),
    ("cachyos-kernel-manager", "samurai-tools", "samurai kernel"),
    ("garuda-boot-options", "samurai-tools", "samurai boot"),
    (
        "garuda-settings-manager",
        "samurai-toolbox-gui",
        "the Samurai toolbox",
    ),
    ("garuda-welcome", "samurai-tools", "samurai welcome"),
    ("welcome", "samurai-tools", "samurai welcome"),
    (
        "cachyos-settings",
        "samurai-settings-system",
        "Samurai's system tuning",
    ),
    (
        "garuda-common-settings",
        "samurai-settings-system",
        "Samurai's system tuning",
    ),
    (
        "chwd",
        "samurai-chwd",
        "Samurai's chwd with its own profiles",
    ),
];

/// Name prefixes of distro branding/tooling, dropped (Samurai brings its own).
const DROP_PREFIXES: &[(&str, &str)] = &[
    ("endeavouros-", "EndeavourOS branding"),
    ("eos-", "EndeavourOS tooling"),
    ("garuda-", "Garuda branding/tooling"),
    ("cachyos-", "CachyOS branding/tooling"),
    ("manjaro-", "Manjaro tooling"),
    ("arcolinux-", "ArcoLinux tooling"),
];

pub fn map_one(name: &str, repo: Option<&str>) -> Disposition {
    if let Some((_, with, why)) = REPLACE.iter().find(|(n, _, _)| *n == name) {
        return Disposition::Replace { with, why };
    }
    if let Some((_, why)) = DROP_PREFIXES.iter().find(|(p, _)| name.starts_with(p)) {
        // CachyOS keyrings/mirrorlists are kept: Samurai uses the CachyOS repositories itself
        if !(name.starts_with("cachyos-")
            && (name.ends_with("keyring") || name.contains("mirrorlist")))
        {
            return Disposition::Drop { why };
        }
    }
    if let Some(r) = repo.filter(|r| !samurai_repo(r)) {
        if let Some(d) = distro_repo_rule(name, r) {
            return d;
        }
    }
    match repo {
        None => Disposition::Aur,
        Some(r) if ARCH_REPOS.contains(&r) => Disposition::Keep {
            repo: r.to_string(),
        },
        Some(r) if r.starts_with("cachyos") => Disposition::Keep {
            repo: "cachyos".to_string(),
        },
        Some("chaotic-aur") => Disposition::Chaotic,
        Some("samurai") => Disposition::Keep {
            repo: "samurai".to_string(),
        },
        Some(r) => Disposition::Unmapped {
            repo: r.to_string(),
        },
    }
}

/// `pacman -Sl` output -> package name -> repository (first repository wins, like pacman).
pub fn sync_index(sl: &str) -> BTreeMap<String, Vec<String>> {
    let mut idx: BTreeMap<String, Vec<String>> = BTreeMap::new();
    for line in sl.lines() {
        let mut w = line.split_whitespace();
        if let (Some(repo), Some(name)) = (w.next(), w.next()) {
            idx.entry(name.to_string())
                .or_default()
                .push(repo.to_string());
        }
    }
    idx
}

fn samurai_repo(r: &str) -> bool {
    ARCH_REPOS.contains(&r) || r.starts_with("cachyos") || r == "chaotic-aur" || r == "samurai"
}

/// The repository Samurai would install `name` from: pacman's first match, unless that is a
/// distro repository shadowing a package Arch/CachyOS/Chaotic also carry (Garuda's `dracut`).
pub fn effective_repo(repos: &[String]) -> Option<&str> {
    let first = repos.first()?;
    if samurai_repo(first) {
        return Some(first);
    }
    repos
        .iter()
        .find(|r| samurai_repo(r))
        .or(Some(first))
        .map(String::as_str)
}

pub fn map_all(
    explicit: &[String],
    index: &BTreeMap<String, Vec<String>>,
) -> Vec<(String, Disposition)> {
    explicit
        .iter()
        .map(|n| {
            let repo = index.get(n).and_then(|r| effective_repo(r));
            (n.clone(), map_one(n, repo))
        })
        .collect()
}

/// A package only a distro repository has: its kernels, boot loader themes and meta packages.
fn distro_repo_rule(name: &str, _repo: &str) -> Option<Disposition> {
    if name.starts_with("linux-") && name.ends_with("-headers") {
        return Some(Disposition::Replace {
            with: "linux-cachyos-headers",
            why: "Samurai's kernels",
        });
    }
    if name.starts_with("linux-") {
        return Some(Disposition::Replace {
            with: "linux-cachyos",
            why: "Samurai's kernels (samurai kernel)",
        });
    }
    if name.starts_with("grub-") || name == "grub" {
        return Some(Disposition::Replace {
            with: "limine",
            why: "Samurai boots with Limine (samurai boot)",
        });
    }
    if name.ends_with("-support") || name.ends_with("-meta") || name.ends_with("-tweaks") {
        return Some(Disposition::Drop {
            why: "distro meta package: its dependencies are marked explicit first, so nothing they pulled in is removed",
        });
    }
    None
}

/// Whole-system verdict for in-place adoption from the source distro's id (os-release ID/ID_LIKE).
pub fn adopt_supported(id: &str, id_like: &str) -> Result<(), &'static str> {
    match id {
        "manjaro" => Err("Manjaro holds packages back from Arch: its system cannot be moved to Arch's repositories in place; reinstall with a migration bundle"),
        "arch" | "endeavouros" | "cachyos" | "garuda" | "arcolinux" | "artix" | "samurai" => {
            if id == "artix" {
                Err("Artix has no systemd: reinstall with a migration bundle")
            } else {
                Ok(())
            }
        }
        _ if id_like.split_whitespace().any(|w| w == "arch") => Ok(()),
        _ => Err("not an Arch-based system"),
    }
}
