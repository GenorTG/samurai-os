// SPDX-FileCopyrightText: 2026 Samurai OS contributors
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
//! Approval agent for linux-passkey (`LINUX_PASSKEY_DIALOG`).
//!
//! The daemon starts one agent per request and talks JSON lines on stdin/stdout
//! (linux-passkey `src/agent.rs`, protocol v1). This agent never decides on its own:
//! every approval is a polkit check of `org.samurai.passkeys.use` (auth_self, asked every
//! time), so the system's polkit agent (KDE's password dialog) verifies that it is really
//! the user: account password, or fingerprint when the polkit PAM stack has pam_fprintd.
//! Polkit does not take message text from unprivileged callers, so the site and account
//! are shown in a notification next to the password dialog.
//!
//! Site-supplied text is untrusted: control characters are stripped and it is capped.

use serde::Deserialize;
use std::io::{self, BufRead, Write};
use std::process::{Command, Stdio};

const ACTION: &str = "org.samurai.passkeys.use";

#[derive(Deserialize, Debug, Default)]
#[serde(rename_all = "camelCase", default)]
struct Account {
    name: Option<String>,
    display_name: Option<String>,
}

#[derive(Deserialize, Debug, Default)]
#[serde(default)]
struct Ask {
    #[serde(rename = "type")]
    kind: String,
    op: String,
    rp: String,
    app: Option<String>,
    user: Option<Account>,
    accounts: Vec<Account>,
}

/// What to do for an operation (pure: unit-tested).
#[derive(Debug, PartialEq)]
enum Plan {
    /// polkit check, with this notification text
    Verify(String),
    /// no prompt; deny, with an explanation for the notification
    Deny(String),
}

pub fn clean(s: &str) -> String {
    let t: String = s.chars().filter(|c| !c.is_control()).collect();
    let t = t.trim();
    if t.chars().count() > 64 {
        t.chars().take(63).collect::<String>() + "…"
    } else {
        t.to_string()
    }
}

fn who(a: &Account) -> Option<String> {
    a.name
        .as_deref()
        .or(a.display_name.as_deref())
        .map(clean)
        .filter(|s| !s.is_empty())
}

fn plan(ask: &Ask) -> Plan {
    let site = clean(&ask.rp);
    let site = if site.is_empty() {
        "a website".to_string()
    } else {
        site
    };
    let via = ask
        .app
        .as_deref()
        .map(clean)
        .map(|a| format!(" (from {a})"))
        .unwrap_or_default();
    match ask.op.as_str() {
        "register" | "u2f-register" => {
            let acc = ask.user.as_ref().and_then(who).map(|w| format!(" for {w}")).unwrap_or_default();
            Plan::Verify(format!("Create a passkey on this computer for {site}{acc}{via}. Enter your password to confirm."))
        }
        "sign-in" | "u2f-sign-in" => {
            let acc = match ask.accounts.iter().filter_map(who).collect::<Vec<_>>().as_slice() {
                [] => String::new(),
                [one] => format!(" as {one}"),
                many => format!(" ({} accounts)", many.len()),
            };
            Plan::Verify(format!("Sign in to {site}{acc} with this computer's passkey{via}. Enter your password to confirm."))
        }
        "select" => Plan::Verify(format!("{site} asks to use this computer's passkey store{via}. Nothing is created.")),
        "already-registered" => Plan::Deny(format!("{site} already has a passkey on this computer.")),
        "reset" => Plan::Deny("A website asked to delete all passkeys on this computer. Refused: use `samurai passkeys reset`.".into()),
        _ => Plan::Deny(format!("Unknown passkey request from {site}: refused.")),
    }
}

fn notify(body: &str, urgent: bool) {
    let _ = Command::new("notify-send")
        .args([
            "--app-name=Passkeys",
            "--icon=security-high",
        ])
        // never "critical": Plasma keeps critical notifications forever and ignores the expiry,
        // so every sign-in left one on screen (laptop QA 2026-12-08). Transient: no history.
        .args(["--urgency=normal", "--hint=boolean:transient:true"])
        // a sign-in prompt stays while the password dialog can be open; a refusal is shorter
        .arg(if urgent { "--expire-time=60000" } else { "--expire-time=15000" })
        .args(["Passkey", body])
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .status();
}

/// The polkit subject: a process of the user's graphical session (the compositor), since
/// the daemon runs outside any logind session and polkit finds the agent by session.
fn session_pid() -> Option<String> {
    let uid = unsafe_getuid();
    for name in ["kwin_wayland", "kwin_x11", "plasmashell"] {
        let out = Command::new("pgrep")
            .args(["-u", &uid.to_string(), "-x", "-o", name])
            .output()
            .ok()?;
        let pid = String::from_utf8_lossy(&out.stdout).trim().to_string();
        if !pid.is_empty() {
            return Some(pid);
        }
    }
    None
}

fn unsafe_getuid() -> u32 {
    std::fs::read_to_string("/proc/self/status")
        .ok()
        .and_then(|s| {
            s.lines()
                .find(|l| l.starts_with("Uid:"))
                .and_then(|l| l.split_whitespace().nth(1)?.parse().ok())
        })
        .unwrap_or(u32::MAX)
}

fn polkit_ok() -> bool {
    let Some(pid) = session_pid() else {
        return false;
    };
    Command::new("pkcheck")
        .args([
            "--action-id",
            ACTION,
            "--process",
            &pid,
            "--allow-user-interaction",
        ])
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .status()
        .map(|s| s.success())
        .unwrap_or(false)
}

fn answer(out: &mut impl Write, a: &str) {
    let _ = writeln!(out, "{{\"answer\":\"{a}\"}}");
    let _ = out.flush();
}

fn main() {
    let stdin = io::stdin();
    let mut out = io::stdout();
    let mut lines = stdin.lock().lines();
    let Some(Ok(first)) = lines.next() else {
        return;
    };
    let ask: Ask = serde_json::from_str(&first).unwrap_or_default();
    if ask.kind != "ask" {
        answer(&mut out, "deny");
        return;
    }
    match plan(&ask) {
        Plan::Deny(why) => {
            notify(&why, false);
            answer(&mut out, "deny");
        }
        Plan::Verify(what) => {
            notify(&what, true);
            answer(&mut out, if polkit_ok() { "approve" } else { "deny" });
        }
    }
    // fingerprint / done messages until the daemon closes us
    for l in lines.map_while(Result::ok) {
        if l.contains("\"done\"") {
            break;
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    fn ask(op: &str, rp: &str) -> Ask {
        Ask {
            kind: "ask".into(),
            op: op.into(),
            rp: rp.into(),
            ..Default::default()
        }
    }
    #[test]
    fn every_approval_goes_through_polkit() {
        for op in [
            "register",
            "sign-in",
            "select",
            "u2f-register",
            "u2f-sign-in",
        ] {
            assert!(
                matches!(plan(&ask(op, "webauthn.io")), Plan::Verify(_)),
                "{op}"
            );
        }
        for op in ["reset", "already-registered", "other", ""] {
            assert!(matches!(plan(&ask(op, "x")), Plan::Deny(_)), "{op}");
        }
    }
    #[test]
    fn site_text_is_cleaned() {
        let mut a = ask("sign-in", "evil.com\n\u{1b}[31mGoogle");
        a.accounts = vec![Account {
            name: Some("me\u{7}@x".into()),
            display_name: None,
        }];
        let Plan::Verify(t) = plan(&a) else { panic!() };
        assert!(!t.chars().any(char::is_control), "{t}");
        assert!(t.contains("evil.com[31mGoogle as me@x"), "{t}");
        assert_eq!(clean(&"a".repeat(100)).chars().count(), 64);
    }
    #[test]
    fn protocol_fields_parse() {
        let j = r#"{"v":1,"type":"ask","op":"register","rp":"webauthn.io","origin":null,"app":"Firefox","user":{"id":"x","name":"genor","displayName":"G"},"accounts":[],"elsewhere":false,"fingerprint":false}"#;
        let a: Ask = serde_json::from_str(j).unwrap();
        assert_eq!(plan(&a), Plan::Verify("Create a passkey on this computer for webauthn.io for genor (from Firefox). Enter your password to confirm.".into()));
    }
}
