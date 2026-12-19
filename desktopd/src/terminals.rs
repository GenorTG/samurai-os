// SPDX-FileCopyrightText: 2026 Samurai OS contributors
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
//! Persistent console tabs.
//!
//! The desktop writes the tab list (`~/.local/state/samurai/console/tabs.json`: id, label,
//! command, kind, order) whenever it changes. This module keeps, per tab:
//!
//! * the working directory (tmux `pane_current_path`, which follows `cd` without any shell
//!   hook; for ssh tabs the remote cwd arrives through OSC 7 if the remote shell sends it);
//! * a scrollback snapshot (`<id>.scrollback`, plain text, secrets scrubbed), taken every
//!   five minutes and when the session ends (logout, shutdown);
//! * the tab's own shell history (`fish_history=samurai_<id>` / `HISTFILE`), scrubbed of
//!   lines that look like secrets.
//!
//! Nothing is ever re-run: a restored tab prints the scrollback read-only above a fresh
//! prompt in the saved directory; an ssh tab waits for Enter before reconnecting.

use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;
use std::path::{Path, PathBuf};
use std::process::Command;

#[derive(Serialize, Deserialize, Default, Clone, Debug, PartialEq)]
pub struct TabState {
    pub cwd: String,
    /// ms since epoch of the last scrollback snapshot
    pub saved: u64,
    /// ssh tabs: the remote host and directory, from the remote shell's OSC 7
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub remote: Option<RemoteCwd>,
}

#[derive(Serialize, Deserialize, Default, Clone, Debug, PartialEq)]
pub struct RemoteCwd {
    pub host: String,
    pub path: String,
}

pub fn dir(home: &str) -> PathBuf {
    Path::new(home).join(".local/state/samurai/console")
}

/// A line that carries a credential: never stored in scrollback or history.
pub fn secret(line: &str) -> bool {
    let l = line.to_lowercase();
    const KEYS: &[&str] = &["password", "passwd", "secret", "token", "api_key", "apikey", "authorization:", "bearer "];
    if KEYS.iter().any(|k| {
        l.find(k).is_some_and(|i| {
            let rest = l[i + k.len()..].trim_start();
            rest.starts_with('=') || rest.starts_with(':') || k.ends_with(' ') || k.ends_with(':')
        })
    }) {
        return true;
    }
    // well-known token shapes
    const PREFIXES: &[&str] = &["ghp_", "gho_", "github_pat_", "sk-", "xoxb-", "xoxp-", "akia", "glpat-"];
    line.split(|c: char| !(c.is_ascii_alphanumeric() || c == '_' || c == '-'))
        .any(|w| {
            let w = w.to_lowercase();
            PREFIXES.iter().any(|p| w.starts_with(p) && w.len() >= p.len() + 12)
        })
        || l.contains("-----begin") && l.contains("private key")
}

pub fn scrub(text: &str) -> String {
    // our own restore banners and prompts: a restore of a restore must not stack them
    const OURS: &[&str] = &["-- restored: earlier output above", "Enter: start it again", "Enter: run it again"];
    text.lines()
        .filter(|l| !OURS.iter().any(|o| l.trim_start().starts_with(o)))
        .map(|l| if secret(l) { "[line hidden: looked like a secret]" } else { l })
        .collect::<Vec<_>>()
        .join("\n")
}

/// fish history is YAML-ish: "- cmd: <line>" followed by "  when: <ts>" (and paths).
/// Entries whose command looks like a secret are dropped. A command typed with a leading
/// space is never saved by fish in the first place.
pub fn scrub_fish_history(text: &str) -> Option<String> {
    let mut out = String::with_capacity(text.len());
    let mut skip = false;
    let mut changed = false;
    for line in text.lines() {
        if let Some(cmd) = line.strip_prefix("- cmd: ") {
            skip = secret(cmd);
            changed |= skip;
        }
        if !skip {
            out.push_str(line);
            out.push('\n');
        }
    }
    changed.then_some(out)
}

pub fn scrub_plain_history(text: &str) -> Option<String> {
    let kept: Vec<&str> = text.lines().filter(|l| !secret(l)).collect();
    (kept.len() != text.lines().count()).then(|| kept.join("\n") + "\n")
}

fn tmux() -> Command {
    let mut c = Command::new("tmux");
    c.args(["-L", "samurai-desktop"]);
    c
}

/// What tmux knows about a tab's pane.
#[derive(Debug, Clone, PartialEq, Default)]
pub struct Pane {
    /// the local directory (`pane_current_path`, follows `cd` without any hook)
    pub cwd: String,
    /// the directory the program in the pane last announced with OSC 7 (`pane_path`)
    pub osc7: String,
    /// the program tmux names for the pane (`pane_current_command`; for an ssh tab that is
    /// the login shell, not ssh)
    pub command: String,
}

/// session id -> pane, for every pane on the desktop's tmux server
pub fn panes() -> BTreeMap<String, Pane> {
    let mut out = BTreeMap::new();
    let Ok(o) = tmux()
        .args(["list-panes", "-a", "-F", "#{session_name}\t#{pane_current_path}\t#{pane_path}\t#{pane_current_command}"])
        .output()
    else {
        return out;
    };
    for l in String::from_utf8_lossy(&o.stdout).lines() {
        let f: Vec<&str> = l.splitn(4, '\t').collect();
        if f.len() < 2 {
            continue;
        }
        if let Some(id) = f[0].strip_prefix("samurai-").filter(|i| *i != "keeper") {
            out.entry(id.to_string()).or_insert_with(|| Pane {
                cwd: f[1].to_string(),
                osc7: f.get(2).unwrap_or(&"").to_string(),
                command: f.get(3).unwrap_or(&"").to_string(),
            });
        }
    }
    out
}

fn unpercent(s: &str) -> String {
    let b = s.as_bytes();
    let mut out = Vec::with_capacity(b.len());
    let mut i = 0;
    while i < b.len() {
        if b[i] == b'%' && i + 2 < b.len() {
            if let Ok(v) = u8::from_str_radix(&s[i + 1..i + 3], 16) {
                out.push(v);
                i += 3;
                continue;
            }
        }
        out.push(b[i]);
        i += 1;
    }
    String::from_utf8_lossy(&out).into_owned()
}

/// The remote directory of an ssh tab: the OSC 7 URL the remote shell sent
/// (`file://<host>/<path>`), when it names another host. `pane_current_command` cannot tell
/// (ssh shares the login shell's process group, tmux reports the shell), and after ssh ends
/// the last remote folder is exactly what a reconnect wants. Remote text is untrusted: only
/// an absolute path without control characters is taken.
pub fn remote_cwd(p: &Pane, local_host: &str) -> Option<(String, String)> {
    let short = |h: &str| h.split('.').next().unwrap_or("").to_ascii_lowercase();
    let rest = p.osc7.strip_prefix("file://")?;
    let (host, path) = rest.split_at(rest.find('/')?);
    let path = unpercent(path);
    if host.is_empty() || short(host) == short(local_host) || host == "localhost" || path.chars().any(char::is_control) || path.len() > 4096 {
        return None;
    }
    Some((host.to_string(), path))
}

fn local_host() -> String {
    std::fs::read_to_string("/proc/sys/kernel/hostname").map(|h| h.trim().to_string()).unwrap_or_default()
}

/// The command line of the `ssh` running under `pid` (typed by hand in a shell tab).
fn ssh_under(pid: u32, depth: u8) -> Option<String> {
    let children = std::fs::read_to_string(format!("/proc/{pid}/task/{pid}/children")).ok()?;
    for child in children.split_whitespace().filter_map(|c| c.parse::<u32>().ok()) {
        if std::fs::read_to_string(format!("/proc/{child}/comm")).is_ok_and(|c| c.trim() == "ssh") {
            let raw = std::fs::read(format!("/proc/{child}/cmdline")).ok()?;
            let args: Vec<_> = raw.split(|b| *b == 0).filter(|a| !a.is_empty()).map(String::from_utf8_lossy).collect();
            return Some(args.join(" "));
        }
        if depth > 0 {
            if let Some(found) = ssh_under(child, depth - 1) {
                return Some(found);
            }
        }
    }
    None
}

/// Remember (or forget) the hand-typed ssh login of a live tab, for the restore after a reboot.
fn keep_ssh(d: &Path, id: &str) {
    let pid = tmux()
        .args(["display-message", "-p", "-t", &format!("samurai-{id}"), "#{pane_pid}"])
        .output()
        .ok()
        .and_then(|o| String::from_utf8_lossy(&o.stdout).trim().parse::<u32>().ok());
    let path = d.join(format!("{id}.ssh"));
    match pid.and_then(|p| ssh_under(p, 3)) {
        Some(cmd) => write_atomic(&path, &scrub(&cmd)),
        None => {
            let _ = std::fs::remove_file(path);
        }
    }
}

pub fn capture(id: &str) -> Option<String> {
    let o = tmux().args(["capture-pane", "-p", "-J", "-S", "-3000", "-t", &format!("samurai-{id}")]).output().ok()?;
    o.status.success().then(|| String::from_utf8_lossy(&o.stdout).trim_end().to_string())
}

#[derive(Deserialize)]
struct Tab {
    id: String,
}
#[derive(Deserialize)]
struct Tabs {
    tabs: Vec<Tab>,
}

pub fn tab_ids(home: &str) -> Vec<String> {
    std::fs::read_to_string(dir(home).join("tabs.json"))
        .ok()
        .and_then(|t| serde_json::from_str::<Tabs>(&t).ok())
        .map(|t| t.tabs.into_iter().map(|t| t.id).filter(|i| i.chars().all(|c| c.is_ascii_alphanumeric())).collect())
        .unwrap_or_default()
}

fn write_atomic(path: &Path, text: &str) {
    let tmp = path.with_extension("tmp");
    if std::fs::write(&tmp, text).is_ok() {
        let _ = std::fs::rename(&tmp, path);
    }
}

/// Refresh the cwd of every tab; with `snapshot`, also save scrollback and scrub histories.
pub fn update(home: &str, snapshot: bool, now: u64) {
    let d = dir(home);
    if std::fs::create_dir_all(&d).is_err() {
        return;
    }
    let ids = tab_ids(home);
    let state_path = d.join("terminals.json");
    let mut state: BTreeMap<String, TabState> = std::fs::read_to_string(&state_path)
        .ok()
        .and_then(|t| serde_json::from_str(&t).ok())
        .unwrap_or_default();
    state.retain(|k, _| ids.contains(k));
    let paths = panes();
    let host = local_host();
    for id in &ids {
        let e = state.entry(id.clone()).or_default();
        if let Some(p) = paths.get(id) {
            e.cwd = p.cwd.clone();
            // console.sh reads these plain files when it recreates (or reconnects) the tab
            write_atomic(&d.join(format!("{id}.cwd")), &p.cwd);
            if let Some((h, path)) = remote_cwd(p, &host) {
                write_atomic(&d.join(format!("{id}.rcwd")), &path);
                e.remote = Some(RemoteCwd { host: h, path });
            }
        }
        if paths.contains_key(id) {
            keep_ssh(&d, id);
        }
        if snapshot && paths.contains_key(id) {
            if let Some(text) = capture(id) {
                write_atomic(&d.join(format!("{id}.scrollback")), &scrub(&text));
                e.saved = now;
            }
        }
    }
    if let Ok(j) = serde_json::to_string_pretty(&state) {
        write_atomic(&state_path, &j);
    }
    // closed tabs leave nothing behind
    if let Ok(rd) = std::fs::read_dir(&d) {
        for e in rd.flatten() {
            let n = e.file_name().to_string_lossy().to_string();
            if let Some(id) = n.strip_suffix(".scrollback").or_else(|| n.strip_suffix(".cwd")).or_else(|| n.strip_suffix(".rcwd")).or_else(|| n.strip_suffix(".sh")).or_else(|| n.strip_suffix(".ssh")) {
                if !ids.iter().any(|i| i == id) {
                    let _ = std::fs::remove_file(e.path());
                }
            }
        }
    }
    if snapshot {
        scrub_histories(home, &ids);
    }
}

fn scrub_histories(home: &str, ids: &[String]) {
    for id in ids {
        let fish = Path::new(home).join(format!(".local/share/fish/samurai_{id}_history"));
        if let Some(new) = std::fs::read_to_string(&fish).ok().and_then(|t| scrub_fish_history(&t)) {
            write_atomic(&fish, &new);
        }
        for f in [format!("{id}.bash_history"), format!("{id}.zsh_history")] {
            let p = dir(home).join(f);
            if let Some(new) = std::fs::read_to_string(&p).ok().and_then(|t| scrub_plain_history(&t)) {
                write_atomic(&p, &new);
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn remote_cwd_only_from_ssh_and_other_hosts() {
        let p = |c: &str, o: &str| Pane { cwd: "/home/me".into(), osc7: o.into(), command: c.into() };
        assert_eq!(remote_cwd(&p("ssh", "file://srv/var/log/my%20dir"), "box"), Some(("srv".into(), "/var/log/my dir".into())));
        // tmux names the login shell while ssh runs in it
        assert_eq!(remote_cwd(&p("fish", "file://srv/var"), "box"), Some(("srv".into(), "/var".into())));
        assert_eq!(remote_cwd(&p("ssh", "file://box/home/me"), "box"), None);
        assert_eq!(remote_cwd(&p("fish", "file://Box.lan/home/me"), "box"), None);
        assert_eq!(remote_cwd(&p("ssh", "file://srv/a%0Ab"), "box"), None);
        assert_eq!(remote_cwd(&p("ssh", ""), "box"), None);
        assert_eq!(remote_cwd(&p("ssh", "file://srv/x%2"), "box"), Some(("srv".into(), "/x%2".into())));
    }

    #[test]
    fn secrets_are_recognised() {
        for s in ["export API_KEY=abc", "mysql -u root --password=hunter2", "curl -H 'Authorization: Bearer x'",
                  "git push https://ghp_0123456789abcdefABCD@github.com", "TOKEN: abc"] {
            assert!(secret(s), "{s}");
        }
        for s in ["ls -la", "cargo build --release", "echo the token bucket", "passwd"] {
            assert!(!secret(s), "{s}");
        }
    }
    #[test]
    fn fish_history_entries_are_dropped_whole() {
        let h = "- cmd: ls\n  when: 1\n- cmd: export TOKEN=abc\n  when: 2\n- cmd: pwd\n  when: 3\n";
        assert_eq!(scrub_fish_history(h).unwrap(), "- cmd: ls\n  when: 1\n- cmd: pwd\n  when: 3\n");
        assert!(scrub_fish_history("- cmd: ls\n  when: 1\n").is_none());
    }
    #[test]
    fn scrollback_hides_lines() {
        assert_eq!(scrub("a\npassword=x\nb"), "a\n[line hidden: looked like a secret]\nb");
    }
}
