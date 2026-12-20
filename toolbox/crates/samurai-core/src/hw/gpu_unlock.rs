//! `samurai hw gpu-unlock` (spec 07, ADR-0008): optional FP16/BF16/TF32 tensor-throughput unlock
//! for supported consumer NVIDIA cards. Off by default, offered only when a compatible card is
//! present. The `samurai-gpu-unlock` package builds and installs the kernel module and firmware
//! once (on this machine, never published: ADR-0008); this module only toggles the
//! `gpu_unlock.targets=` kernel parameter through `samurai boot` and reports state. No firmware,
//! source or built module is read or written here.
//!
//! Recipe sources (spec 07, decided 2026-11-17): `Source::Upstream` cards use the pinned
//! `Zagitta/gpu-unlock` commit as it ships; `Source::Fork` cards (Turing) use that same pinned
//! commit with one reviewed, pinned community patch applied by the package
//! (`pkgbuilds/samurai-gpu-unlock/REVIEW.md`), because the commit's own compiled-in Turing support
//! is reported broken (upstream issues #242, #345, #379 at the time of review). Every recipe is
//! "untested, potentially unstable" until validated on real hardware; none has been here.
//!
//! Safety: the module never receives `targets=all`, only the exact PCI addresses of cards this
//! table recognizes (spec 07). An unsupported card, however many are in the machine, is simply
//! never listed and so is never touched; the real refusals are a missing package, a kernel
//! parameter samurai cannot edit yet (GRUB), or an NVIDIA driver samurai does not manage (the
//! same unmanaged-driver bucket `samurai hw apply` already refuses).

use super::devices::{self, Device};
use super::plan::{self, Branch};
use crate::boot::{self, settings::Change};
use crate::health::json_escape;
use crate::health::system::System;
use crate::health::{Issue, Outcome};

pub const PACKAGE: &str = "samurai-gpu-unlock";
/// Built locally by `samurai-gpu-unlock-build` (ADR-0008): never published, never in the repo.
const BUILT_PACKAGES: [&str; 2] = ["gpu-unlock-dkms", "gpu-unlock-firmware"];
const BUILDER: &str = "samurai-gpu-unlock-build";
pub const PARAM_KEY: &str = "gpu_unlock.targets";
const UNREADABLE_BOOT: &str =
    "/boot cannot be read (run as root, and check that the ESP is mounted)";
const SECUREBOOT_VAR: &str =
    "/sys/firmware/efi/efivars/SecureBoot-8be4df61-93ca-11d2-aa0d-00e098032b8c";

pub const USAGE: &str = "usage: samurai hw gpu-unlock <status|build|enable|disable> [options]

Optional FP16/BF16/TF32 tensor-throughput unlock for supported NVIDIA cards (spec 07). Off by
default; builds and runs only on this machine (ADR-0008). Every recipe is labelled untested,
potentially unstable until validated on real hardware.

  status [--json]            compatible cards, their recipe source, current targets, Secure Boot
  build [--dry-run] [--yes]  install the samurai-gpu-unlock package and any missing kernel
                             headers, then build the module and firmware on this machine
                             (downloads from nvidia.com)
  enable [--card <addr>]... [--dry-run] [--yes] [--json]
                             with no --card: target every compatible card (replaces the target
                             list). With --card (repeatable): add that card to whatever is
                             already targeted, so toggling one card never drops a sibling.
                             Shows the plan first; --yes applies it.
    --card <addr>            target this PCI address (e.g. 0000:01:00.0); repeatable
  disable [--card <addr>]... [--dry-run] [--yes]
                             with no --card: remove the kernel parameter entirely (clean
                             disable; does not uninstall). With --card (repeatable): remove just
                             that card, keeping any other targeted card.

Exit codes: 0 done or nothing to do, 1 failed or refused, 2 usage error.
";

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Source {
    Upstream,
    Fork,
}

impl Source {
    pub fn as_str(self) -> &'static str {
        match self {
            Source::Upstream => "upstream",
            Source::Fork => "fork",
        }
    }
}

struct Recipe {
    device: &'static str,
    family: &'static str,
    source: Source,
}

/// Zagitta/gpu-unlock `kernel/gpu_unlock/recipes.c` at the pinned commit (`gu_card` table),
/// `pkgbuilds/samurai-gpu-unlock/PKGBUILD`'s `_commit`. GA100 carries no PCI id there (datacenter
/// A100 only) and is left out. Turing ids are the same table that commit ships; only the unlock
/// *mechanism* for them comes from the pinned fork patch (`Source::Fork`).
const RECIPES: &[Recipe] = &[
    // Turing TU102/TU104/TU106 (RTX 20): fork-patched (upstream's own code at the pin is broken).
    Recipe {
        device: "1e03",
        family: "TU102",
        source: Source::Fork,
    },
    Recipe {
        device: "1e04",
        family: "TU102",
        source: Source::Fork,
    },
    Recipe {
        device: "1e07",
        family: "TU102",
        source: Source::Fork,
    },
    Recipe {
        device: "1e2d",
        family: "TU102",
        source: Source::Fork,
    },
    Recipe {
        device: "1e2e",
        family: "TU102",
        source: Source::Fork,
    },
    Recipe {
        device: "1e81",
        family: "TU104",
        source: Source::Fork,
    },
    Recipe {
        device: "1e82",
        family: "TU104",
        source: Source::Fork,
    },
    Recipe {
        device: "1e84",
        family: "TU104",
        source: Source::Fork,
    },
    Recipe {
        device: "1e87",
        family: "TU104",
        source: Source::Fork,
    },
    Recipe {
        device: "1e89",
        family: "TU104",
        source: Source::Fork,
    },
    Recipe {
        device: "1ec2",
        family: "TU104",
        source: Source::Fork,
    },
    Recipe {
        device: "1ec7",
        family: "TU104",
        source: Source::Fork,
    },
    Recipe {
        device: "1f02",
        family: "TU106",
        source: Source::Fork,
    },
    Recipe {
        device: "1f03",
        family: "TU106",
        source: Source::Fork,
    },
    Recipe {
        device: "1f06",
        family: "TU106",
        source: Source::Fork,
    },
    Recipe {
        device: "1f07",
        family: "TU106",
        source: Source::Fork,
    },
    Recipe {
        device: "1f08",
        family: "TU106",
        source: Source::Fork,
    },
    Recipe {
        device: "1f42",
        family: "TU106",
        source: Source::Fork,
    },
    Recipe {
        device: "1f47",
        family: "TU106",
        source: Source::Fork,
    },
    // Ampere GA102/GA103/GA104/GA106 (RTX 30): upstream, the longest-tested family.
    Recipe {
        device: "2200",
        family: "GA102",
        source: Source::Upstream,
    },
    Recipe {
        device: "2203",
        family: "GA102",
        source: Source::Upstream,
    },
    Recipe {
        device: "2204",
        family: "GA102",
        source: Source::Upstream,
    },
    Recipe {
        device: "2205",
        family: "GA102",
        source: Source::Upstream,
    },
    Recipe {
        device: "2206",
        family: "GA102",
        source: Source::Upstream,
    },
    Recipe {
        device: "2207",
        family: "GA102",
        source: Source::Upstream,
    },
    Recipe {
        device: "2208",
        family: "GA102",
        source: Source::Upstream,
    },
    Recipe {
        device: "220a",
        family: "GA102",
        source: Source::Upstream,
    },
    Recipe {
        device: "220d",
        family: "GA102",
        source: Source::Upstream,
    },
    Recipe {
        device: "2216",
        family: "GA102",
        source: Source::Upstream,
    },
    Recipe {
        device: "222b",
        family: "GA102",
        source: Source::Upstream,
    },
    Recipe {
        device: "222f",
        family: "GA102",
        source: Source::Upstream,
    },
    Recipe {
        device: "2414",
        family: "GA103",
        source: Source::Upstream,
    },
    Recipe {
        device: "2480",
        family: "GA104",
        source: Source::Upstream,
    },
    Recipe {
        device: "2482",
        family: "GA104",
        source: Source::Upstream,
    },
    Recipe {
        device: "2483",
        family: "GA104",
        source: Source::Upstream,
    },
    Recipe {
        device: "2484",
        family: "GA104",
        source: Source::Upstream,
    },
    Recipe {
        device: "2486",
        family: "GA104",
        source: Source::Upstream,
    },
    Recipe {
        device: "2487",
        family: "GA104",
        source: Source::Upstream,
    },
    Recipe {
        device: "2488",
        family: "GA104",
        source: Source::Upstream,
    },
    Recipe {
        device: "2489",
        family: "GA104",
        source: Source::Upstream,
    },
    Recipe {
        device: "248a",
        family: "GA104",
        source: Source::Upstream,
    },
    Recipe {
        device: "248c",
        family: "GA104",
        source: Source::Upstream,
    },
    Recipe {
        device: "248d",
        family: "GA104",
        source: Source::Upstream,
    },
    Recipe {
        device: "248e",
        family: "GA104",
        source: Source::Upstream,
    },
    Recipe {
        device: "249c",
        family: "GA104",
        source: Source::Upstream,
    },
    Recipe {
        device: "249d",
        family: "GA104",
        source: Source::Upstream,
    },
    Recipe {
        device: "249f",
        family: "GA104",
        source: Source::Upstream,
    },
    Recipe {
        device: "24a0",
        family: "GA104",
        source: Source::Upstream,
    },
    Recipe {
        device: "24a4",
        family: "GA104",
        source: Source::Upstream,
    },
    Recipe {
        device: "24ac",
        family: "GA104",
        source: Source::Upstream,
    },
    Recipe {
        device: "24ad",
        family: "GA104",
        source: Source::Upstream,
    },
    Recipe {
        device: "24af",
        family: "GA104",
        source: Source::Upstream,
    },
    Recipe {
        device: "24bf",
        family: "GA104",
        source: Source::Upstream,
    },
    Recipe {
        device: "24c0",
        family: "GA104",
        source: Source::Upstream,
    },
    Recipe {
        device: "24c7",
        family: "GA104",
        source: Source::Upstream,
    },
    Recipe {
        device: "24c8",
        family: "GA104",
        source: Source::Upstream,
    },
    Recipe {
        device: "24c9",
        family: "GA104",
        source: Source::Upstream,
    },
    Recipe {
        device: "24dc",
        family: "GA104",
        source: Source::Upstream,
    },
    Recipe {
        device: "24dd",
        family: "GA104",
        source: Source::Upstream,
    },
    Recipe {
        device: "24df",
        family: "GA104",
        source: Source::Upstream,
    },
    Recipe {
        device: "24e0",
        family: "GA104",
        source: Source::Upstream,
    },
    Recipe {
        device: "2501",
        family: "GA106",
        source: Source::Upstream,
    },
    Recipe {
        device: "2503",
        family: "GA106",
        source: Source::Upstream,
    },
    Recipe {
        device: "2504",
        family: "GA106",
        source: Source::Upstream,
    },
    Recipe {
        device: "2505",
        family: "GA106",
        source: Source::Upstream,
    },
    Recipe {
        device: "2507",
        family: "GA106",
        source: Source::Upstream,
    },
    Recipe {
        device: "2508",
        family: "GA106",
        source: Source::Upstream,
    },
    Recipe {
        device: "2509",
        family: "GA106",
        source: Source::Upstream,
    },
    Recipe {
        device: "252f",
        family: "GA106",
        source: Source::Upstream,
    },
    Recipe {
        device: "2544",
        family: "GA106",
        source: Source::Upstream,
    },
    // Ada AD102/AD103/AD104/AD106/AD107 (RTX 40, 4090 and non-4090 alike): upstream.
    Recipe {
        device: "2684",
        family: "AD102",
        source: Source::Upstream,
    },
    Recipe {
        device: "2685",
        family: "AD102",
        source: Source::Upstream,
    },
    Recipe {
        device: "2689",
        family: "AD102",
        source: Source::Upstream,
    },
    Recipe {
        device: "2702",
        family: "AD103",
        source: Source::Upstream,
    },
    Recipe {
        device: "2704",
        family: "AD103",
        source: Source::Upstream,
    },
    Recipe {
        device: "2705",
        family: "AD103",
        source: Source::Upstream,
    },
    Recipe {
        device: "2709",
        family: "AD103",
        source: Source::Upstream,
    },
    Recipe {
        device: "2757",
        family: "AD103",
        source: Source::Upstream,
    },
    Recipe {
        device: "2782",
        family: "AD104",
        source: Source::Upstream,
    },
    Recipe {
        device: "2783",
        family: "AD104",
        source: Source::Upstream,
    },
    Recipe {
        device: "2786",
        family: "AD104",
        source: Source::Upstream,
    },
    Recipe {
        device: "2803",
        family: "AD106",
        source: Source::Upstream,
    },
    Recipe {
        device: "2805",
        family: "AD106",
        source: Source::Upstream,
    },
    Recipe {
        device: "2882",
        family: "AD107",
        source: Source::Upstream,
    },
    Recipe {
        device: "28a0",
        family: "AD107",
        source: Source::Upstream,
    },
    Recipe {
        device: "28e0",
        family: "AD107",
        source: Source::Upstream,
    },
    Recipe {
        device: "28e1",
        family: "AD107",
        source: Source::Upstream,
    },
];

fn recipe(device: &str) -> Option<&'static Recipe> {
    RECIPES.iter().find(|r| r.device == device)
}

/// `None`: not booted with UEFI (Secure Boot cannot apply). `Some(_)`: on or off.
pub fn secure_boot_on(sys: &dyn System) -> Option<bool> {
    if !sys.exists("/sys/firmware/efi") {
        return None;
    }
    sys.read(SECUREBOOT_VAR)?.as_bytes().get(4).map(|b| *b == 1)
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Card {
    pub addr: String,
    pub label: String,
    pub device: String,
    pub boot_vga: bool,
    pub family: Option<String>,
    pub source: Option<String>,
    pub targeted: bool,
}

impl Card {
    pub fn compatible(&self) -> bool {
        self.family.is_some()
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Status {
    pub package_installed: bool,
    pub built: bool,
    pub module_loaded: bool,
    pub secure_boot: Option<bool>,
    pub nvidia_managed: bool,
    /// False without root (the ESP is root-only): targets and the loader are then unknown.
    pub boot_readable: bool,
    pub boot_editable: bool,
    /// Installed kernels (package base) without headers: DKMS silently builds nothing for them.
    pub missing_headers: Vec<String>,
    pub cards: Vec<Card>,
}

impl Status {
    pub fn any_compatible(&self) -> bool {
        self.cards.iter().any(Card::compatible)
    }

    pub fn targets(&self) -> Vec<String> {
        self.cards
            .iter()
            .filter(|c| c.targeted)
            .map(|c| c.addr.clone())
            .collect()
    }
}

/// `gpu_unlock.targets=` of the current kernel parameters, parsed as addresses.
fn current_targets(sys: &dyn System) -> Vec<String> {
    let Ok(state) = boot::settings::state(sys) else {
        return Vec::new();
    };
    let Some(params) = state.params else {
        return Vec::new();
    };
    params
        .split_whitespace()
        .find_map(|w| w.strip_prefix(&format!("{PARAM_KEY}=")))
        .map(|v| v.split(',').map(str::to_string).collect())
        .unwrap_or_default()
}

fn package_installed(sys: &dyn System) -> bool {
    plan::installed_packages(sys).is_ok_and(|p| p.iter().any(|n| n == PACKAGE))
}

/// `gpu-unlock-dkms`/`gpu-unlock-firmware`: built once, locally, by
/// `samurai-gpu-unlock-build` (never published: ADR-0008).
fn built(sys: &dyn System) -> bool {
    let Ok(installed) = plan::installed_packages(sys) else {
        return false;
    };
    BUILT_PACKAGES
        .iter()
        .all(|p| installed.iter().any(|n| n == p))
}

fn missing_headers(sys: &dyn System) -> Vec<String> {
    let mut missing: Vec<String> = plan::kernel_releases(sys)
        .iter()
        .filter(|r| !sys.exists(&format!("/usr/lib/modules/{r}/build/Makefile")))
        .filter_map(|r| sys.read(&format!("/usr/lib/modules/{r}/pkgbase")))
        .map(|base| base.trim().to_string())
        .collect();
    missing.sort();
    missing.dedup();
    missing
}

fn nvidia_managed(sys: &dyn System) -> bool {
    let Ok(installed) = plan::installed_packages(sys) else {
        return false;
    };
    matches!(
        plan::nvidia_state(&installed).branch,
        Some(Branch::Open) | Some(Branch::Legacy580)
    )
}

pub fn status(sys: &dyn System) -> Result<Status, String> {
    let devices: Vec<Device> = devices::scan(sys)?;
    let targets = current_targets(sys);
    let cards: Vec<Card> = devices
        .iter()
        .filter(|d| d.is_nvidia_display())
        .map(|d| {
            let r = recipe(&d.device);
            Card {
                addr: d.addr.clone(),
                label: d.label(),
                device: d.device.clone(),
                boot_vga: d.boot_vga,
                family: r.map(|r| r.family.to_string()),
                source: r.map(|r| r.source.as_str().to_string()),
                targeted: targets.iter().any(|t| t.eq_ignore_ascii_case(&d.addr)),
            }
        })
        .collect();
    let boot_editable = boot::settings::state(sys).is_ok_and(|s| s.loader != "GRUB");
    Ok(Status {
        package_installed: package_installed(sys),
        built: built(sys),
        module_loaded: sys.exists("/sys/module/gpu_unlock"),
        secure_boot: secure_boot_on(sys),
        nvidia_managed: nvidia_managed(sys),
        boot_readable: boot::boot_readable(sys),
        boot_editable,
        missing_headers: missing_headers(sys),
        cards,
    })
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct EnablePlan {
    pub targets: Vec<String>,
    pub warnings: Vec<String>,
    pub refusals: Vec<String>,
}

/// What `enable` would do: the final target list (never "all"), warnings that do not block it
/// (Secure Boot), and refusals that do. `want` empty means "every compatible card".
pub fn plan_enable(status: &Status, want: &[String]) -> EnablePlan {
    let mut refusals = Vec::new();
    let mut warnings = Vec::new();
    if !status.package_installed {
        refusals.push(format!(
            "{PACKAGE} is not installed: sudo pacman -S {PACKAGE}"
        ));
    } else if !status.built {
        refusals.push(
            "gpu-unlock-dkms/gpu-unlock-firmware are not built yet (ADR-0008: built locally, \
             never published): sudo samurai-gpu-unlock-build"
                .into(),
        );
    }
    if !status.boot_readable {
        refusals.push(UNREADABLE_BOOT.into());
    } else if !status.boot_editable {
        refusals.push("the boot menu is GRUB, which samurai boot does not edit yet: add gpu_unlock.targets= to GRUB_CMDLINE_LINUX_DEFAULT by hand".into());
    }
    if !status.nvidia_managed {
        refusals.push("the NVIDIA driver is not one samurai manages (470xx, closed, beta, hand-installed): run samurai hw apply first".into());
    }
    let mut targets: Vec<String>;
    if want.is_empty() {
        targets = status
            .cards
            .iter()
            .filter(|c| c.compatible())
            .map(|c| c.addr.clone())
            .collect();
        if targets.is_empty() {
            refusals.push("no NVIDIA card here has a gpu-unlock recipe".into());
        }
    } else {
        // additive: a card already targeted stays targeted alongside the newly requested one(s),
        // so toggling one card on a multi-GPU machine never silently drops a sibling.
        targets = status.targets();
        for addr in want {
            match status.cards.iter().find(|c| &c.addr == addr) {
                None => refusals.push(format!("{addr} is not an NVIDIA display card here")),
                Some(c) if !c.compatible() => refusals.push(format!(
                    "{addr} ({}) has no gpu-unlock recipe: unsupported",
                    c.label
                )),
                Some(c) if !targets.contains(&c.addr) => targets.push(c.addr.clone()),
                Some(_) => {}
            }
        }
    }
    if refusals.is_empty() {
        for addr in &targets {
            let card = status.cards.iter().find(|c| &c.addr == addr).unwrap();
            warnings.push(format!(
                "{} ({}{}): untested, potentially unstable; source: {}",
                addr,
                card.label,
                if card.boot_vga { ", boot display" } else { "" },
                card.source.as_deref().unwrap_or("?"),
            ));
        }
        if status.secure_boot == Some(true) {
            warnings.push("Secure Boot is on: this DKMS module is not signed with your keys. Samurai kernels do not enforce module signatures, so it still loads; Secure Boot does not vouch for it.".into());
        }
    }
    EnablePlan {
        targets,
        warnings,
        refusals,
    }
}

pub fn apply_enable(sys: &dyn System, targets: &[String]) -> Result<String, String> {
    let value = format!("{PARAM_KEY}={}", targets.join(","));
    boot::settings::set(sys, &Change::Add(value))
}

pub fn apply_disable(sys: &dyn System) -> Result<String, String> {
    boot::settings::set(sys, &Change::Remove(PARAM_KEY.to_string()))
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DisablePlan {
    /// Targets that remain after the removal; empty means the whole parameter goes away.
    pub remaining: Vec<String>,
    pub refusals: Vec<String>,
}

/// What `disable` would do. `want` empty removes every target (clean disable); non-empty removes
/// only those addresses, keeping any other targeted card untouched (per-card toggle off).
pub fn plan_disable(status: &Status, want: &[String]) -> DisablePlan {
    let mut refusals = Vec::new();
    if !status.boot_readable {
        refusals.push(UNREADABLE_BOOT.into());
    } else if !status.boot_editable {
        refusals.push("the boot menu is GRUB, which samurai boot does not edit yet: remove gpu_unlock.targets= from GRUB_CMDLINE_LINUX_DEFAULT by hand".into());
    }
    let current = status.targets();
    let remaining = if want.is_empty() {
        Vec::new()
    } else {
        for addr in want {
            if !current.contains(addr) {
                refusals.push(format!("{addr} is not currently targeted"));
            }
        }
        current.into_iter().filter(|a| !want.contains(a)).collect()
    };
    DisablePlan {
        remaining,
        refusals,
    }
}

/// Applies a [`DisablePlan`]: removes the whole parameter when nothing remains, otherwise writes
/// back the reduced target list.
pub fn apply_disable_plan(sys: &dyn System, plan: &DisablePlan) -> Result<String, String> {
    if plan.remaining.is_empty() {
        apply_disable(sys)
    } else {
        apply_enable(sys, &plan.remaining)
    }
}

/// Why `build` must not run here; empty means it may.
pub fn build_refusals(status: &Status) -> Vec<String> {
    let mut refusals = Vec::new();
    if !status.any_compatible() {
        refusals.push("no compatible NVIDIA card in this machine".into());
    }
    if !status.nvidia_managed {
        refusals.push("apply a managed NVIDIA driver profile first (samurai hw apply)".into());
    }
    refusals
}

/// What the user should know before spending a build on this machine; none of it blocks.
pub fn build_warnings(status: &Status) -> Vec<String> {
    let mut warnings =
        vec!["untested, potentially unstable: no recipe has been validated by Samurai".to_string()];
    let compatible = || status.cards.iter().filter(|c| c.compatible());
    if compatible().any(|c| c.boot_vga) {
        warnings.push("the card drives your display: its screen goes blank during boot, and if it stays blank, remove gpu_unlock.targets= from the boot entry in the boot menu".into());
    }
    if compatible().any(|c| {
        ["Mobile", "Laptop", "Max-Q"]
            .iter()
            .any(|m| c.label.contains(m))
    }) {
        warnings.push("laptop GPU: the unlock is lost whenever the card is fully powered off (runtime power saving)".into());
    }
    if status.secure_boot == Some(true) {
        warnings.push("Secure Boot is on: the module is not signed with your keys".into());
    }
    if status.boot_readable && !status.boot_editable {
        warnings.push("the boot menu is GRUB: `enable` cannot edit it, you would add gpu_unlock.targets= by hand".into());
    }
    warnings
}

/// The commands `build` runs, in order. Never `-Sy`: no partial sync. The module is built by
/// DKMS, so every installed kernel needs its headers first (installs with prebuilt NVIDIA modules
/// have none).
pub fn build_steps(status: &Status) -> Vec<(&'static str, Vec<String>)> {
    let mut packages = Vec::new();
    if !status.package_installed {
        packages.push(PACKAGE.to_string());
    }
    for kernel in &status.missing_headers {
        packages.push(format!("{kernel}-headers"));
    }
    // CachyOS headers need CachyOS's newer pahole; plain `pahole` resolves to Arch's
    if status
        .missing_headers
        .iter()
        .any(|k| k.starts_with("linux-cachyos"))
    {
        packages.push("cachyos/pahole".into());
    }
    let mut steps = Vec::new();
    if !packages.is_empty() {
        let mut args: Vec<String> = ["-S", "--needed", "--noconfirm", "--"]
            .map(String::from)
            .to_vec();
        args.extend(packages);
        steps.push(("pacman", args));
    }
    steps.push((BUILDER, Vec::new()));
    steps
}

// ---------------------------------------------------------------------------------------------
// CLI argument parsing and rendering

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Action {
    Help,
    Status,
    Build { dry_run: bool },
    Enable { cards: Vec<String>, dry_run: bool },
    Disable { cards: Vec<String>, dry_run: bool },
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Options {
    pub action: Action,
    pub json: bool,
    pub yes: bool,
}

fn pci_addr(s: &str) -> Result<String, String> {
    let ok = s.len() >= 7
        && s.matches(':').count() >= 2
        && s.chars()
            .all(|c| c.is_ascii_hexdigit() || c == ':' || c == '.');
    ok.then(|| s.to_lowercase())
        .ok_or(format!("not a PCI address: {s:?}"))
}

pub fn parse_args(args: &[String]) -> Result<Options, String> {
    let Some((head, rest)) = args.split_first() else {
        return Ok(Options {
            action: Action::Help,
            json: false,
            yes: false,
        });
    };
    if head == "-h" || head == "--help" {
        return Ok(Options {
            action: Action::Help,
            json: false,
            yes: false,
        });
    }
    let mut json = false;
    let mut yes = false;
    let mut dry_run = false;
    let mut cards: Vec<String> = Vec::new();
    let mut it = rest.iter();
    while let Some(a) = it.next() {
        match a.as_str() {
            "--json" => json = true,
            "-y" | "--yes" => yes = true,
            "--dry-run" => dry_run = true,
            "--card" => cards.push(pci_addr(it.next().ok_or("--card needs a PCI address")?)?),
            other => return Err(format!("unknown option: {other}")),
        }
    }
    let action = match head.as_str() {
        "status" => {
            if yes || dry_run || !cards.is_empty() {
                return Err("status takes no --yes, --dry-run or --card".into());
            }
            Action::Status
        }
        "build" => {
            if !cards.is_empty() {
                return Err("build takes no --card".into());
            }
            Action::Build { dry_run }
        }
        "enable" => Action::Enable { cards, dry_run },
        "disable" => Action::Disable { cards, dry_run },
        other => return Err(format!("unknown command: {other}")),
    };
    Ok(Options { action, json, yes })
}

fn q(s: &str) -> String {
    format!("\"{}\"", json_escape(s))
}

fn opt_q(s: &Option<String>) -> String {
    s.as_deref().map(q).unwrap_or_else(|| "null".into())
}

fn card_json(c: &Card) -> String {
    format!(
        "{{\"addr\":{},\"label\":{},\"device\":{},\"boot_vga\":{},\"family\":{},\"source\":{},\"targeted\":{}}}",
        q(&c.addr), q(&c.label), q(&c.device), c.boot_vga, opt_q(&c.family), opt_q(&c.source), c.targeted
    )
}

pub fn render_status_json(s: &Status) -> String {
    let cards: Vec<String> = s.cards.iter().map(card_json).collect();
    let sb = match s.secure_boot {
        Some(true) => "\"on\"",
        Some(false) => "\"off\"",
        None => "null",
    };
    format!(
        "{{\"schema\":1,\"package_installed\":{},\"built\":{},\"module_loaded\":{},\"secure_boot\":{sb},\"nvidia_managed\":{},\"boot_readable\":{},\"boot_editable\":{},\"any_compatible\":{},\"cards\":[{}]}}\n",
        s.package_installed, s.built, s.module_loaded, s.nvidia_managed, s.boot_readable, s.boot_editable, s.any_compatible(), cards.join(",")
    )
}

pub fn render_status_text(s: &Status) -> String {
    let mut out = String::new();
    out.push_str(&format!(
        "package: {}\nbuilt locally (ADR-0008): {}\nnvidia driver managed by samurai: {}\nboot parameters editable: {}\nSecure Boot: {}\n",
        if s.package_installed { "installed" } else { "not installed" },
        s.built,
        s.nvidia_managed,
        if s.boot_readable { if s.boot_editable { "true" } else { "false" } } else { "unknown (run as root)" },
        match s.secure_boot { Some(true) => "on", Some(false) => "off", None => "not UEFI" },
    ));
    if s.cards.is_empty() {
        out.push_str("no NVIDIA display card here\n");
        return out;
    }
    for c in &s.cards {
        out.push_str(&format!(
            "  {} {}{}\n",
            c.addr,
            c.label,
            if c.boot_vga { " (boot display)" } else { "" }
        ));
        out.push_str(&match (&c.family, c.targeted) {
            (Some(f), true) => format!(
                "      recipe: {f}, source: {} (untested, potentially unstable) — targeted, module {}\n",
                c.source.as_deref().unwrap_or("?"),
                if s.module_loaded { "loaded" } else { "not loaded" }
            ),
            (Some(f), false) => format!(
                "      recipe: {f}, source: {} (untested, potentially unstable) — not targeted\n",
                c.source.as_deref().unwrap_or("?")
            ),
            (None, _) => "      no gpu-unlock recipe: unsupported\n".to_string(),
        });
    }
    out
}

pub fn render_disable_plan_text(p: &DisablePlan) -> String {
    let mut out = String::new();
    for r in &p.refusals {
        out.push_str(&format!("refused: {r}\n"));
    }
    if !p.refusals.is_empty() {
        out.push_str("Nothing will be changed.\n");
    } else if p.remaining.is_empty() {
        out.push_str(&format!("will remove: {PARAM_KEY}\n"));
    } else {
        out.push_str(&format!(
            "will set: {PARAM_KEY}={}\n",
            p.remaining.join(",")
        ));
    }
    out
}

pub fn render_plan_text(p: &EnablePlan) -> String {
    let mut out = String::new();
    for w in &p.warnings {
        out.push_str(&format!("warning: {w}\n"));
    }
    for r in &p.refusals {
        out.push_str(&format!("refused: {r}\n"));
    }
    if !p.refusals.is_empty() {
        out.push_str("Nothing will be changed.\n");
    } else {
        out.push_str(&format!("will set: {PARAM_KEY}={}\n", p.targets.join(",")));
    }
    out
}

// ---------------------------------------------------------------------------------------------
// Health check (spec 05 `drivers.gpu-unlock`)

fn issue(summary: impl Into<String>, details: impl Into<String>, evidence: Vec<String>) -> Outcome {
    Outcome::Issue(Issue {
        summary: summary.into(),
        details: details.into(),
        evidence,
    })
}

/// For every target: `journalctl -k -b | grep gpu_unlock` reports success this boot.
pub fn health(sys: &dyn System) -> Outcome {
    let st = match status(sys) {
        Ok(s) => s,
        Err(e) => return Outcome::Skipped(e),
    };
    if !st.package_installed {
        return Outcome::Skipped(format!("{PACKAGE} is not installed"));
    }
    if !st.built {
        return Outcome::Skipped("gpu-unlock-dkms/gpu-unlock-firmware are not built yet".into());
    }
    let targets = st.targets();
    if targets.is_empty() {
        return Outcome::Skipped("gpu-unlock has no targets (disabled)".into());
    }
    if !st.module_loaded {
        let details = "the gpu_unlock module is not loaded; reboot after enabling, or check the \
                       kernel log (journalctl -k -b)";
        return issue(
            "gpu-unlock is enabled but its module is not loaded",
            details,
            targets,
        );
    }
    let log = sys
        .run(
            "journalctl",
            &["-k", "-b", "--no-pager", "-g", "gpu_unlock"],
        )
        .map(|o| o.stdout)
        .unwrap_or_default();
    let failed: Vec<String> = targets
        .iter()
        .filter(|addr| {
            !log.lines()
                .any(|l| l.contains(addr.as_str()) && l.contains("unlocked"))
        })
        .cloned()
        .collect();
    if failed.is_empty() {
        Outcome::Ok
    } else {
        issue(
            "gpu-unlock did not report success for every target this boot",
            "Check: journalctl -k -b | grep gpu_unlock",
            failed,
        )
    }
}

#[cfg(test)]
mod tests;
