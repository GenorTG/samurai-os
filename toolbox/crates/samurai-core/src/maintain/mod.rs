//! `samurai maintain` (Toolbox "Maintenance" page): the routine Arch housekeeping that has no
//! other home: TRIM, package verification, btrfs scrub/balance, journal size, initramfs and
//! boot-menu regeneration. Mirrors, keyring, cache, orphans and `.pacnew` files stay in their own
//! commands (`samurai mirrors|fix|clean|pacnew`); the page calls those.
//!
//! Every command is a fixed argv over [`System`] (no shell, no caller paths), so each branch is
//! unit-tested with the fake. Reads work as a normal user; changes need root.

use crate::health::json_escape;
use crate::health::system::System;
use crate::security::is_root;

pub const USAGE: &str = "usage: samurai maintain <task> [options]

  status [--json]            what routine maintenance is due (trim timer, btrfs, journal, orphans)
  trim                       fstrim -av: tell SSDs which blocks are free (root)
  verify [--json]            pacman -Qkk: files that differ from their package (read-only)
  scrub <start|status>       btrfs scrub of / (root to start; runs in the background)
  balance <start|status>     btrfs balance of / (only mostly-empty chunks; root to start)
  journal <size>             shrink the system journal to <size>, e.g. 200M or 1G (root)
  initramfs                  rebuild the initramfs of every kernel: mkinitcpio -P (root)
  bootloader                 regenerate the boot menu entries: samurai boot sync (root)
  microcode                  install the CPU microcode package (intel-ucode or amd-ucode) (root)
  orphans [--json]           list packages nothing depends on (remove: samurai clean orphans)

Related: samurai mirrors refresh | fix keyring | clean pkgcache | pacnew | services reset-failed
";

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Job {
    Start,
    Status,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Cmd {
    Help,
    Status { json: bool },
    Trim,
    Verify { json: bool },
    Scrub(Job),
    Balance(Job),
    Journal { size: String },
    Initramfs,
    Bootloader,
    Microcode,
    Orphans { json: bool },
}

/// `200M`, `1G`: digits (no leading zero) and one unit, at most 64 GiB.
pub fn valid_journal_size(s: &str) -> bool {
    let Some(unit) = s.chars().last() else {
        return false;
    };
    let digits = &s[..s.len() - 1];
    if !matches!(unit, 'M' | 'G')
        || digits.is_empty()
        || digits.len() > 5
        || digits.starts_with('0')
        || !digits.chars().all(|c| c.is_ascii_digit())
    {
        return false;
    }
    let n: u64 = digits.parse().unwrap_or(u64::MAX);
    let mib = if unit == 'G' { n * 1024 } else { n };
    (16..=64 * 1024).contains(&mib)
}

pub fn parse_args(args: &[String]) -> Result<Cmd, String> {
    let mut json = false;
    let mut words: Vec<&str> = Vec::new();
    for a in args {
        match a.as_str() {
            "-h" | "--help" => return Ok(Cmd::Help),
            "--json" => json = true,
            s if s.starts_with('-') => return Err(format!("unknown option: {s}")),
            s => words.push(s),
        }
    }
    let job = |w: &str| match w {
        "start" => Ok(Job::Start),
        "status" => Ok(Job::Status),
        other => Err(format!("expected start or status, not {other:?}")),
    };
    match words.as_slice() {
        [] | ["help"] => Ok(Cmd::Help),
        ["status"] => Ok(Cmd::Status { json }),
        ["verify"] => Ok(Cmd::Verify { json }),
        ["orphans"] => Ok(Cmd::Orphans { json }),
        _ if json => Err("--json only applies to status, verify and orphans".into()),
        ["trim"] => Ok(Cmd::Trim),
        ["initramfs"] => Ok(Cmd::Initramfs),
        ["bootloader"] => Ok(Cmd::Bootloader),
        ["microcode"] => Ok(Cmd::Microcode),
        ["scrub", w] => Ok(Cmd::Scrub(job(w)?)),
        ["balance", w] => Ok(Cmd::Balance(job(w)?)),
        ["journal", size] if valid_journal_size(size) => Ok(Cmd::Journal {
            size: (*size).to_string(),
        }),
        ["journal", size] => Err(format!(
            "invalid journal size {size:?}: use e.g. 200M or 1G (16M to 64G)"
        )),
        _ => Err("expected: status | trim | verify | scrub | balance | journal | initramfs | bootloader | microcode | orphans".into()),
    }
}

// ------------------------------------------------------------------------------------ parsers

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Problem {
    pub package: String,
    pub path: String,
    pub reason: String,
    /// A config file listed in the package's backup array: a changed one is normal.
    pub backup: bool,
}

/// Problems from `pacman -Qkk`: `warning: pkg: /path (reason)`, `error: ...`, `backup file: ...`.
/// Summary lines (`pkg: 12 total files, 0 altered files`) are not problems.
pub fn parse_verify(out: &str) -> Vec<Problem> {
    out.lines()
        .filter_map(|line| {
            let (backup, rest) = match line.strip_prefix("backup file: ") {
                Some(r) => (true, r),
                None => (
                    false,
                    line.strip_prefix("warning: ")
                        .or_else(|| line.strip_prefix("error: "))?,
                ),
            };
            let (package, tail) = rest.split_once(": ")?;
            let (path, reason) = tail.rsplit_once(" (")?;
            let reason = reason.strip_suffix(')')?;
            (path.starts_with('/') && !package.contains(' ')).then(|| Problem {
                package: package.to_string(),
                path: path.to_string(),
                reason: reason.to_string(),
                backup,
            })
        })
        .collect()
}

/// `running`, `finished`, `aborted`, `none` (never ran) or `unknown`, from `btrfs scrub status`.
pub fn parse_scrub_state(out: &str) -> &'static str {
    if out.contains("no stats available") {
        return "none";
    }
    let status = out
        .lines()
        .find_map(|l| l.trim().strip_prefix("Status:"))
        .map(str::trim);
    match status {
        Some("running") => "running",
        Some("finished") => "finished",
        Some("aborted" | "interrupted") => "aborted",
        Some("no stats available") => "none",
        _ => "unknown",
    }
}

/// True when the scrub summary says anything but "no errors found".
pub fn scrub_has_errors(out: &str) -> bool {
    out.lines()
        .find_map(|l| l.trim().strip_prefix("Error summary:"))
        .is_some_and(|s| s.trim() != "no errors found")
}

/// `running`, `paused` or `none`, from `btrfs balance status`.
pub fn parse_balance_state(out: &str) -> &'static str {
    if out.contains("No balance found") {
        "none"
    } else if out.contains("is running") {
        "running"
    } else if out.contains("is paused") {
        "paused"
    } else {
        "none"
    }
}

/// Bytes from `journalctl --disk-usage`: "Archived and active journals take up 1.2G in the file
/// system."
pub fn parse_journal_usage(out: &str) -> Option<u64> {
    let word = out.split("take up ").nth(1)?.split_whitespace().next()?;
    crate::clean::parse_size(word)
}

/// `intel-ucode` or `amd-ucode` from the `vendor_id` line of /proc/cpuinfo.
pub fn microcode_package(cpuinfo: &str) -> Option<&'static str> {
    let vendor = cpuinfo
        .lines()
        .find_map(|l| l.strip_prefix("vendor_id"))?
        .split(':')
        .nth(1)?
        .trim();
    match vendor {
        "GenuineIntel" => Some("intel-ucode"),
        "AuthenticAMD" => Some("amd-ucode"),
        _ => None,
    }
}

// -------------------------------------------------------------------------------------- run

fn need_root(sys: &dyn System, what: &str) -> Result<(), String> {
    if is_root(sys) {
        Ok(())
    } else {
        Err(format!(
            "{what} needs root (try: sudo samurai maintain ...)"
        ))
    }
}

fn visible(sys: &dyn System, prog: &str, args: &[&str], what: &str) -> Result<(), String> {
    match sys.run_visible(prog, args) {
        Some(0) => Ok(()),
        Some(c) => Err(format!("{what}: {prog} exited {c}")),
        None => Err(format!("{what}: {prog} is not installed")),
    }
}

fn root_fstype(sys: &dyn System) -> String {
    sys.run("findmnt", &["-no", "FSTYPE", "/"])
        .filter(|o| o.code == 0)
        .map(|o| o.stdout.trim().to_string())
        .unwrap_or_default()
}

fn need_btrfs(sys: &dyn System) -> Result<(), String> {
    match root_fstype(sys).as_str() {
        "btrfs" => Ok(()),
        "" => Err("cannot tell which file system / uses".into()),
        other => Err(format!("/ is {other}, not btrfs: nothing to do")),
    }
}

pub fn orphans(sys: &dyn System) -> Vec<String> {
    sys.run("pacman", &["-Qdtq"])
        .filter(|o| o.code == 0)
        .map(|o| o.stdout.lines().map(str::to_string).collect())
        .unwrap_or_default()
}

fn timer_enabled(sys: &dyn System, timer: &str) -> bool {
    sys.run("systemctl", &["is-enabled", timer])
        .is_some_and(|o| o.code == 0)
}

fn status(sys: &dyn System, json: bool) -> String {
    let fstype = root_fstype(sys);
    let btrfs = fstype == "btrfs";
    let trim = timer_enabled(sys, "fstrim.timer");
    let (scrub, balance) = if btrfs {
        (
            sys.run("btrfs", &["scrub", "status", "/"])
                .map_or("unknown", |o| parse_scrub_state(&o.stdout)),
            sys.run("btrfs", &["balance", "status", "/"])
                .map_or("unknown", |o| parse_balance_state(&o.stdout)),
        )
    } else {
        ("n/a", "n/a")
    };
    let journal = sys
        .run("journalctl", &["--disk-usage"])
        .and_then(|o| parse_journal_usage(&o.stdout));
    let orphans = orphans(sys).len();
    let failed = sys
        .run(
            "systemctl",
            &["--failed", "--plain", "--no-legend", "--no-pager"],
        )
        .map_or(0, |o| {
            o.stdout.lines().filter(|l| !l.trim().is_empty()).count()
        });
    if json {
        return format!(
            "{{\"root_fstype\":\"{}\",\"btrfs\":{btrfs},\"trim_timer\":{trim},\"scrub\":\"{scrub}\",\"balance\":\"{balance}\",\"journal_bytes\":{},\"orphans\":{orphans},\"failed_units\":{failed}}}\n",
            json_escape(&fstype),
            journal.map_or("null".to_string(), |b| b.to_string()),
        );
    }
    format!(
        "root file system  {}\nweekly TRIM       {}\nbtrfs scrub       {scrub}\nbtrfs balance     {balance}\njournal size      {}\norphan packages   {orphans}\nfailed units      {failed}\n",
        if fstype.is_empty() { "unknown" } else { &fstype },
        if trim { "on (fstrim.timer)" } else { "off" },
        journal.map_or("unknown".to_string(), crate::clean::human),
    )
}

fn verify(sys: &dyn System, json: bool) -> Result<String, String> {
    let out = sys
        .run("pacman", &["-Qkk"])
        .ok_or("pacman is not installed")?;
    let all = parse_verify(&out.stdout);
    let (config, files): (Vec<_>, Vec<_>) = all.iter().partition(|p| p.backup);
    if json {
        let row = |p: &&Problem| {
            format!(
                "{{\"package\":\"{}\",\"path\":\"{}\",\"reason\":\"{}\",\"backup\":{}}}",
                json_escape(&p.package),
                json_escape(&p.path),
                json_escape(&p.reason),
                p.backup
            )
        };
        let rows: Vec<String> = files.iter().chain(config.iter()).map(row).collect();
        return Ok(format!(
            "{{\"root\":{},\"problems\":[{}]}}\n",
            is_root(sys),
            rows.join(",")
        ));
    }
    let mut text = String::new();
    for p in &files {
        text.push_str(&format!("{}: {} ({})\n", p.package, p.path, p.reason));
    }
    text.push_str(&format!(
        "{} package file(s) differ, {} changed config file(s) (normal)\n",
        files.len(),
        config.len()
    ));
    if !is_root(sys) {
        text.push_str("not root: files only root can read were skipped\n");
    }
    Ok(text)
}

pub fn run(sys: &dyn System, cmd: &Cmd) -> Result<String, String> {
    match cmd {
        Cmd::Help => Ok(USAGE.to_string()),
        Cmd::Status { json } => Ok(status(sys, *json)),
        Cmd::Verify { json } => verify(sys, *json),
        Cmd::Orphans { json } => {
            let list = orphans(sys);
            if *json {
                let rows: Vec<String> = list
                    .iter()
                    .map(|p| format!("\"{}\"", json_escape(p)))
                    .collect();
                return Ok(format!("{{\"orphans\":[{}]}}\n", rows.join(",")));
            }
            Ok(if list.is_empty() {
                "no orphan packages\n".to_string()
            } else {
                format!("{}\n", list.join("\n"))
            })
        }
        Cmd::Trim => {
            need_root(sys, "trim")?;
            visible(sys, "fstrim", &["-av"], "trim")?;
            Ok("done: trim finished\n".into())
        }
        Cmd::Scrub(Job::Status) => {
            need_btrfs(sys)?;
            let out = sys
                .run("btrfs", &["scrub", "status", "/"])
                .ok_or("btrfs-progs is not installed")?;
            Ok(out.stdout)
        }
        Cmd::Scrub(Job::Start) => {
            need_root(sys, "scrub")?;
            need_btrfs(sys)?;
            visible(sys, "btrfs", &["scrub", "start", "/"], "scrub")?;
            Ok("scrub started in the background: samurai maintain scrub status\n".into())
        }
        Cmd::Balance(Job::Status) => {
            need_btrfs(sys)?;
            let out = sys
                .run("btrfs", &["balance", "status", "/"])
                .ok_or("btrfs-progs is not installed")?;
            Ok(out.stdout)
        }
        Cmd::Balance(Job::Start) => {
            need_root(sys, "balance")?;
            need_btrfs(sys)?;
            // only chunks that are at most 10% (data) / 5% (metadata) full: cheap and safe
            visible(
                sys,
                "btrfs",
                &["balance", "start", "--bg", "-dusage=10", "-musage=5", "/"],
                "balance",
            )?;
            Ok("balance started in the background: samurai maintain balance status\n".into())
        }
        Cmd::Journal { size } => {
            need_root(sys, "journal")?;
            let arg = format!("--vacuum-size={size}");
            visible(sys, "journalctl", &[&arg], "journal")?;
            Ok(format!("done: journal kept to at most {size}\n"))
        }
        Cmd::Initramfs => {
            need_root(sys, "initramfs")?;
            visible(sys, "mkinitcpio", &["-P"], "initramfs")?;
            Ok("done: rebuilt the initramfs for all kernels\n".into())
        }
        Cmd::Microcode => {
            need_root(sys, "microcode")?;
            let package = microcode_package(&sys.read("/proc/cpuinfo").unwrap_or_default())
                .ok_or("this CPU is neither Intel nor AMD: no microcode package applies")?;
            visible(
                sys,
                "pacman",
                &["-S", "--needed", "--noconfirm", package],
                "microcode",
            )?;
            // the boot entries must name the new initrd
            visible(sys, "samurai", &["boot", "sync"], "microcode")?;
            Ok(format!(
                "done: {package} installed and the boot entries updated\n"
            ))
        }
        Cmd::Bootloader => {
            need_root(sys, "bootloader")?;
            visible(sys, "samurai", &["boot", "sync"], "bootloader")?;
            Ok("done: boot entries are in step with the installed kernels\n".into())
        }
    }
}

/// Entry point for the `samurai` binary: exit code 0 ok, 1 failed, 2 usage.
pub fn main(args: &[String]) -> i32 {
    use crate::health::system::RealSystem;
    let cmd = match parse_args(args) {
        Ok(c) => c,
        Err(e) => {
            eprintln!("samurai maintain: {e}\n");
            eprint!("{USAGE}");
            return 2;
        }
    };
    match run(&RealSystem, &cmd) {
        Ok(text) => {
            print!("{text}");
            0
        }
        Err(e) => {
            eprintln!("samurai maintain: {e}");
            1
        }
    }
}

#[cfg(test)]
mod tests;
