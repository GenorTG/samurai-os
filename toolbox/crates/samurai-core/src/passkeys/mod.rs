//! `samurai passkeys`: website passkeys ("Windows Hello" style) on this machine.
//!
//! What exists (docs/PASSKEYS.md): Linux has no platform authenticator API that Firefox and
//! Chromium call today, so the built-in authenticator is a virtual FIDO2 security key
//! (linux-passkey on /dev/uhid, keys created and used inside the TPM 2.0) whose every
//! registration and sign-in is confirmed with the account password through polkit
//! (samurai-passkeys). Security keys (YubiKey, ...) work for the logged-in user through
//! systemd's FIDO udev rules; phones through Chromium's hybrid QR + Bluetooth flow.

use crate::health::{json_escape, system::System};

#[cfg(test)]
mod tests;

pub const USAGE: &str = "usage: samurai passkeys <command>

  status [--json]            what this machine can use for passkeys (TPM, keys, phone, ...)
  setup [--user U] [--yes]   passkeys in the TPM for your account (installs samurai-passkeys)
  off [--user U] [--yes]     stop them (the stored passkeys are kept)
  reset [--user U] [--yes]   delete every passkey stored in the TPM store for that account

setup, off and reset take --dry-run (show the commands, change nothing) and need root
(sudo samurai passkeys setup: the account is the one sudo was run from).
Every registration and sign-in then asks for your account password in a KDE dialog.
";

pub const PACKAGE: &str = "samurai-passkeys";
pub const DAEMON: &str = "/usr/lib/samurai/passkeys/linux-passkey";
/// HID name of our own virtual key (the TPM passkey): reported as `active`, never as a security key.
/// Exact `HID_NAME` from the laptop's /sys/class/hidraw/*/device/uevent (2026-12-07).
pub const VIRTUAL_KEY_HID_NAME: &str = "linux-passkey FIDO2";
pub const STORE: &str = "/var/lib/samurai-passkeys";

#[derive(Debug, Clone, PartialEq)]
pub enum Cmd {
    Help,
    Status { json: bool },
    Setup(Opts),
    Off(Opts),
    Reset(Opts),
}

#[derive(Debug, Clone, PartialEq, Default)]
pub struct Opts {
    pub user: Option<String>,
    pub yes: bool,
    pub dry_run: bool,
}

pub fn parse_args(args: &[String]) -> Result<Cmd, String> {
    let mut it = args.iter().map(String::as_str);
    let verb = it.next();
    let rest: Vec<&str> = it.collect();
    let opts = |rest: &[&str]| -> Result<Opts, String> {
        let mut o = Opts::default();
        let mut i = 0;
        while i < rest.len() {
            match rest[i] {
                "--yes" | "-y" => o.yes = true,
                "--dry-run" => o.dry_run = true,
                "--user" => {
                    i += 1;
                    let u = rest.get(i).ok_or("--user needs a name")?;
                    if u.is_empty()
                        || !u
                            .chars()
                            .all(|c| c.is_ascii_alphanumeric() || "._-".contains(c))
                    {
                        return Err(format!("not a user name: {u}"));
                    }
                    o.user = Some((*u).to_string());
                }
                other => return Err(format!("unknown argument: {other}")),
            }
            i += 1;
        }
        Ok(o)
    };
    match verb {
        None | Some("help" | "--help" | "-h") => Ok(Cmd::Help),
        Some("status") => match rest.as_slice() {
            [] => Ok(Cmd::Status { json: false }),
            ["--json"] => Ok(Cmd::Status { json: true }),
            _ => Err("status takes only --json".into()),
        },
        Some("setup") => Ok(Cmd::Setup(opts(&rest)?)),
        Some("off") => Ok(Cmd::Off(opts(&rest)?)),
        Some("reset") => Ok(Cmd::Reset(opts(&rest)?)),
        Some(other) => Err(format!("unknown command: {other}")),
    }
}

/// Everything `status` reports.
#[derive(Debug, Clone, PartialEq, Default)]
pub struct Report {
    /// a TPM 2.0 with the kernel resource manager
    pub tpm2: bool,
    pub installed: bool,
    pub user: String,
    /// samurai-passkeys@<user> is running
    pub active: bool,
    /// Plugged-in FIDO devices (hidraw with ID_SECURITY_TOKEN), without our TPM virtual key
    pub security_keys: Vec<String>,
    pub bluetooth: bool,
    pub fingerprint_reader: bool,
    pub fprintd: bool,
    pub pam_u2f: bool,
    pub password_managers: Vec<String>,
}

fn first_line(s: &str) -> String {
    s.lines().next().unwrap_or("").trim().to_string()
}

pub fn probe(sys: &dyn System, user: &str) -> Report {
    let tpm2 = sys.exists("/dev/tpmrm0")
        && sys
            .read("/sys/class/tpm/tpm0/tpm_version_major")
            .map(|v| first_line(&v))
            == Some("2".into());
    let active = sys
        .run(
            "systemctl",
            &["is-active", &format!("samurai-passkeys@{user}.service")],
        )
        .is_some_and(|o| o.stdout.trim() == "active");
    let mut security_keys = Vec::new();
    for h in sys.list_dir("/sys/class/hidraw") {
        let props = sys
            .run(
                "udevadm",
                &["info", "--query=property", &format!("/dev/{h}")],
            )
            .map(|o| o.stdout)
            .unwrap_or_default();
        if props.lines().any(|l| l == "ID_SECURITY_TOKEN=1") {
            let name = sys
                .read(&format!("/sys/class/hidraw/{h}/device/uevent"))
                .and_then(|u| {
                    u.lines()
                        .find_map(|l| l.strip_prefix("HID_NAME=").map(str::to_string))
                })
                .unwrap_or_else(|| h.clone());
            if name != VIRTUAL_KEY_HID_NAME {
                security_keys.push(name);
            }
        }
    }
    let fingerprint_reader = sys.run("lsusb", &[]).is_some_and(|o| {
        o.stdout.lines().any(|l| {
            let l = l.to_lowercase();
            l.contains("fingerprint")
                || l.contains("goodix")
                || l.contains("synaptics fp")
                || l.contains("validity")
                || l.contains("elan micro") && l.contains("fp")
                || l.contains("fpc ")
        })
    });
    let password_managers = [
        ("keepassxc", "KeePassXC"),
        ("bitwarden", "Bitwarden"),
        ("bitwarden-desktop", "Bitwarden"),
    ]
    .iter()
    .filter(|(bin, _)| sys.exists(&format!("/usr/bin/{bin}")))
    .map(|(_, n)| (*n).to_string())
    .fold(Vec::new(), |mut v, n| {
        if !v.contains(&n) {
            v.push(n);
        }
        v
    });
    Report {
        tpm2,
        installed: sys.exists(DAEMON),
        user: user.to_string(),
        active,
        security_keys,
        bluetooth: !sys.list_dir("/sys/class/bluetooth").is_empty(),
        fingerprint_reader,
        fprintd: sys.exists("/usr/bin/fprintd-verify"),
        pam_u2f: sys.exists("/usr/lib/security/pam_u2f.so"),
        password_managers,
    }
}

fn yn(b: bool) -> &'static str {
    if b {
        "yes"
    } else {
        "no"
    }
}

pub fn render(r: &Report) -> String {
    let mut s = String::new();
    let built_in = match (r.tpm2, r.installed, r.active) {
        (false, _, _) => {
            "not possible: no TPM 2.0 (a security key, your phone or a password manager still work)"
                .to_string()
        }
        (true, _, true) => format!("on for {} (TPM 2.0, confirmed with your password)", r.user),
        (true, true, false) => format!("off for {}: sudo samurai passkeys setup", r.user),
        (true, false, false) => "available, not set up: sudo samurai passkeys setup".to_string(),
    };
    s.push_str(&format!("Passkeys on this computer (TPM)   {built_in}\n"));
    let own = &r.security_keys;
    s.push_str(&format!(
        "Security keys (YubiKey, ...)       {}\n",
        if own.is_empty() {
            "none plugged in (they work as soon as they are: no setup needed)".to_string()
        } else {
            own.iter()
                .map(|k| k.as_str())
                .collect::<Vec<_>>()
                .join(", ")
        }
    ));
    s.push_str(&format!(
        "Phone as a passkey (QR + Bluetooth) {}\n",
        if r.bluetooth {
            "Chromium: yes (Bluetooth on this machine). Firefox: QR only where it offers it"
        } else {
            "no Bluetooth adapter"
        }
    ));
    s.push_str(&format!(
        "Fingerprint                        {}\n",
        match (r.fingerprint_reader, r.fprintd) {
            (false, _) => "no reader found",
            (true, false) => "reader found; install fprintd to use it",
            (true, true) =>
                "reader + fprintd (used by the password dialog when PAM has pam_fprintd)",
        }
    ));
    s.push_str(&format!(
        "Password managers                  {}\n",
        if r.password_managers.is_empty() {
            "none (KeePassXC or Bitwarden: samurai apps)".into()
        } else {
            r.password_managers.join(", ")
        }
    ));
    s.push_str(&format!(
        "Security key for login/sudo        pam-u2f installed: {}\n",
        yn(r.pam_u2f)
    ));
    s
}

pub fn render_json(r: &Report) -> String {
    let list = |v: &[String]| {
        v.iter()
            .map(|x| format!("\"{}\"", json_escape(x)))
            .collect::<Vec<_>>()
            .join(",")
    };
    format!(
        "{{\"tpm2\":{},\"installed\":{},\"user\":\"{}\",\"active\":{},\"security_keys\":[{}],\"bluetooth\":{},\"fingerprint_reader\":{},\"fprintd\":{},\"pam_u2f\":{},\"password_managers\":[{}]}}\n",
        r.tpm2, r.installed, json_escape(&r.user), r.active, list(&r.security_keys), r.bluetooth,
        r.fingerprint_reader, r.fprintd, r.pam_u2f, list(&r.password_managers)
    )
}

/// The commands a change runs, in order (shown first, run after confirmation).
pub fn plan(cmd: &Cmd, r: &Report) -> Result<Vec<Vec<String>>, String> {
    let v = |a: &[&str]| a.iter().map(|s| (*s).to_string()).collect::<Vec<String>>();
    let unit = format!("samurai-passkeys@{}.service", r.user);
    match cmd {
        Cmd::Setup(_) => {
            if !r.tpm2 {
                return Err("this computer has no TPM 2.0 (or it is turned off in the firmware): passkeys can live on a security key, your phone or in a password manager instead".into());
            }
            let mut p = Vec::new();
            if !r.installed {
                p.push(v(&["pacman", "-S", "--needed", "--noconfirm", PACKAGE]));
            }
            p.push(v(&["systemctl", "enable", "--now", &unit]));
            Ok(p)
        }
        Cmd::Off(_) => Ok(vec![v(&["systemctl", "disable", "--now", &unit])]),
        Cmd::Reset(_) => Ok(vec![
            v(&["systemctl", "stop", &unit]),
            v(&["rm", "-rf", "--", &format!("{STORE}/{}", r.user)]),
            v(&["systemctl", "try-restart", &unit]),
        ]),
        _ => Ok(vec![]),
    }
}

pub fn run_plan(sys: &dyn System, plan: &[Vec<String>]) -> Result<(), String> {
    for c in plan {
        let args: Vec<&str> = c[1..].iter().map(String::as_str).collect();
        let code = sys.run_visible(&c[0], &args).unwrap_or(127);
        if code != 0 {
            return Err(format!("{} failed (exit {code})", c.join(" ")));
        }
    }
    Ok(())
}
