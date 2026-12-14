//! Conflict check: which entries of an item (an /etc path, an enabled unit) collide with what a
//! fresh Samurai install sets up itself. Pure functions over a fixed table, so every rule is
//! unit-tested and reviewable in one place.
//!
//! Levels:
//! - `base`: Samurai configures this itself; the old copy can override or break it. Omitted by
//!   default. The old root stays on disk (`@old-<distro>`), so an omitted file is never lost.
//! - `conflict`: competes with what Samurai runs (a second audio server, display manager,
//!   network manager, firewall, power or OOM daemon). Omitted by default, never auto-enabled.
//! - `review`: usually fine, but worth a look. Kept by default, flagged.
//!
//! What Samurai runs (sources in this repo):
//! - audio: pipewire, pipewire-pulse, pipewire-alsa, pipewire-jack, wireplumber
//!   (pkgbuilds/samurai-desktop-base/PKGBUILD)
//! - display manager: sddm + `zz-samurai.conf` (pkgbuilds/samurai-desktop-kde, samurai-settings-kde)
//! - network: networkmanager + wpa_supplicant (pkgbuilds/samurai-base/PKGBUILD)
//! - firewall: firewalld (installer/samurai-install "Firewall (firewalld…)", toolbox firewall module)
//! - power / scheduling: power-profiles-daemon, ananicy-cpp, irqbalance, systemd-oomd, zram-generator
//!   (pkgbuilds/samurai-settings-system: .install enables them, 50-samurai-zram.conf)
//! - systemd drop-ins in /usr/lib: journald, system/user timeouts, coredump, resolved
//!   (samurai-settings-system, samurai-settings-security PKGBUILDs); sysctl 70-/80-samurai
//! - boot: Limine + mkinitcpio (ADR-0003); GPU: chwd writes /etc/modprobe.d/chwd-nvidia.conf
//!   and /etc/mkinitcpio.conf.d (pkgbuilds/samurai-hardware/graphic_drivers.toml)

use super::import::{etc_takeover, unit_skipped};

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
pub enum Level {
    Conflict,
    Base,
    Review,
}

impl Level {
    pub fn as_str(self) -> &'static str {
        match self {
            Level::Base => "base",
            Level::Conflict => "conflict",
            Level::Review => "review",
        }
    }
    /// base and conflict entries start unticked
    pub fn omitted_by_default(self) -> bool {
        self != Level::Review
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Flag {
    /// the entry: a path, or a unit name for `services.system-enabled`
    pub entry: String,
    pub level: Level,
    pub area: &'static str,
    pub reason: &'static str,
}

/// The omit key of one entry of an item (`config.etc-modified:/etc/pipewire/pipewire.conf`).
pub fn omit_key(item: &str, entry: &str) -> String {
    format!("{item}:{entry}")
}

use Level::{Base, Conflict, Review};

/// (path pattern, level, area, reason). A pattern matches the path itself and everything
/// below it; a pattern ending in `*` is a plain prefix. First match wins: specific rules first.
pub const PATH_RULES: &[(&str, Level, &str, &str)] = &[
    // audio
    ("/etc/pipewire", Base, "audio", "Samurai runs PipeWire with its packaged defaults; an old system-wide override can break sound or Bluetooth audio"),
    ("/etc/wireplumber", Base, "audio", "Samurai runs WirePlumber with its packaged defaults; an old policy override can mute or misroute devices"),
    ("/etc/pulse", Base, "audio", "PulseAudio config: Samurai uses pipewire-pulse; old client/daemon settings (autospawn) can start a second sound server"),
    ("/etc/asound.conf", Base, "audio", "ALSA default device: pipewire-alsa routes ALSA into PipeWire; an old asound.conf can bypass it"),
    ("/etc/alsa", Base, "audio", "ALSA config: pipewire-alsa ships its own /etc/alsa/conf.d links"),
    ("/etc/jack*", Conflict, "audio", "JACK server config: Samurai uses pipewire-jack, a real JACK server competes for the sound card"),
    // display manager
    ("/etc/sddm.conf", Base, "display", "SDDM main config: Samurai's theme and session settings live in sddm.conf.d/zz-samurai.conf"),
    ("/etc/sddm.conf.d", Base, "display", "SDDM drop-ins: can override Samurai's theme, session and autologin"),
    ("/etc/lightdm", Conflict, "display", "LightDM config: Samurai's display manager is SDDM"),
    ("/etc/gdm", Conflict, "display", "GDM config: Samurai's display manager is SDDM"),
    ("/etc/ly", Conflict, "display", "ly config: Samurai's display manager is SDDM"),
    ("/etc/greetd", Conflict, "display", "greetd config: Samurai's display manager is SDDM"),
    ("/etc/X11/xorg.conf", Base, "display", "a full Xorg config pins the old GPU driver and layout; chwd sets up the GPU"),
    ("/etc/X11/xorg.conf.d/*nvidia*", Base, "gpu", "NVIDIA Xorg snippet: chwd installs the driver for this machine"),
    ("/etc/X11/xorg.conf.d", Review, "display", "Xorg snippets (keyboard layout is fine; driver or screen sections may not match)"),
    // network
    ("/etc/NetworkManager/system-connections", Review, "network", "your saved networks (normally carried by config.networkmanager)"),
    ("/etc/NetworkManager/NetworkManager.conf", Base, "network", "NetworkManager main config: a different wifi backend (iwd) or DNS mode breaks networking on Samurai's wpa_supplicant setup"),
    ("/etc/NetworkManager/conf.d", Base, "network", "NetworkManager drop-ins: wifi backend, DNS and MAC settings of the old distro"),
    ("/etc/NetworkManager/dispatcher.d", Review, "network", "scripts run on network changes"),
    ("/etc/systemd/network", Conflict, "network", "systemd-networkd config: Samurai manages networks with NetworkManager"),
    ("/etc/dhcpcd.conf", Conflict, "network", "dhcpcd config: NetworkManager does DHCP on Samurai"),
    ("/etc/connman", Conflict, "network", "ConnMan config: Samurai manages networks with NetworkManager"),
    ("/etc/netctl", Conflict, "network", "netctl profiles: Samurai manages networks with NetworkManager"),
    ("/etc/iwd", Review, "network", "iwd config: only used if NetworkManager's wifi backend is iwd (Samurai uses wpa_supplicant)"),
    ("/etc/wpa_supplicant", Review, "network", "wpa_supplicant config: NetworkManager drives wpa_supplicant itself"),
    ("/etc/systemd/resolved.conf", Base, "network", "resolved config: Samurai ships resolved.conf.d/50-samurai.conf (samurai-settings-security)"),
    ("/etc/hosts", Review, "network", "hosts file: carries old host names and blocklists"),
    ("/etc/ssh", Review, "network", "SSH client/server config (host keys are their own item)"),
    // boot, initramfs, kernel
    ("/etc/default/grub", Base, "boot", "GRUB settings: Samurai boots with Limine"),
    ("/etc/grub.d", Base, "boot", "GRUB scripts: Samurai boots with Limine"),
    ("/etc/default/grub-btrfs", Base, "boot", "grub-btrfs: Samurai boots with Limine and lists snapshots itself"),
    ("/etc/mkinitcpio*", Base, "boot", "initramfs config: written for the old kernels and hooks; Samurai and chwd write their own"),
    ("/etc/dracut*", Base, "boot", "dracut config: Samurai builds initramfs images with mkinitcpio"),
    ("/etc/kernel", Base, "boot", "kernel-install config and command line of the old boot setup"),
    ("/etc/plymouth", Base, "boot", "boot splash config: Samurai ships its own theme"),
    ("/etc/modprobe.d/*nvidia*", Base, "gpu", "NVIDIA module options: chwd writes chwd-nvidia.conf for the driver it installs"),
    ("/etc/modprobe.d/*nouveau*", Base, "gpu", "nouveau blacklist/options: chwd decides the GPU driver"),
    ("/etc/modprobe.d/*optimus*", Conflict, "gpu", "optimus-manager module config: chwd handles hybrid graphics"),
    ("/etc/modprobe.d", Review, "boot", "kernel module options and blacklists"),
    ("/etc/modules-load.d", Review, "boot", "modules loaded at boot"),
    ("/etc/udev/rules.d", Review, "boot", "udev rules (device permissions, I/O schedulers: Samurai sets schedulers in 60-samurai-ioschedulers.rules)"),
    ("/etc/sysctl.conf", Review, "boot", "kernel tunables: override Samurai's 70-samurai-performance and 80-samurai-security"),
    ("/etc/sysctl.d", Review, "boot", "kernel tunables: override Samurai's 70-samurai-performance and 80-samurai-security"),
    // systemd core
    ("/etc/systemd/journald.conf", Base, "systemd", "journald config: Samurai ships journald.conf.d/50-samurai.conf"),
    ("/etc/systemd/system.conf", Base, "systemd", "systemd manager config: Samurai ships system.conf.d/50-samurai-timeout.conf"),
    ("/etc/systemd/user.conf", Base, "systemd", "systemd user manager config: Samurai ships user.conf.d/50-samurai-timeout.conf"),
    ("/etc/systemd/coredump.conf", Base, "systemd", "coredump config: Samurai ships coredump.conf.d/50-samurai.conf"),
    ("/etc/systemd/oomd.conf", Base, "systemd", "systemd-oomd config: Samurai enables systemd-oomd with its own settings"),
    ("/etc/systemd/zram-generator.conf", Base, "systemd", "zram config: Samurai ships zram-generator.conf.d/50-samurai.conf"),
    ("/etc/systemd/swap.conf", Conflict, "systemd", "systemd-swap config: Samurai uses zram-generator"),
    ("/etc/systemd/logind.conf", Review, "systemd", "lid, power key and idle actions"),
    ("/etc/systemd/sleep.conf", Review, "systemd", "suspend and hibernate settings"),
    ("/etc/systemd/timesyncd.conf", Review, "systemd", "time servers"),
    // power
    ("/etc/tlp*", Conflict, "power", "TLP: competes with power-profiles-daemon, which Samurai enables"),
    ("/etc/auto-cpufreq.conf", Conflict, "power", "auto-cpufreq: competes with power-profiles-daemon, which Samurai enables"),
    ("/etc/tuned", Conflict, "power", "tuned: competes with power-profiles-daemon, which Samurai enables"),
    ("/etc/laptop-mode-tools", Conflict, "power", "laptop-mode-tools: competes with power-profiles-daemon"),
    ("/etc/default/cpupower", Review, "power", "cpupower governor: power-profiles-daemon also sets the governor"),
    ("/etc/thermald", Review, "power", "thermald config: fine on Intel laptops"),
    // firewall
    ("/etc/firewalld", Review, "firewall", "firewalld zones and services: Samurai uses firewalld too, but your zones replace its presets and the tailnet zone"),
    ("/etc/ufw", Conflict, "firewall", "ufw: Samurai's firewall is firewalld; two firewalls fight over nftables"),
    ("/etc/nftables.conf", Conflict, "firewall", "a static nftables ruleset: Samurai's firewall is firewalld"),
    ("/etc/iptables", Conflict, "firewall", "a static iptables ruleset: Samurai's firewall is firewalld"),
    // Garuda / distro tuning
    ("/etc/garuda*", Base, "distro", "the old distro's own settings"),
    ("/etc/ananicy.d", Base, "distro", "ananicy rules: Samurai ships ananicy-cpp with the CachyOS rules"),
    ("/etc/default/earlyoom", Conflict, "distro", "earlyoom: Samurai uses systemd-oomd"),
    ("/etc/nohang", Conflict, "distro", "nohang: Samurai uses systemd-oomd"),
    ("/etc/snapper", Base, "distro", "snapper configs describe the old subvolume layout; Samurai sets up snapshots itself"),
    ("/etc/pacman.conf", Base, "distro", "repositories: Samurai writes its own pacman.conf"),
    ("/etc/pacman.d", Base, "distro", "mirror lists, hooks and keys of the old distro"),
    ("/etc/xdg/reflector", Review, "distro", "reflector settings: Samurai ships its own mirror list"),
    ("/etc/makepkg.conf", Review, "distro", "package build flags"),
    ("/etc/paru.conf", Review, "distro", "AUR helper config (Samurai uses yay)"),
    ("/etc/optimus-manager", Conflict, "gpu", "optimus-manager: chwd handles hybrid graphics"),
    ("/etc/envycontrol*", Conflict, "gpu", "envycontrol: chwd handles hybrid graphics"),
    // shells and environment
    ("/etc/environment", Review, "shell", "system-wide environment variables (GPU, Qt or Wayland variables can break the desktop)"),
    ("/etc/profile.d", Review, "shell", "login scripts: Samurai ships profile.d/samurai-path.sh"),
    ("/etc/profile", Review, "shell", "login shell setup"),
    ("/etc/bash.bashrc", Review, "shell", "system bash setup: Samurai's bash defaults live in /usr/share/samurai/shell"),
    ("/etc/fish", Review, "shell", "system fish setup: Samurai's fish defaults are vendor_conf.d/samurai.fish"),
    ("/etc/zsh", Review, "shell", "system zsh setup"),
    ("/etc/skel", Review, "shell", "templates for new users"),
    // security
    ("/etc/pam.d", Base, "security", "PAM stacks of the old distro: a mismatch locks you out"),
    ("/etc/security", Base, "security", "PAM limits and access rules of the old distro"),
    ("/etc/sudoers", Review, "security", "sudo rules"),
    ("/etc/sudoers.d", Review, "security", "sudo rules"),
    ("/etc/polkit-1", Review, "security", "polkit rules"),
    ("/etc/apparmor.d", Review, "security", "AppArmor profiles: Samurai enables AppArmor"),
];

/// (unit name pattern, level, area, reason). `*` at the end = prefix; else exact or `name.*`.
pub const UNIT_RULES: &[(&str, Level, &str, &str)] = &[
    // audio
    (
        "pulseaudio*",
        Conflict,
        "audio",
        "PulseAudio: Samurai uses pipewire-pulse",
    ),
    (
        "pipewire-media-session*",
        Conflict,
        "audio",
        "the old PipeWire session manager: Samurai uses WirePlumber",
    ),
    (
        "jack*",
        Conflict,
        "audio",
        "JACK server: Samurai uses pipewire-jack",
    ),
    // display manager
    (
        "display-manager",
        Base,
        "display",
        "Samurai enables SDDM itself",
    ),
    ("sddm", Base, "display", "Samurai enables SDDM itself"),
    (
        "gdm",
        Conflict,
        "display",
        "a second display manager: Samurai uses SDDM",
    ),
    (
        "lightdm",
        Conflict,
        "display",
        "a second display manager: Samurai uses SDDM",
    ),
    (
        "ly",
        Conflict,
        "display",
        "a second display manager: Samurai uses SDDM",
    ),
    (
        "greetd",
        Conflict,
        "display",
        "a second display manager: Samurai uses SDDM",
    ),
    (
        "lxdm",
        Conflict,
        "display",
        "a second display manager: Samurai uses SDDM",
    ),
    // network
    (
        "NetworkManager*",
        Base,
        "network",
        "Samurai enables NetworkManager itself",
    ),
    (
        "wpa_supplicant*",
        Base,
        "network",
        "NetworkManager starts wpa_supplicant on demand",
    ),
    (
        "dhcpcd*",
        Conflict,
        "network",
        "a second DHCP client next to NetworkManager",
    ),
    ("connman*", Conflict, "network", "a second network manager"),
    ("netctl*", Conflict, "network", "a second network manager"),
    (
        "iwd",
        Conflict,
        "network",
        "iwd next to NetworkManager's wpa_supplicant: both grab the wifi card",
    ),
    ("ModemManager", Review, "network", "mobile broadband modems"),
    // power
    (
        "power-profiles-daemon",
        Base,
        "power",
        "Samurai enables power-profiles-daemon itself",
    ),
    (
        "tlp*",
        Conflict,
        "power",
        "TLP: competes with power-profiles-daemon",
    ),
    (
        "auto-cpufreq",
        Conflict,
        "power",
        "auto-cpufreq: competes with power-profiles-daemon",
    ),
    (
        "tuned*",
        Conflict,
        "power",
        "tuned: competes with power-profiles-daemon",
    ),
    (
        "laptop-mode*",
        Conflict,
        "power",
        "laptop-mode-tools: competes with power-profiles-daemon",
    ),
    (
        "cpupower",
        Conflict,
        "power",
        "cpupower sets a fixed governor under power-profiles-daemon",
    ),
    (
        "thermald",
        Review,
        "power",
        "thermald: fine on Intel laptops",
    ),
    // firewall
    (
        "firewalld",
        Base,
        "firewall",
        "the installer enables firewalld when you choose it",
    ),
    (
        "ufw",
        Conflict,
        "firewall",
        "a second firewall: Samurai uses firewalld",
    ),
    (
        "nftables",
        Conflict,
        "firewall",
        "a static nftables ruleset under firewalld",
    ),
    (
        "iptables",
        Conflict,
        "firewall",
        "a static iptables ruleset under firewalld",
    ),
    (
        "ip6tables",
        Conflict,
        "firewall",
        "a static iptables ruleset under firewalld",
    ),
    // distro tuning
    (
        "ananicy-cpp",
        Base,
        "distro",
        "Samurai enables ananicy-cpp itself",
    ),
    (
        "ananicy",
        Conflict,
        "distro",
        "the old ananicy: Samurai runs ananicy-cpp",
    ),
    (
        "irqbalance",
        Base,
        "distro",
        "Samurai enables irqbalance itself",
    ),
    (
        "earlyoom",
        Conflict,
        "distro",
        "earlyoom: Samurai uses systemd-oomd",
    ),
    (
        "nohang*",
        Conflict,
        "distro",
        "nohang: Samurai uses systemd-oomd",
    ),
    (
        "prelockd",
        Conflict,
        "distro",
        "prelockd (Garuda performance tweak)",
    ),
    (
        "uresourced",
        Conflict,
        "distro",
        "uresourced: Samurai uses systemd-oomd",
    ),
    (
        "memavaild",
        Conflict,
        "distro",
        "memavaild (Garuda performance tweak)",
    ),
    (
        "zramswap",
        Conflict,
        "distro",
        "zramswap: Samurai uses zram-generator",
    ),
    (
        "zram-*",
        Conflict,
        "distro",
        "a zram service: Samurai uses zram-generator",
    ),
    ("preload", Review, "distro", "preload"),
    (
        "reflector*",
        Review,
        "distro",
        "reflector rewrites the mirror list Samurai ships",
    ),
    (
        "chronyd",
        Review,
        "systemd",
        "chrony next to systemd-timesyncd",
    ),
    ("ntpd", Review, "systemd", "ntpd next to systemd-timesyncd"),
    // gpu
    (
        "optimus-manager",
        Conflict,
        "gpu",
        "optimus-manager: chwd handles hybrid graphics",
    ),
    (
        "bumblebeed",
        Conflict,
        "gpu",
        "bumblebee: chwd handles hybrid graphics",
    ),
    (
        "nvidia-*",
        Review,
        "gpu",
        "NVIDIA helper: chwd installs the driver; re-enable only if the new driver ships it",
    ),
];

fn path_match(path: &str, pat: &str) -> bool {
    if let Some(stem) = pat.strip_suffix('*') {
        // `/etc/modprobe.d/*nvidia*` = a name below the dir that contains `nvidia`
        if let Some((dir, needle)) = stem.rsplit_once("/*") {
            return path
                .strip_prefix(dir)
                .and_then(|r| r.strip_prefix('/'))
                .is_some_and(|r| r.contains(needle));
        }
        return path.starts_with(stem);
    }
    path == pat || path.strip_prefix(pat).is_some_and(|r| r.starts_with('/'))
}

fn unit_match(unit: &str, pat: &str) -> bool {
    match pat.strip_suffix('*') {
        Some(p) => unit.starts_with(p),
        None => unit == pat || unit.strip_prefix(pat).is_some_and(|r| r.starts_with('.')),
    }
}

fn flag(entry: &str, (_, level, area, reason): &(&str, Level, &'static str, &'static str)) -> Flag {
    Flag {
        entry: entry.to_string(),
        level: *level,
        area,
        reason,
    }
}

pub fn classify_unit(unit: &str) -> Option<Flag> {
    if let Some(r) = UNIT_RULES.iter().find(|r| unit_match(unit, r.0)) {
        return Some(flag(unit, r));
    }
    // reuse the import's own list: those are never re-enabled whatever the answers say
    unit_skipped(unit).then(|| Flag {
        entry: unit.to_string(),
        level: Base,
        area: "old system",
        reason: "never re-enabled: part of systemd or the old distro's own setup",
    })
}

pub fn classify_path(path: &str) -> Option<Flag> {
    if let Some(r) = PATH_RULES.iter().find(|r| path_match(path, r.0)) {
        return Some(flag(path, r));
    }
    // a unit file or override in /etc/systemd/system: judge it by its unit
    if let Some(rest) = path.strip_prefix("/etc/systemd/system/") {
        let name = rest.split('/').next().unwrap_or(rest);
        let unit = name.strip_suffix(".d").unwrap_or(name);
        if let Some(mut f) = UNIT_RULES
            .iter()
            .find(|r| unit_match(unit, r.0))
            .map(|r| flag(path, r))
        {
            f.entry = path.to_string();
            return Some(f);
        }
    }
    // the import never takes these over (ETC_NEVER and friends): say so in the preview
    (path.starts_with("/etc/") && !etc_takeover(path)).then(|| Flag {
        entry: path.to_string(),
        level: Base,
        area: "distro",
        reason: "never taken over: identity, boot or packaging file of the old distro",
    })
}

/// Items whose entries are judged: the ones that copy /etc files or enable units. Identity,
/// users, fstab, locale and home items carry the user's own state and are never flagged.
pub fn judged(item_id: &str) -> bool {
    matches!(
        item_id,
        "config.etc-modified"
            | "config.firewall"
            | "services.system-enabled"
            | "services.system-custom"
    ) || item_id.starts_with("leftover.etc")
}

pub fn classify(item_id: &str, entry: &str) -> Option<Flag> {
    if !judged(item_id) {
        return None;
    }
    if item_id == "services.system-enabled" {
        classify_unit(entry)
    } else {
        classify_path(entry)
    }
}

/// The entries of an item: unit names for enabled units, else its paths.
pub fn entries(item: &super::model::Item) -> &[String] {
    if item.id == "services.system-enabled" {
        &item.detail
    } else {
        &item.paths
    }
}

/// Fill every item's flags (after a scan).
pub fn flag_items(items: &mut [super::model::Item]) {
    for it in items.iter_mut() {
        let flags: Vec<Flag> = entries(it)
            .iter()
            .filter_map(|e| classify(&it.id, e))
            .collect();
        it.flags = flags;
    }
}

/// Home config that comes along with a kept /home and overrides Samurai's audio or session
/// setup: (relative path, level, area, advice).
pub const HOME_RULES: &[(&str, Level, &str, &str)] = &[
    (".config/pipewire", Base, "audio", "your PipeWire overrides apply on Samurai too; if sound misbehaves, rename this folder"),
    (".config/wireplumber", Base, "audio", "your WirePlumber overrides apply on Samurai too; if devices are missing or muted, rename this folder"),
    (".config/pulse", Review, "audio", "old PulseAudio client settings; pipewire-pulse mostly ignores them, autospawn=yes can start PulseAudio"),
    (".asoundrc", Base, "audio", "your ALSA default device bypasses PipeWire if it names a hardware card; rename it if apps have no sound"),
    (".config/environment.d", Review, "shell", "session environment variables (GPU, Qt, Wayland) apply to the Samurai session"),
    (".pam_environment", Review, "shell", "login environment variables"),
    (".config/systemd/user/default.target.wants/pulseaudio.service", Conflict, "audio", "PulseAudio enabled as a user service: it fights pipewire-pulse; disable it after the move (systemctl --user disable pulseaudio)"),
    (".config/systemd/user/sockets.target.wants/pulseaudio.socket", Conflict, "audio", "PulseAudio socket enabled for your user: it fights pipewire-pulse (systemctl --user disable pulseaudio.socket)"),
    (".config/autostart-scripts", Review, "shell", "scripts started with the old Plasma session"),
];

/// The `home.base-overrides` info item for one home, if anything matches.
pub fn home_item(home: &std::path::Path) -> Option<super::model::Item> {
    use super::model::{How, Item};
    let mut it = Item::new(
        "home.base-overrides",
        "home",
        "settings in your home that override Samurai's audio or session setup (kept with /home, not moved)",
        How::Info,
    );
    for (rel, level, area, advice) in HOME_RULES {
        let p = home.join(rel);
        if std::fs::symlink_metadata(&p).is_err() {
            continue;
        }
        let s = p.display().to_string();
        it.paths.push(s.clone());
        it.detail.push(format!("{s}: {advice}"));
        it.flags.push(Flag {
            entry: s,
            level: *level,
            area,
            reason: advice,
        });
    }
    it.detail.push(
        "Your home subvolume is kept whole, so these cannot be left behind by a tick: rename the folder or file after the move if something misbehaves."
            .into(),
    );
    (!it.paths.is_empty()).then_some(it)
}
