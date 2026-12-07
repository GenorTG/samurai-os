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

/// session id -> current path, for every pane on the desktop's tmux server
pub fn pane_paths() -> BTreeMap<String, String> {
    let mut out = BTreeMap::new();
    let Ok(o) = tmux().args(["list-panes", "-a", "-F", "#{session_name}\t#{pane_current_path}"]).output() else {
        return out;
    };
    for l in String::from_utf8_lossy(&o.stdout).lines() {
        if let Some((s, p)) = l.split_once('\t') {
            if let Some(id) = s.strip_prefix("samurai-").filter(|i| *i != "keeper") {
                out.entry(id.to_string()).or_insert_with(|| p.to_string());
            }
        }
    }
    out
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
    let paths = pane_paths();
    for id in &ids {
        let e = state.entry(id.clone()).or_default();
        if let Some(p) = paths.get(id) {
            e.cwd = p.clone();
            // console.sh reads this plain file when it recreates the tab
            write_atomic(&d.join(format!("{id}.cwd")), p);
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
            if let Some(id) = n.strip_suffix(".scrollback").or_else(|| n.strip_suffix(".cwd")).or_else(|| n.strip_suffix(".sh")) {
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
