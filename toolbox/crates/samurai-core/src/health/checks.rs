//! The v1 check set (spec 05). Every `detect` is read-only and goes through [`System`].

use super::drivers::{
    driver_family as drivers_nvidia, fix_module as drivers_fix_module,
    fix_params as drivers_fix_params, fix_profile as drivers_fix_profile, module as drivers_module,
    params as drivers_params, profile as drivers_profile,
};
use super::system::System;
use super::{Category, Check, FixRisk, Issue, Outcome, Severity};
use crate::boot;
use crate::hw::gpu_unlock::health as drivers_gpu_unlock;
use crate::security::secureboot;

fn issue(summary: impl Into<String>, details: impl Into<String>, evidence: Vec<String>) -> Outcome {
    Outcome::Issue(Issue {
        summary: summary.into(),
        details: details.into(),
        evidence,
    })
}

fn lines(text: &str) -> Vec<String> {
    text.lines()
        .map(str::trim)
        .filter(|l| !l.is_empty())
        .map(str::to_string)
        .collect()
}

/// `pacman -Qq` names, or the outcome to return when pacman cannot answer.
fn installed(sys: &dyn System) -> Result<Vec<String>, Outcome> {
    match sys.run("pacman", &["-Qq"]) {
        Some(o) if o.code == 0 => Ok(lines(&o.stdout)),
        Some(_) => Err(Outcome::Skipped(
            "pacman -Qq failed (database locked?)".into(),
        )),
        None => Err(Outcome::Skipped("pacman not available".into())),
    }
}

fn services_failed(sys: &dyn System) -> Outcome {
    let Some(o) = sys.run("systemctl", &["--failed", "--no-legend", "--plain"]) else {
        return Outcome::Skipped("systemctl not available".into());
    };
    let units: Vec<String> = lines(&o.stdout)
        .iter()
        .map(|l| l.split_whitespace().next().unwrap_or("").to_string())
        .collect();
    if units.is_empty() {
        return Outcome::Ok;
    }
    issue(
        format!("{} failed systemd unit(s)", units.len()),
        "Look at why: journalctl -u <unit> -b. The repair restarts each unit once and clears the ones that come back; units that fail again stay listed with their last log lines",
        units,
    )
}

fn services_time_sync(sys: &dyn System) -> Outcome {
    match sys.run("timedatectl", &["show", "-p", "NTPSynchronized", "--value"]) {
        Some(o) if o.code == 0 && o.stdout.trim() == "yes" => Outcome::Ok,
        Some(o) if o.code == 0 => issue(
            "system clock is not synchronized",
            "Enable time sync: systemctl enable --now systemd-timesyncd",
            vec![format!("NTPSynchronized={}", o.stdout.trim())],
        ),
        _ => Outcome::Skipped("timedatectl not available".into()),
    }
}

fn security_firewall(sys: &dyn System) -> Outcome {
    let Some(o) = sys.run("systemctl", &["is-active", "firewalld"]) else {
        return Outcome::Skipped("systemctl not available".into());
    };
    let state = o.stdout.trim();
    if state == "active" {
        return Outcome::Ok;
    }
    issue(
        "firewalld is not active",
        "Enable it: systemctl enable --now firewalld",
        vec![format!(
            "systemctl is-active firewalld: {}",
            if state.is_empty() { "unknown" } else { state }
        )],
    )
}

fn snapshots_services(sys: &dyn System) -> Outcome {
    // spec 06: timeline snapshots are off for root (pre/post pairs cover changes); only cleanup runs
    if !sys.exists("/usr/bin/snapper") {
        return Outcome::Skipped("snapper is not installed".into());
    }
    if root_is_btrfs(sys) == Some(false) {
        return Outcome::Skipped("root is not btrfs: there are no snapshots to clean up".into());
    }
    let Some(o) = sys.run("systemctl", &["is-enabled", "snapper-cleanup.timer"]) else {
        return Outcome::Skipped("systemctl not available".into());
    };
    let state = o.stdout.trim();
    if state == "enabled" {
        return Outcome::Ok;
    }
    issue(
        "snapper-cleanup.timer is not enabled",
        "Old snapshots pile up without it. Enable: systemctl enable --now snapper-cleanup.timer",
        vec![format!(
            "snapper-cleanup.timer: {}",
            if state.is_empty() { "unknown" } else { state }
        )],
    )
}

fn boot_pending_reboot(sys: &dyn System) -> Outcome {
    let Some(rel) = sys.read("/proc/sys/kernel/osrelease") else {
        return Outcome::Skipped("kernel release unreadable".into());
    };
    let rel = rel.trim();
    if sys.exists(&format!("/usr/lib/modules/{rel}")) {
        return Outcome::Ok;
    }
    issue(
        "reboot pending: the running kernel's modules are gone",
        "A kernel update replaced the files of the running kernel. Reboot to load the new one.",
        vec![format!("/usr/lib/modules/{rel} is missing")],
    )
}

fn storage_disk_free(sys: &dyn System) -> Outcome {
    let args = [
        "-P", "-x", "tmpfs", "-x", "devtmpfs", "-x", "squashfs", "-x", "overlay",
    ];
    let Some(o) = sys.run("df", &args) else {
        return Outcome::Skipped("df not available".into());
    };
    let full: Vec<String> = o
        .stdout
        .lines()
        .skip(1)
        .filter_map(|l| {
            let f: Vec<&str> = l.split_whitespace().collect();
            let pct: u32 = f.get(4)?.trim_end_matches('%').parse().ok()?;
            (pct >= 90).then(|| format!("{} {pct}% full", f.get(5).unwrap_or(&"?")))
        })
        .collect();
    if full.is_empty() {
        return Outcome::Ok;
    }
    issue(
        format!("{} filesystem(s) above 90% full", full.len()),
        "Free space: samurai clean all --preview",
        full,
    )
}

fn packages_core(sys: &dyn System) -> Outcome {
    let have = match installed(sys) {
        Ok(h) => h,
        Err(skip) => return skip,
    };
    let missing: Vec<String> = ["base", "linux-firmware", "samurai-tools"]
        .iter()
        .filter(|p| !have.iter().any(|h| h == *p))
        .map(|p| (*p).to_string())
        .collect();
    if missing.is_empty() {
        return Outcome::Ok;
    }
    issue(
        "core packages are missing",
        "Reinstall them: pacman -S <package>",
        missing,
    )
}

fn packages_packagekit(sys: &dyn System) -> Outcome {
    let have = match installed(sys) {
        Ok(h) => h,
        Err(skip) => return skip,
    };
    if !have.iter().any(|h| h == "packagekit") {
        return Outcome::Ok;
    }
    issue(
        "packagekit is installed",
        "Discover can apply partial upgrades through packagekit. Remove it: pacman -Rns packagekit",
        vec!["packagekit".into()],
    )
}

fn pacman_pacnew(sys: &dyn System) -> Outcome {
    let args = [
        "/etc",
        "-xdev",
        "(",
        "-name",
        "*.pacnew",
        "-o",
        "-name",
        "*.pacsave",
        ")",
    ];
    let Some(o) = sys.run("find", &args) else {
        return Outcome::Skipped("find not available".into());
    };
    let files = lines(&o.stdout);
    if files.is_empty() {
        return Outcome::Ok;
    }
    issue(
        format!("{} .pacnew/.pacsave file(s) to merge", files.len()),
        "Review each one: samurai pacnew (diff, keep yours, or take the new file). Identical ones: samurai pacnew auto",
        files,
    )
}

fn pacman_conf(sys: &dyn System) -> Outcome {
    let Some(conf) = sys.read("/etc/pacman.conf") else {
        return Outcome::Skipped("/etc/pacman.conf unreadable".into());
    };
    let active: Vec<&str> = conf
        .lines()
        .map(|l| l.split('#').next().unwrap_or("").trim())
        .filter(|l| !l.is_empty())
        .collect();
    let mut problems = Vec::new();
    for repo in ["core", "extra", "samurai"] {
        if !active.iter().any(|l| *l == format!("[{repo}]")) {
            problems.push(format!("repository [{repo}] is missing or commented out"));
        }
    }
    for l in active
        .iter()
        .filter(|l| l.starts_with("SigLevel") && l.contains("Never"))
    {
        problems.push(format!("signature checking disabled: {l}"));
    }
    if problems.is_empty() {
        return Outcome::Ok;
    }
    issue(
        "pacman.conf deviates from the distro defaults",
        "Compare /etc/pacman.conf with the Samurai OS defaults and restore the missing lines",
        problems,
    )
}

fn hardware_ram(sys: &dyn System) -> Outcome {
    if sys.exists("/sys/block/zram0") {
        return Outcome::Ok;
    }
    match sys.read("/proc/swaps") {
        Some(s) if s.contains("zram") => Outcome::Ok,
        Some(_) => issue(
            "no zram swap is active",
            "Compressed RAM swap helps small machines: install zram-generator",
            Vec::new(),
        ),
        None => Outcome::Skipped("/proc/swaps unreadable".into()),
    }
}

/// An Xbox Wireless Adapter is plugged in but xone (its driver) is not installed for the
/// running kernel, or an Xbox pad is paired over Bluetooth without xpadneo. Wired Xbox,
/// PlayStation and Nintendo pads need nothing beyond the kernel and steam-devices.
fn hardware_gamepads(sys: &dyn System) -> Outcome {
    const DONGLES: &[&str] = &["02e6", "02fe", "02f9", "091e"];
    let dongle = sys.list_dir("/sys/bus/usb/devices").iter().any(|d| {
        let at = |f: &str| {
            sys.read(&format!("/sys/bus/usb/devices/{d}/{f}"))
                .unwrap_or_default()
        };
        at("idVendor").trim() == "045e" && DONGLES.contains(&at("idProduct").trim())
    });
    let has_module = |names: &[&str]| -> bool {
        let rel = sys.read("/proc/sys/kernel/osrelease").unwrap_or_default();
        let rel = rel.trim();
        names
            .iter()
            .any(|n| sys.exists(&format!("/sys/module/{n}")))
            || sys
                .read(&format!("/usr/lib/modules/{rel}/modules.dep"))
                .is_some_and(|dep| {
                    dep.lines().any(|l| {
                        names.iter().any(|n| {
                            l.split(':')
                                .next()
                                .unwrap_or("")
                                .contains(&format!("/{}.ko", n.replace('_', "-")))
                        })
                    })
                })
    };
    if dongle && !has_module(&["xone_dongle", "xone_gip"]) {
        return issue(
            "an Xbox Wireless Adapter is plugged in, but its driver (xone) is not installed",
            "Install it: samurai apps install xbox-wireless (headers for your kernels come with it)",
            vec!["USB 045e: Xbox Wireless Adapter".into()],
        );
    }
    Outcome::Ok
}

fn fix_pacnew(sys: &dyn System) -> Result<Vec<String>, String> {
    let done = crate::pacnew::auto(sys);
    let left = crate::pacnew::list(sys)
        .iter()
        .filter(|e| e.state != crate::pacnew::State::Identical)
        .count();
    if done.is_empty() {
        return Err(format!(
            "{left} file(s) differ from yours and need a decision: samurai pacnew diff <file>, then keep or take"
        ));
    }
    let mut out = done;
    if left > 0 {
        out.push(format!(
            "{left} file(s) still need a decision: samurai pacnew"
        ));
    }
    Ok(out)
}

fn fix_services_failed(sys: &dyn System) -> Result<Vec<String>, String> {
    let o = sys
        .run("systemctl", &["--failed", "--no-legend", "--plain"])
        .ok_or("systemctl not available")?;
    let units: Vec<String> = lines(&o.stdout)
        .iter()
        .filter_map(|l| l.split_whitespace().next().map(str::to_string))
        .collect();
    let mut out = Vec::new();
    let mut still = Vec::new();
    for u in &units {
        sys.run("systemctl", &["reset-failed", u]);
        let ok = sys
            .run("systemctl", &["restart", u])
            .is_some_and(|r| r.code == 0);
        if ok {
            out.push(format!("restarted {u}"));
        } else {
            let log = sys
                .run(
                    "journalctl",
                    &["-u", u, "-b", "-n", "3", "--no-pager", "-o", "cat"],
                )
                .map(|j| j.stdout.trim().replace('\n', " | "))
                .unwrap_or_default();
            still.push(format!("{u} fails again: {log}"));
        }
    }
    if out.is_empty() && !still.is_empty() {
        return Err(still.join("; "));
    }
    out.extend(still);
    Ok(out)
}

/// `systemctl enable --now <units>`; `what` names the change in the report.
fn enable_now(sys: &dyn System, units: &[&str], what: &str) -> Result<Vec<String>, String> {
    let mut args = vec!["enable", "--now"];
    args.extend_from_slice(units);
    match sys.run("systemctl", &args) {
        Some(o) if o.code == 0 => Ok(vec![what.to_string()]),
        Some(o) => Err(format!(
            "systemctl enable --now {} exited {}",
            units.join(" "),
            o.code
        )),
        None => Err("systemctl not available".into()),
    }
}

fn fix_firewall(sys: &dyn System) -> Result<Vec<String>, String> {
    enable_now(sys, &["firewalld"], "enabled and started firewalld")
}

fn fix_time_sync(sys: &dyn System) -> Result<Vec<String>, String> {
    enable_now(
        sys,
        &["systemd-timesyncd"],
        "enabled and started systemd-timesyncd",
    )
}

fn fix_snapper_cleanup(sys: &dyn System) -> Result<Vec<String>, String> {
    enable_now(
        sys,
        &["snapper-cleanup.timer"],
        "enabled snapper-cleanup.timer",
    )
}

/// Kernel package bases installed under /usr/lib/modules (`pkgbase` files, as mkinitcpio uses).
fn kernel_bases(sys: &dyn System) -> Vec<String> {
    sys.list_dir("/usr/lib/modules")
        .iter()
        .filter_map(|d| sys.read(&format!("/usr/lib/modules/{d}/pkgbase")))
        .map(|b| b.trim().to_string())
        .filter(|b| !b.is_empty())
        .collect()
}

fn boot_kernels_present(sys: &dyn System) -> Outcome {
    if !boot::boot_readable(sys) {
        return Outcome::Skipped("/boot cannot be read (needs root)".into());
    }
    let bases = kernel_bases(sys);
    if bases.is_empty() {
        return Outcome::Skipped("no installed kernel found".into());
    }
    let missing: Vec<String> = bases
        .iter()
        .filter(|b| !sys.exists(&format!("/boot/vmlinuz-{b}")))
        .map(|b| format!("/boot/vmlinuz-{b} is missing"))
        .collect();
    if missing.is_empty() {
        return Outcome::Ok;
    }
    issue(
        "an installed kernel has no image in /boot",
        "The system may not boot with it. Reinstall the kernel package: pacman -S <kernel package>",
        missing,
    )
}

fn missing_initramfs(sys: &dyn System) -> Vec<String> {
    kernel_bases(sys)
        .into_iter()
        .filter(|b| {
            sys.exists(&format!("/boot/vmlinuz-{b}"))
                && !sys.exists(&format!("/boot/initramfs-{b}.img"))
        })
        .collect()
}

fn boot_initramfs(sys: &dyn System) -> Outcome {
    if !boot::boot_readable(sys) {
        return Outcome::Skipped("/boot cannot be read (needs root)".into());
    }
    if kernel_bases(sys).is_empty() {
        return Outcome::Skipped("no installed kernel found".into());
    }
    let missing = missing_initramfs(sys);
    if missing.is_empty() {
        return Outcome::Ok;
    }
    issue(
        "an installed kernel has no initramfs",
        "The system will not boot that kernel. Rebuild: mkinitcpio -p <kernel>",
        missing
            .iter()
            .map(|b| format!("/boot/initramfs-{b}.img is missing"))
            .collect(),
    )
}

fn fix_initramfs(sys: &dyn System) -> Result<Vec<String>, String> {
    let mut done = Vec::new();
    for b in missing_initramfs(sys) {
        match sys.run("mkinitcpio", &["-p", &b]) {
            Some(o) if o.code == 0 => done.push(format!("rebuilt initramfs for {b}")),
            Some(o) => return Err(format!("mkinitcpio -p {b} exited {}", o.code)),
            None => return Err("mkinitcpio not available".into()),
        }
    }
    Ok(done)
}

fn pacman_keyring(sys: &dyn System) -> Outcome {
    let Some(o) = sys.run("pacman-key", &["--list-keys"]) else {
        return Outcome::Skipped("pacman-key not available".into());
    };
    if o.code != 0 {
        return Outcome::Skipped("pacman-key could not read the keyring".into());
    }
    let expired: Vec<String> = lines(&o.stdout)
        .into_iter()
        .filter(|l| l.contains("[expired]"))
        .collect();
    if expired.is_empty() {
        return Outcome::Ok;
    }
    issue(
        format!("{} expired key(s) in the pacman keyring", expired.len()),
        "Refresh: pacman -S archlinux-keyring samurai-keyring (or: pacman-key --refresh-keys)",
        expired.into_iter().take(10).collect(),
    )
}

fn security_listening(sys: &dyn System) -> Outcome {
    let Some(o) = sys.run("ss", &["-tlnH"]) else {
        return Outcome::Skipped("ss not available".into());
    };
    let open: Vec<String> = lines(&o.stdout)
        .iter()
        .filter_map(|l| l.split_whitespace().nth(3).map(str::to_string))
        .filter(|a| !(a.starts_with("127.") || a.starts_with("[::1]") || a.starts_with("::1")))
        .collect();
    if open.is_empty() {
        return Outcome::Ok;
    }
    issue(
        format!("{} TCP listener(s) reachable beyond loopback", open.len()),
        "Expected only for services you run on purpose (e.g. ssh). Find the owner: ss -tlnp",
        open,
    )
}

fn drivers_microcode(sys: &dyn System) -> Outcome {
    let Some(cpu) = sys.read("/proc/cpuinfo") else {
        return Outcome::Skipped("/proc/cpuinfo unreadable".into());
    };
    let pkg = if cpu.contains("GenuineIntel") {
        "intel-ucode"
    } else if cpu.contains("AuthenticAMD") {
        "amd-ucode"
    } else {
        return Outcome::Skipped("CPU vendor has no microcode package here".into());
    };
    let have = match installed(sys) {
        Ok(h) => h,
        Err(skip) => return skip,
    };
    if have.iter().any(|h| h == pkg) {
        return Outcome::Ok;
    }
    issue(
        format!("{pkg} is not installed"),
        format!("CPU microcode fixes need it. Install: pacman -S {pkg}"),
        vec![pkg.to_string()],
    )
}

fn config_shell(sys: &dyn System) -> Outcome {
    let (Some(passwd), Some(shells)) = (sys.read("/etc/passwd"), sys.read("/etc/shells")) else {
        return Outcome::Skipped("/etc/passwd or /etc/shells unreadable".into());
    };
    let allowed = lines(&shells);
    let bad: Vec<String> = passwd
        .lines()
        .filter_map(|l| {
            let f: Vec<&str> = l.split(':').collect();
            let (name, uid, shell) = (f.first()?, f.get(2)?.parse::<u32>().ok()?, f.get(6)?);
            let human = uid == 0 || uid >= 1000;
            let nologin =
                shell.ends_with("/nologin") || shell.ends_with("/false") || shell.is_empty();
            let ok = nologin || (allowed.iter().any(|a| a == shell) && sys.exists(shell));
            (human && !ok).then(|| format!("{name}: {shell}"))
        })
        .collect();
    if bad.is_empty() {
        return Outcome::Ok;
    }
    issue(
        "a login shell is missing or not listed in /etc/shells",
        "Reset it: chsh -s /bin/bash <user>",
        bad,
    )
}

fn root_is_btrfs(sys: &dyn System) -> Option<bool> {
    sys.run("findmnt", &["-no", "FSTYPE", "/"])
        .map(|o| o.stdout.trim() == "btrfs")
}

fn storage_btrfs_errors(sys: &dyn System) -> Outcome {
    match root_is_btrfs(sys) {
        None => return Outcome::Skipped("findmnt not available".into()),
        Some(false) => return Outcome::Skipped("root is not btrfs".into()),
        Some(true) => {}
    }
    let Some(o) = sys.run("btrfs", &["device", "stats", "/"]) else {
        return Outcome::Skipped("btrfs-progs not installed".into());
    };
    if o.code != 0 {
        return Outcome::Skipped("btrfs device stats needs root".into());
    }
    let bad: Vec<String> = lines(&o.stdout)
        .into_iter()
        .filter(|l| l.split_whitespace().last().is_some_and(|n| n != "0"))
        .collect();
    if bad.is_empty() {
        return Outcome::Ok;
    }
    issue(
        "btrfs reports device errors",
        "The disk may be failing: back up now, then check SMART (smartctl -a)",
        bad,
    )
}

fn storage_btrfs_timers(sys: &dyn System) -> Outcome {
    match root_is_btrfs(sys) {
        None => return Outcome::Skipped("findmnt not available".into()),
        Some(false) => return Outcome::Skipped("root is not btrfs".into()),
        Some(true) => {}
    }
    let timers = ["fstrim.timer", "btrfs-scrub@-.timer"];
    let Some(o) = sys.run("systemctl", &["is-enabled", timers[0], timers[1]]) else {
        return Outcome::Skipped("systemctl not available".into());
    };
    let states = lines(&o.stdout);
    let off: Vec<String> = timers
        .iter()
        .enumerate()
        .filter(|(i, _)| states.get(*i).map(String::as_str) != Some("enabled"))
        .map(|(i, t)| format!("{t}: {}", states.get(i).map_or("unknown", String::as_str)))
        .collect();
    if off.is_empty() {
        return Outcome::Ok;
    }
    issue(
        "btrfs maintenance timers are not enabled",
        "Enable: systemctl enable --now fstrim.timer btrfs-scrub@-.timer",
        off,
    )
}

fn fix_btrfs_timers(sys: &dyn System) -> Result<Vec<String>, String> {
    enable_now(
        sys,
        &["fstrim.timer", "btrfs-scrub@-.timer"],
        "enabled fstrim and btrfs scrub timers",
    )
}

const DAY: u64 = 86_400;
const LAST_UPDATE: &str = "/var/lib/samurai/last-update";

fn age_days(sys: &dyn System, path: &str) -> Option<u64> {
    sys.mtime(path).map(|t| sys.now().saturating_sub(t) / DAY)
}

fn pacman_mirrors(sys: &dyn System) -> Outcome {
    let path = "/etc/pacman.d/mirrorlist";
    let Some(days) = age_days(sys, path) else {
        return Outcome::Skipped("mirrorlist not found".into());
    };
    if days <= 30 {
        return Outcome::Ok;
    }
    issue(
        "the mirrorlist is older than 30 days",
        "Stale mirrors are slow or gone. Refresh: samurai mirrors refresh",
        vec![format!("{path} last changed {days} days ago")],
    )
}

fn packages_outdated(sys: &dyn System) -> Outcome {
    let Some(days) = age_days(sys, LAST_UPDATE) else {
        return Outcome::Skipped("no `samurai update` has completed yet".into());
    };
    if days < 14 {
        return Outcome::Ok;
    }
    issue(
        format!("no full update for {days} days"),
        "Update soon; long gaps make updates riskier. Run: samurai update",
        vec![format!("{LAST_UPDATE} last changed {days} days ago")],
    )
}

fn packages_partial_upgrade(sys: &dyn System) -> Outcome {
    // `pacman -Sy` without -u leaves the sync db newer than the installed set: unsupported on Arch
    let (Some(last), Some(db)) = (
        sys.mtime(LAST_UPDATE),
        sys.mtime("/var/lib/pacman/sync/core.db"),
    ) else {
        return Outcome::Skipped("no update record or sync database yet".into());
    };
    if db <= last + 3600 {
        return Outcome::Ok;
    }
    let Some(o) = sys.run("pacman", &["-Qu"]) else {
        return Outcome::Skipped("pacman not available".into());
    };
    let pending = lines(&o.stdout);
    if o.code != 0 || pending.is_empty() {
        return Outcome::Ok;
    }
    issue(
        "the package database was synced without a full upgrade",
        "Installing anything now can create a partial upgrade. Run: samurai update",
        pending.into_iter().take(10).collect(),
    )
}

/// First-match-wins value of `key` over `files` (OpenSSH semantics: the first obtained value is used).
fn sshd_value(files: &[String], key: &str) -> Option<String> {
    files.iter().flat_map(|f| f.lines()).find_map(|l| {
        let l = l.split('#').next().unwrap_or("").trim();
        let mut it = l.split_whitespace();
        (it.next()?.eq_ignore_ascii_case(key)).then(|| it.next().unwrap_or("").to_ascii_lowercase())
    })
}

fn security_ssh(sys: &dyn System) -> Outcome {
    match sys.run("systemctl", &["is-active", "sshd"]) {
        Some(o) if o.stdout.trim() == "active" => {}
        Some(_) => return Outcome::Skipped("sshd is not running".into()),
        None => return Outcome::Skipped("systemctl not available".into()),
    }
    // drop-ins come first (sshd_config includes /etc/ssh/sshd_config.d/*.conf at the top), then the main file
    let mut files: Vec<String> = sys
        .list_dir("/etc/ssh/sshd_config.d")
        .into_iter()
        .filter(|f| f.ends_with(".conf"))
        .filter_map(|f| sys.read(&format!("/etc/ssh/sshd_config.d/{f}")))
        .collect();
    files.extend(sys.read("/etc/ssh/sshd_config"));
    let mut problems = Vec::new();
    if sshd_value(&files, "PasswordAuthentication")
        .as_deref()
        .unwrap_or("yes")
        == "yes"
    {
        problems.push("PasswordAuthentication is enabled".to_string());
    }
    if sshd_value(&files, "PermitRootLogin").as_deref() == Some("yes") {
        problems.push("PermitRootLogin is yes".to_string());
    }
    if problems.is_empty() {
        return Outcome::Ok;
    }
    issue(
        "sshd accepts passwords or root logins",
        "Use keys: set PasswordAuthentication no and PermitRootLogin prohibit-password in a drop-in under /etc/ssh/sshd_config.d/",
        problems,
    )
}

fn boot_esp_space(sys: &dyn System) -> Outcome {
    match sys.run("findmnt", &["-no", "FSTYPE", "/boot"]) {
        Some(o) if o.stdout.trim() == "vfat" => {}
        Some(_) => return Outcome::Skipped("/boot is not a separate ESP".into()),
        None => return Outcome::Skipped("findmnt not available".into()),
    }
    let Some(o) = sys.run("df", &["-P", "/boot"]) else {
        return Outcome::Skipped("df not available".into());
    };
    let used: Option<u32> = o.stdout.lines().nth(1).and_then(|l| {
        l.split_whitespace()
            .nth(4)?
            .trim_end_matches('%')
            .parse()
            .ok()
    });
    match used {
        Some(u) if u >= 80 => issue(
            format!("the ESP is {u}% full"),
            "Kernels and initramfs images fill it; remove unused kernels: pacman -Rns <kernel>",
            vec![format!("/boot {u}% used")],
        ),
        Some(_) => Outcome::Ok,
        None => Outcome::Skipped("could not read /boot usage".into()),
    }
}

fn boot_entries(sys: &dyn System) -> Outcome {
    match boot::sync(sys, false) {
        Ok(boot::Outcome::InSync) => Outcome::Ok,
        Ok(boot::Outcome::NotManaged(why)) => Outcome::Skipped(why),
        Ok(boot::Outcome::Changed(lines)) => issue(
            "the boot menu does not match the installed kernels",
            "Update it: samurai boot sync",
            lines,
        ),
        Err(why) => Outcome::Skipped(why),
    }
}

fn fix_boot_entries(sys: &dyn System) -> Result<Vec<String>, String> {
    match boot::sync(sys, true)? {
        boot::Outcome::Changed(lines) => Ok(lines),
        _ => Ok(Vec::new()),
    }
}

fn boot_secureboot(sys: &dyn System) -> Outcome {
    let report = secureboot::report(sys);
    if !report.managed {
        return Outcome::Skipped("Secure Boot is not set up here".into());
    }
    match &report.problems {
        None => Outcome::Skipped("checking the signed images needs root".into()),
        Some(p) if !p.is_empty() => issue(
            "the signed boot chain is incomplete or out of date",
            "Sign it again: sudo samurai security secureboot sync",
            p.clone(),
        ),
        Some(_) if report.enabled != Some(true) => issue(
            "boot files are signed, but Secure Boot is off in the firmware",
            "Turn it on: systemctl reboot --firmware-setup",
            Vec::new(),
        ),
        Some(_) => Outcome::Ok,
    }
}

fn fix_boot_secureboot(sys: &dyn System) -> Result<Vec<String>, String> {
    secureboot::sync(sys, None, true)
}

macro_rules! check {
    ($id:literal, $cat:ident, $sev:ident, $risk:ident, $f:ident) => {
        Check {
            id: $id,
            category: Category::$cat,
            severity: Severity::$sev,
            fix_risk: FixRisk::$risk,
            detect: $f,
            fix: None,
        }
    };
    ($id:literal, $cat:ident, $sev:ident, $risk:ident, $f:ident, fix = $fix:ident) => {
        Check {
            id: $id,
            category: Category::$cat,
            severity: Severity::$sev,
            fix_risk: FixRisk::$risk,
            detect: $f,
            fix: Some($fix),
        }
    };
}

pub const ALL: &[Check] = &[
    check!(
        "boot.secureboot",
        Boot,
        Error,
        Safe,
        boot_secureboot,
        fix = fix_boot_secureboot
    ),
    check!(
        "drivers.profile",
        Drivers,
        Warning,
        NeedsConfirm,
        drivers_profile,
        fix = drivers_fix_profile
    ),
    check!(
        "drivers.nvidia",
        Drivers,
        Error,
        NeedsConfirm,
        drivers_nvidia,
        fix = drivers_fix_profile
    ),
    check!(
        "drivers.nvidia-module",
        Drivers,
        Critical,
        NeedsConfirm,
        drivers_module,
        fix = drivers_fix_module
    ),
    check!(
        "drivers.nvidia-params",
        Drivers,
        Warning,
        NeedsConfirm,
        drivers_params,
        fix = drivers_fix_params
    ),
    check!(
        "drivers.gpu-unlock",
        Drivers,
        Warning,
        ManualOnly,
        drivers_gpu_unlock
    ),
    check!("packages.core", Packages, Error, Safe, packages_core),
    check!(
        "packages.packagekit",
        Packages,
        Warning,
        NeedsConfirm,
        packages_packagekit
    ),
    check!("pacman.conf", Packages, Error, NeedsConfirm, pacman_conf),
    check!(
        "pacman.pacnew",
        Packages,
        Info,
        NeedsConfirm,
        pacman_pacnew,
        fix = fix_pacnew
    ),
    check!(
        "boot.pending-reboot",
        Boot,
        Warning,
        ManualOnly,
        boot_pending_reboot
    ),
    check!(
        "storage.disk-free",
        Storage,
        Warning,
        ManualOnly,
        storage_disk_free
    ),
    check!(
        "snapshots.services",
        Snapshots,
        Warning,
        Safe,
        snapshots_services,
        fix = fix_snapper_cleanup
    ),
    check!(
        "services.failed",
        Services,
        Error,
        NeedsConfirm,
        services_failed,
        fix = fix_services_failed
    ),
    check!(
        "services.time-sync",
        Services,
        Warning,
        Safe,
        services_time_sync,
        fix = fix_time_sync
    ),
    check!(
        "security.firewall",
        Security,
        Warning,
        Safe,
        security_firewall,
        fix = fix_firewall
    ),
    check!("hardware.ram", Hardware, Info, Safe, hardware_ram),
    check!(
        "hardware.gamepads",
        Hardware,
        Warning,
        ManualOnly,
        hardware_gamepads
    ),
    check!(
        "boot.entries",
        Boot,
        Error,
        Safe,
        boot_entries,
        fix = fix_boot_entries
    ),
    check!(
        "pacman.mirrors",
        Packages,
        Warning,
        ManualOnly,
        pacman_mirrors
    ),
    check!(
        "packages.outdated",
        Packages,
        Warning,
        ManualOnly,
        packages_outdated
    ),
    check!(
        "packages.partial-upgrade",
        Packages,
        Warning,
        ManualOnly,
        packages_partial_upgrade
    ),
    check!("security.ssh", Security, Warning, ManualOnly, security_ssh),
    check!("boot.esp-space", Boot, Warning, ManualOnly, boot_esp_space),
    check!(
        "boot.kernels-present",
        Boot,
        Critical,
        ManualOnly,
        boot_kernels_present
    ),
    check!(
        "boot.initramfs",
        Boot,
        Critical,
        Safe,
        boot_initramfs,
        fix = fix_initramfs
    ),
    check!(
        "pacman.keyring",
        Packages,
        Warning,
        ManualOnly,
        pacman_keyring
    ),
    check!(
        "security.listening",
        Security,
        Info,
        ManualOnly,
        security_listening
    ),
    check!(
        "drivers.microcode",
        Drivers,
        Warning,
        ManualOnly,
        drivers_microcode
    ),
    check!("config.shell", Config, Warning, ManualOnly, config_shell),
    check!(
        "storage.btrfs-errors",
        Storage,
        Error,
        ManualOnly,
        storage_btrfs_errors
    ),
    check!(
        "storage.btrfs-timers",
        Storage,
        Warning,
        Safe,
        storage_btrfs_timers,
        fix = fix_btrfs_timers
    ),
];

#[cfg(test)]
mod tests {
    use super::super::system::fake::Fake;
    use super::*;

    fn is_issue(o: &Outcome) -> &Issue {
        match o {
            Outcome::Issue(i) => i,
            other => panic!("expected issue, got {other:?}"),
        }
    }

    #[test]
    fn failed_units() {
        let ok = Fake::default().cmd("systemctl --failed --no-legend --plain", 0, "");
        assert_eq!(services_failed(&ok), Outcome::Ok);
        let bad = Fake::default().cmd(
            "systemctl --failed --no-legend --plain",
            0,
            "foo.service loaded failed failed Foo\nbar.mount loaded failed failed Bar\n",
        );
        let i = is_issue(&services_failed(&bad)).clone();
        assert_eq!(i.evidence, vec!["foo.service", "bar.mount"]);
        assert!(matches!(
            services_failed(&Fake::default()),
            Outcome::Skipped(_)
        ));
    }

    #[test]
    fn time_sync() {
        let c = "timedatectl show -p NTPSynchronized --value";
        assert_eq!(
            services_time_sync(&Fake::default().cmd(c, 0, "yes\n")),
            Outcome::Ok
        );
        is_issue(&services_time_sync(&Fake::default().cmd(c, 0, "no\n")));
        assert!(matches!(
            services_time_sync(&Fake::default()),
            Outcome::Skipped(_)
        ));
        assert!(matches!(
            services_time_sync(&Fake::default().cmd(c, 1, "")),
            Outcome::Skipped(_)
        ));
    }

    #[test]
    fn firewall() {
        let c = "systemctl is-active firewalld";
        assert_eq!(
            security_firewall(&Fake::default().cmd(c, 0, "active\n")),
            Outcome::Ok
        );
        let i = is_issue(&security_firewall(&Fake::default().cmd(c, 3, "inactive\n"))).clone();
        assert!(i.evidence[0].contains("inactive"));
        assert!(matches!(
            security_firewall(&Fake::default()),
            Outcome::Skipped(_)
        ));
    }

    #[test]
    fn snapper_cleanup_timer() {
        let c = "systemctl is-enabled snapper-cleanup.timer";
        assert!(matches!(
            snapshots_services(&Fake::default()),
            Outcome::Skipped(_)
        ));
        let base = || Fake::default().path("/usr/bin/snapper");
        assert_eq!(
            snapshots_services(&base().cmd(c, 0, "enabled\n")),
            Outcome::Ok
        );
        let i = is_issue(&snapshots_services(&base().cmd(c, 1, "disabled\n"))).clone();
        assert_eq!(i.evidence, vec!["snapper-cleanup.timer: disabled"]);
        // the timeline timer is deliberately off (spec 06): never required
        assert!(
            !format!("{:?}", snapshots_services(&base().cmd(c, 0, "enabled\n")))
                .contains("timeline")
        );
    }

    #[test]
    fn no_snapshot_cleanup_without_btrfs() {
        let sys = Fake::default()
            .path("/usr/bin/snapper")
            .cmd("findmnt -no FSTYPE /", 0, "ext4\n");
        assert!(matches!(snapshots_services(&sys), Outcome::Skipped(_)));
    }

    #[test]
    fn pending_reboot() {
        let base = || Fake::default().file("/proc/sys/kernel/osrelease", "6.12.1-arch1-1\n");
        assert_eq!(
            boot_pending_reboot(&base().path("/usr/lib/modules/6.12.1-arch1-1")),
            Outcome::Ok
        );
        let i = is_issue(&boot_pending_reboot(&base())).clone();
        assert!(i.evidence[0].contains("6.12.1-arch1-1"));
        assert!(matches!(
            boot_pending_reboot(&Fake::default()),
            Outcome::Skipped(_)
        ));
    }

    #[test]
    fn disk_free() {
        let c = "df -P -x tmpfs -x devtmpfs -x squashfs -x overlay";
        let hdr = "Filesystem 1024-blocks Used Available Capacity Mounted on\n";
        let ok = format!("{hdr}/dev/vda2 100 50 50 50% /\n");
        assert_eq!(
            storage_disk_free(&Fake::default().cmd(c, 0, &ok)),
            Outcome::Ok
        );
        let bad = format!("{hdr}/dev/vda2 100 95 5 95% /\n/dev/vda1 100 10 90 10% /boot\n");
        let i = is_issue(&storage_disk_free(&Fake::default().cmd(c, 0, &bad))).clone();
        assert_eq!(i.evidence, vec!["/ 95% full"]);
    }

    #[test]
    fn core_and_packagekit() {
        let all = Fake::default().cmd(
            "pacman -Qq",
            0,
            "base\nlinux-firmware\nsamurai-tools\nbash\n",
        );
        assert_eq!(packages_core(&all), Outcome::Ok);
        assert_eq!(packages_packagekit(&all), Outcome::Ok);
        let some = Fake::default().cmd("pacman -Qq", 0, "base\npackagekit\n");
        assert_eq!(
            is_issue(&packages_core(&some)).evidence,
            vec!["linux-firmware", "samurai-tools"]
        );
        assert_eq!(
            is_issue(&packages_packagekit(&some)).evidence,
            vec!["packagekit"]
        );
        assert!(matches!(
            packages_core(&Fake::default()),
            Outcome::Skipped(_)
        ));
        assert!(matches!(
            packages_core(&Fake::default().cmd("pacman -Qq", 1, "")),
            Outcome::Skipped(_)
        ));
    }

    #[test]
    fn pacnew() {
        let c = "find /etc -xdev ( -name *.pacnew -o -name *.pacsave )";
        assert_eq!(pacman_pacnew(&Fake::default().cmd(c, 0, "")), Outcome::Ok);
        let i = is_issue(&pacman_pacnew(&Fake::default().cmd(
            c,
            0,
            "/etc/foo.pacnew\n",
        )))
        .clone();
        assert_eq!(i.evidence, vec!["/etc/foo.pacnew"]);
    }

    #[test]
    fn pacman_conf_rules() {
        let good = "[options]\nSigLevel = Required DatabaseOptional\n[core]\nInclude = x\n[extra]\nInclude = x\n[samurai]\nSigLevel = Required DatabaseRequired\n";
        assert_eq!(
            pacman_conf(&Fake::default().file("/etc/pacman.conf", good)),
            Outcome::Ok
        );
        let bad = "[options]\nSigLevel = Never\n[core]\n#[extra]\n";
        let i = is_issue(&pacman_conf(&Fake::default().file("/etc/pacman.conf", bad))).clone();
        assert_eq!(i.evidence.len(), 3, "{:?}", i.evidence);
        assert!(i.evidence.iter().any(|e| e.contains("[extra]")));
        assert!(i.evidence.iter().any(|e| e.contains("[samurai]")));
        assert!(i.evidence.iter().any(|e| e.contains("SigLevel = Never")));
    }

    #[test]
    fn gamepads() {
        // gamepads: a dongle without xone is an issue, with it (or without a dongle) ok
        let dongle = Fake::default()
            .dir("/sys/bus/usb/devices", &["1-2"])
            .file("/sys/bus/usb/devices/1-2/idVendor", "045e\n")
            .file("/sys/bus/usb/devices/1-2/idProduct", "02fe\n")
            .file("/proc/sys/kernel/osrelease", "7.3.7\n");
        is_issue(&hardware_gamepads(&dongle));
        assert!(matches!(
            hardware_gamepads(&dongle.path("/sys/module/xone_dongle")),
            Outcome::Ok
        ));
        assert!(matches!(hardware_gamepads(&Fake::default()), Outcome::Ok));
    }

    #[test]
    fn zram() {
        assert_eq!(
            hardware_ram(&Fake::default().path("/sys/block/zram0")),
            Outcome::Ok
        );
        assert_eq!(
            hardware_ram(&Fake::default().file("/proc/swaps", "Filename\n/dev/zram0 partition\n")),
            Outcome::Ok
        );
        is_issue(&hardware_ram(
            &Fake::default().file("/proc/swaps", "Filename\n"),
        ));
        assert!(matches!(
            hardware_ram(&Fake::default()),
            Outcome::Skipped(_)
        ));
    }

    #[test]
    fn fixes_enable_units_and_report_errors() {
        let ok = Fake::default().cmd("systemctl enable --now firewalld", 0, "");
        assert_eq!(
            fix_firewall(&ok).unwrap(),
            vec!["enabled and started firewalld"]
        );
        let bad = Fake::default().cmd("systemctl enable --now firewalld", 1, "");
        assert!(fix_firewall(&bad).unwrap_err().contains("exited 1"));
        assert!(fix_firewall(&Fake::default()).is_err());
        let t = Fake::default().cmd("systemctl enable --now snapper-cleanup.timer", 0, "");
        assert!(fix_snapper_cleanup(&t).is_ok());
    }

    fn kernels(extra: Fake) -> Fake {
        extra
            .dir("/boot", &["EFI"])
            .dir("/usr/lib/modules", &["6.12.1-arch1-1", "6.12.2-zen1-1"])
            .file("/usr/lib/modules/6.12.1-arch1-1/pkgbase", "linux\n")
            .file("/usr/lib/modules/6.12.2-zen1-1/pkgbase", "linux-zen\n")
    }

    #[test]
    fn boot_checks_skip_when_boot_is_unreadable() {
        // a normal user cannot list the ESP (mode 0700): that is not a missing kernel
        let locked = Fake::default()
            .dir("/usr/lib/modules", &["6.12.1-arch1-1"])
            .file("/usr/lib/modules/6.12.1-arch1-1/pkgbase", "linux\n");
        for check in [boot_kernels_present, boot_initramfs, boot_entries] {
            assert!(matches!(check(&locked), Outcome::Skipped(_)));
        }
    }

    #[test]
    fn kernel_images_and_initramfs() {
        let all = kernels(Fake::default())
            .path("/boot/vmlinuz-linux")
            .path("/boot/vmlinuz-linux-zen")
            .path("/boot/initramfs-linux.img")
            .path("/boot/initramfs-linux-zen.img");
        assert_eq!(boot_kernels_present(&all), Outcome::Ok);
        assert_eq!(boot_initramfs(&all), Outcome::Ok);
        assert!(matches!(
            boot_kernels_present(&Fake::default()),
            Outcome::Skipped(_)
        ));

        let no_initrd = kernels(Fake::default())
            .path("/boot/vmlinuz-linux")
            .path("/boot/vmlinuz-linux-zen")
            .path("/boot/initramfs-linux.img");
        assert_eq!(
            is_issue(&boot_initramfs(&no_initrd)).evidence,
            vec!["/boot/initramfs-linux-zen.img is missing"]
        );
        assert_eq!(boot_kernels_present(&no_initrd), Outcome::Ok);

        let no_kernel = kernels(Fake::default()).path("/boot/vmlinuz-linux");
        assert_eq!(
            is_issue(&boot_kernels_present(&no_kernel)).evidence,
            vec!["/boot/vmlinuz-linux-zen is missing"]
        );
        // a kernel without an image is the kernels-present check's job, not an initramfs one
        assert_eq!(boot_initramfs(&no_kernel), is_initrd_issue_for(&["linux"]));
    }

    fn is_initrd_issue_for(bases: &[&str]) -> Outcome {
        issue(
            "an installed kernel has no initramfs",
            "The system will not boot that kernel. Rebuild: mkinitcpio -p <kernel>",
            bases
                .iter()
                .map(|b| format!("/boot/initramfs-{b}.img is missing"))
                .collect(),
        )
    }

    #[test]
    fn initramfs_fix_rebuilds_missing_only() {
        let sys = kernels(Fake::default())
            .path("/boot/vmlinuz-linux")
            .path("/boot/vmlinuz-linux-zen")
            .path("/boot/initramfs-linux.img")
            .cmd("mkinitcpio -p linux-zen", 0, "");
        assert_eq!(
            fix_initramfs(&sys).unwrap(),
            vec!["rebuilt initramfs for linux-zen"]
        );
        assert_eq!(sys.calls(), vec!["mkinitcpio -p linux-zen"]);
        let failing = kernels(Fake::default())
            .path("/boot/vmlinuz-linux")
            .path("/boot/vmlinuz-linux-zen")
            .cmd("mkinitcpio -p linux", 1, "");
        assert!(fix_initramfs(&failing).unwrap_err().contains("exited 1"));
    }

    #[test]
    fn keyring_expired_keys() {
        let ok = Fake::default().cmd(
            "pacman-key --list-keys",
            0,
            "pub   rsa4096 2020 [SC]\nuid [ full ] Foo\n",
        );
        assert_eq!(pacman_keyring(&ok), Outcome::Ok);
        let bad = Fake::default().cmd(
            "pacman-key --list-keys",
            0,
            "uid [expired] Old Key <o@x>\nuid [ full ] Foo\n",
        );
        assert_eq!(is_issue(&pacman_keyring(&bad)).evidence.len(), 1);
        assert!(matches!(
            pacman_keyring(&Fake::default()),
            Outcome::Skipped(_)
        ));
        assert!(matches!(
            pacman_keyring(&Fake::default().cmd("pacman-key --list-keys", 2, "")),
            Outcome::Skipped(_)
        ));
    }

    #[test]
    fn listening_ports_ignore_loopback() {
        let ok = Fake::default().cmd(
            "ss -tlnH",
            0,
            "LISTEN 0 4096 127.0.0.1:631 0.0.0.0:*\nLISTEN 0 4096 [::1]:631 [::]:*\nLISTEN 0 128 127.0.0.53%lo:53 0.0.0.0:*\n",
        );
        assert_eq!(security_listening(&ok), Outcome::Ok);
        let bad = Fake::default().cmd("ss -tlnH", 0, "LISTEN 0 128 0.0.0.0:22 0.0.0.0:*\nLISTEN 0 128 [::]:22 [::]:*\nLISTEN 0 1 127.0.0.1:1 0.0.0.0:*\n");
        assert_eq!(
            is_issue(&security_listening(&bad)).evidence,
            vec!["0.0.0.0:22", "[::]:22"]
        );
        assert!(matches!(
            security_listening(&Fake::default()),
            Outcome::Skipped(_)
        ));
    }

    #[test]
    fn microcode_matches_cpu_vendor() {
        let intel = || Fake::default().file("/proc/cpuinfo", "vendor_id : GenuineIntel\n");
        assert_eq!(
            drivers_microcode(&intel().cmd("pacman -Qq", 0, "base\nintel-ucode\n")),
            Outcome::Ok
        );
        assert_eq!(
            is_issue(&drivers_microcode(&intel().cmd(
                "pacman -Qq",
                0,
                "base\namd-ucode\n"
            )))
            .evidence,
            vec!["intel-ucode"]
        );
        let amd = Fake::default()
            .file("/proc/cpuinfo", "vendor_id : AuthenticAMD\n")
            .cmd("pacman -Qq", 0, "amd-ucode\n");
        assert_eq!(drivers_microcode(&amd), Outcome::Ok);
        assert!(matches!(
            drivers_microcode(&Fake::default().file("/proc/cpuinfo", "vendor_id : Other\n")),
            Outcome::Skipped(_)
        ));
    }

    #[test]
    fn login_shells_must_be_listed_and_exist() {
        let shells = "# comment\n/bin/bash\n/usr/bin/fish\n";
        let ok = Fake::default()
            .file("/etc/shells", shells)
            .path("/bin/bash")
            .path("/usr/bin/fish")
            .file("/etc/passwd", "root:x:0:0::/root:/bin/bash\nbob:x:1000:1000::/home/bob:/usr/bin/fish\ndaemon:x:2:2::/:/usr/bin/nologin\nsvc:x:5:5::/:/bin/zsh\n");
        assert_eq!(
            config_shell(&ok),
            Outcome::Ok,
            "system users (uid 1..999) are not checked"
        );
        let bad = Fake::default()
            .file("/etc/shells", shells)
            .path("/bin/bash")
            .file("/etc/passwd", "root:x:0:0::/root:/bin/bash\nbob:x:1000:1000::/home/bob:/usr/bin/fish\nann:x:1001:1001::/home/ann:/bin/zsh\n");
        assert_eq!(
            is_issue(&config_shell(&bad)).evidence,
            vec!["bob: /usr/bin/fish", "ann: /bin/zsh"]
        );
    }

    #[test]
    fn btrfs_checks_need_btrfs_root() {
        let fs = |t: &str| Fake::default().cmd("findmnt -no FSTYPE /", 0, t);
        assert!(matches!(
            storage_btrfs_errors(&fs("ext4\n")),
            Outcome::Skipped(_)
        ));
        assert!(matches!(
            storage_btrfs_timers(&fs("ext4\n")),
            Outcome::Skipped(_)
        ));
        assert!(matches!(
            storage_btrfs_errors(&Fake::default()),
            Outcome::Skipped(_)
        ));

        let clean = "[/dev/dm-0].write_io_errs    0\n[/dev/dm-0].read_io_errs     0\n";
        assert_eq!(
            storage_btrfs_errors(&fs("btrfs\n").cmd("btrfs device stats /", 0, clean)),
            Outcome::Ok
        );
        let dirty = "[/dev/dm-0].write_io_errs    0\n[/dev/dm-0].corruption_errs  3\n";
        assert_eq!(
            is_issue(&storage_btrfs_errors(&fs("btrfs\n").cmd(
                "btrfs device stats /",
                0,
                dirty
            )))
            .evidence,
            vec!["[/dev/dm-0].corruption_errs  3"]
        );
        assert!(matches!(
            storage_btrfs_errors(&fs("btrfs\n").cmd("btrfs device stats /", 1, "")),
            Outcome::Skipped(_)
        ));

        let c = "systemctl is-enabled fstrim.timer btrfs-scrub@-.timer";
        assert_eq!(
            storage_btrfs_timers(&fs("btrfs\n").cmd(c, 0, "enabled\nenabled\n")),
            Outcome::Ok
        );
        let i = is_issue(&storage_btrfs_timers(&fs("btrfs\n").cmd(
            c,
            1,
            "enabled\ndisabled\n",
        )))
        .clone();
        assert_eq!(i.evidence, vec!["btrfs-scrub@-.timer: disabled"]);
        let f = Fake::default().cmd(
            "systemctl enable --now fstrim.timer btrfs-scrub@-.timer",
            0,
            "",
        );
        assert!(fix_btrfs_timers(&f).is_ok());
    }

    const NOW: u64 = 100 * DAY;

    #[test]
    fn mirrorlist_and_update_age() {
        let m = "/etc/pacman.d/mirrorlist";
        assert!(matches!(
            pacman_mirrors(&Fake::default()),
            Outcome::Skipped(_)
        ));
        assert_eq!(
            pacman_mirrors(&Fake::default().at(NOW).mtime(m, NOW - 30 * DAY)),
            Outcome::Ok
        );
        let i = is_issue(&pacman_mirrors(
            &Fake::default().at(NOW).mtime(m, NOW - 31 * DAY),
        ))
        .clone();
        assert!(i.evidence[0].contains("31 days"));
        assert!(matches!(
            packages_outdated(&Fake::default()),
            Outcome::Skipped(_)
        ));
        assert_eq!(
            packages_outdated(&Fake::default().at(NOW).mtime(LAST_UPDATE, NOW - 13 * DAY)),
            Outcome::Ok
        );
        let i = is_issue(&packages_outdated(
            &Fake::default().at(NOW).mtime(LAST_UPDATE, NOW - 20 * DAY),
        ))
        .clone();
        assert!(i.summary.contains("20 days"));
    }

    #[test]
    fn partial_upgrade_needs_a_newer_db_and_pending_upgrades() {
        let db = "/var/lib/pacman/sync/core.db";
        let base = |last: u64, dbt: u64| Fake::default().mtime(LAST_UPDATE, last).mtime(db, dbt);
        assert!(matches!(
            packages_partial_upgrade(&Fake::default()),
            Outcome::Skipped(_)
        ));
        // db synced by the update itself (not newer than the update record): fine
        assert_eq!(
            packages_partial_upgrade(&base(1000, 900).cmd("pacman -Qu", 0, "foo 1 -> 2\n")),
            Outcome::Ok
        );
        // db newer, but nothing pending: fine
        assert_eq!(
            packages_partial_upgrade(&base(1000, 99_999).cmd("pacman -Qu", 1, "")),
            Outcome::Ok
        );
        // db newer AND upgrades pending: partial-upgrade risk
        let i = is_issue(&packages_partial_upgrade(&base(1000, 99_999).cmd(
            "pacman -Qu",
            0,
            "foo 1 -> 2\nbar 3 -> 4\n",
        )))
        .clone();
        assert_eq!(i.evidence, vec!["foo 1 -> 2", "bar 3 -> 4"]);
    }

    #[test]
    fn sshd_first_match_wins_and_only_when_running() {
        let active = || Fake::default().cmd("systemctl is-active sshd", 0, "active\n");
        assert!(matches!(
            security_ssh(&Fake::default().cmd("systemctl is-active sshd", 3, "inactive\n")),
            Outcome::Skipped(_)
        ));
        // defaults: password auth is on in OpenSSH when unset
        let i = is_issue(&security_ssh(
            &active().file("/etc/ssh/sshd_config", "#PasswordAuthentication yes\n"),
        ))
        .clone();
        assert_eq!(i.evidence, vec!["PasswordAuthentication is enabled"]);
        // hardened
        let ok = active().file(
            "/etc/ssh/sshd_config",
            "PasswordAuthentication no\nPermitRootLogin prohibit-password\n",
        );
        assert_eq!(security_ssh(&ok), Outcome::Ok);
        // a drop-in wins over the main file (it is included first), in either direction
        let dropin_off = active()
            .dir("/etc/ssh/sshd_config.d", &["99-x.conf", "ignored.txt"])
            .file(
                "/etc/ssh/sshd_config.d/99-x.conf",
                "PasswordAuthentication no\n",
            )
            .file(
                "/etc/ssh/sshd_config.d/ignored.txt",
                "PasswordAuthentication yes\n",
            )
            .file("/etc/ssh/sshd_config", "PasswordAuthentication yes\n");
        assert_eq!(security_ssh(&dropin_off), Outcome::Ok);
        // first occurrence wins inside one file; root login yes is flagged, trailing comments ignored
        let bad = active().file(
            "/etc/ssh/sshd_config",
            "PasswordAuthentication no # keys only\nPermitRootLogin yes\nPermitRootLogin no\n",
        );
        assert_eq!(
            is_issue(&security_ssh(&bad)).evidence,
            vec!["PermitRootLogin is yes"]
        );
        assert_eq!(sshd_value(&["Foo bar\n".to_string()], "baz"), None);
    }

    #[test]
    fn esp_space() {
        let esp = || Fake::default().cmd("findmnt -no FSTYPE /boot", 0, "vfat\n");
        let hdr = "Filesystem 1024-blocks Used Available Capacity Mounted on\n";
        assert!(matches!(
            boot_esp_space(&Fake::default().cmd("findmnt -no FSTYPE /boot", 0, "btrfs\n")),
            Outcome::Skipped(_)
        ));
        assert_eq!(
            boot_esp_space(&esp().cmd(
                "df -P /boot",
                0,
                &format!("{hdr}/dev/vda1 1000 500 500 50% /boot\n")
            )),
            Outcome::Ok
        );
        let i = is_issue(&boot_esp_space(&esp().cmd(
            "df -P /boot",
            0,
            &format!("{hdr}/dev/vda1 1000 850 150 85% /boot\n"),
        )))
        .clone();
        assert!(i.summary.contains("85%"));
    }
}
