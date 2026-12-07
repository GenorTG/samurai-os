//! `samurai browser`: which installed browser opens web links.
//!
//! The default is written where KDE (and every XDG app) looks: `[Default Applications]` in
//! `mimeapps.list` for http, https, text/html and application/xhtml+xml, plus KDE's
//! `kdeglobals [General] BrowserApplication`. For one account that is
//! `~/.config/mimeapps.list` + `~/.config/kdeglobals`; `--system` (new accounts, and
//! accounts that never chose) writes `/etc/xdg/kde-mimeapps.list`, which KDE reads before
//! `/etc/xdg/mimeapps.list` (that one belongs to samurai-wine). Without any of these the
//! desktop picked the first browser by file name: Chromium, before Firefox (2026-12-07).

use crate::health::system::System;

#[cfg(test)]
mod tests;

pub const USAGE: &str = "usage: samurai browser <command>

  list [--json]                      installed browsers (their desktop file and name)
  default [--json]                   the browser that opens links for you
  default <browser> [--system] [--user U]
                                     make it the default; <browser> is a desktop file
                                     (firefox.desktop), its name without .desktop, or a package
                                     --system: for new accounts and accounts that never chose
                                     (needs root); --user U: that account (needs root)
";

pub const MIMES: [&str; 4] = [
    "x-scheme-handler/http",
    "x-scheme-handler/https",
    "text/html",
    "application/xhtml+xml",
];
pub const APPS: &str = "/usr/share/applications";
pub const SYSTEM_LIST: &str = "/etc/xdg/kde-mimeapps.list";

#[derive(Debug, Clone, PartialEq)]
pub enum Cmd {
    Help,
    List {
        json: bool,
    },
    Get {
        json: bool,
    },
    Set {
        browser: String,
        system: bool,
        user: Option<String>,
    },
}

pub fn parse_args(args: &[String]) -> Result<Cmd, String> {
    let a: Vec<&str> = args.iter().map(String::as_str).collect();
    match a.as_slice() {
        [] | ["help" | "--help" | "-h"] => Ok(Cmd::Help),
        ["list"] => Ok(Cmd::List { json: false }),
        ["list", "--json"] => Ok(Cmd::List { json: true }),
        ["default"] => Ok(Cmd::Get { json: false }),
        ["default", "--json"] => Ok(Cmd::Get { json: true }),
        ["default", rest @ ..] => {
            let (mut browser, mut system, mut user) = (None, false, None);
            let mut i = 0;
            while i < rest.len() {
                match rest[i] {
                    "--system" => system = true,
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
                        user = Some((*u).to_string());
                    }
                    s if s.starts_with('-') => return Err(format!("unknown option: {s}")),
                    s if browser.is_none() => browser = Some(s.to_string()),
                    s => return Err(format!("one browser only (also got {s})")),
                }
                i += 1;
            }
            let browser = browser.ok_or("which browser? see: samurai browser list")?;
            if browser.contains('/') || browser.contains("..") {
                return Err(format!("not a browser name: {browser}"));
            }
            Ok(Cmd::Set {
                browser,
                system,
                user,
            })
        }
        [other, ..] => Err(format!("unknown command: {other}")),
    }
}

#[derive(Debug, Clone, PartialEq)]
pub struct Browser {
    pub desktop: String,
    pub name: String,
}

/// A desktop entry's value from its main section.
fn entry(text: &str, key: &str) -> Option<String> {
    let mut main = false;
    for l in text.lines() {
        let l = l.trim();
        if l.starts_with('[') {
            main = l == "[Desktop Entry]";
            continue;
        }
        if main {
            if let Some(v) = l.strip_prefix(key).and_then(|r| r.strip_prefix('=')) {
                return Some(v.trim().to_string());
            }
        }
    }
    None
}

pub fn is_browser(text: &str) -> bool {
    entry(text, "MimeType").is_some_and(|m| m.split(';').any(|t| t == "x-scheme-handler/https"))
        && entry(text, "NoDisplay").as_deref() != Some("true")
        && entry(text, "Hidden").as_deref() != Some("true")
}

pub fn list(sys: &dyn System) -> Vec<Browser> {
    let mut out: Vec<Browser> = sys
        .list_dir(APPS)
        .into_iter()
        .filter(|f| f.ends_with(".desktop"))
        .filter_map(|f| {
            let t = sys.read(&format!("{APPS}/{f}"))?;
            is_browser(&t).then(|| Browser {
                name: entry(&t, "Name").unwrap_or_else(|| f.clone()),
                desktop: f,
            })
        })
        .collect();
    out.sort_by(|a, b| a.desktop.cmp(&b.desktop));
    out
}

/// A browser by desktop file, by its name without `.desktop`, or by the package that ships it.
pub fn resolve(sys: &dyn System, wanted: &str) -> Result<Browser, String> {
    let all = list(sys);
    let by_file = |f: &str| all.iter().find(|b| b.desktop == f).cloned();
    if let Some(b) = by_file(wanted).or_else(|| by_file(&format!("{wanted}.desktop"))) {
        return Ok(b);
    }
    if let Some(o) = sys.run("pacman", &["-Qlq", wanted]).filter(|o| o.code == 0) {
        for p in o.stdout.lines() {
            if let Some(f) = p.strip_prefix(&format!("{APPS}/")) {
                if let Some(b) = by_file(f) {
                    return Ok(b);
                }
            }
        }
    }
    let names: Vec<&str> = all.iter().map(|b| b.desktop.as_str()).collect();
    Err(format!(
        "{wanted} is not an installed browser (installed: {})",
        if names.is_empty() {
            "none".to_string()
        } else {
            names.join(", ")
        }
    ))
}

/// Set `key=value` in `[section]` of an INI text, keeping everything else as it was.
pub fn ini_set(text: &str, section: &str, pairs: &[(&str, &str)]) -> String {
    let header = format!("[{section}]");
    let mut out: Vec<String> = Vec::new();
    let mut done = vec![false; pairs.len()];
    let mut in_sec = false;
    let mut seen_sec = false;
    let flush = |out: &mut Vec<String>, done: &mut Vec<bool>| {
        for (i, (k, v)) in pairs.iter().enumerate() {
            if !done[i] {
                // before trailing blank lines of the section
                let at = out
                    .iter()
                    .rposition(|l| !l.trim().is_empty())
                    .map_or(out.len(), |p| p + 1);
                out.insert(at, format!("{k}={v}"));
                done[i] = true;
            }
        }
    };
    for l in text.lines() {
        let t = l.trim();
        if t.starts_with('[') {
            if in_sec {
                flush(&mut out, &mut done);
            }
            in_sec = t == header;
            seen_sec |= in_sec;
            out.push(l.to_string());
            continue;
        }
        if in_sec {
            if let Some((k, _)) = t.split_once('=') {
                if let Some(i) = pairs.iter().position(|(pk, _)| *pk == k.trim()) {
                    if !done[i] {
                        out.push(format!("{}={}", pairs[i].0, pairs[i].1));
                        done[i] = true;
                    }
                    continue;
                }
            }
        }
        out.push(l.to_string());
    }
    if in_sec {
        flush(&mut out, &mut done);
    }
    if !seen_sec {
        if out.last().is_some_and(|l| !l.trim().is_empty()) {
            out.push(String::new());
        }
        out.push(header);
        flush(&mut out, &mut done);
    }
    out.join("\n") + "\n"
}

pub fn ini_get(text: &str, section: &str, key: &str) -> Option<String> {
    let header = format!("[{section}]");
    let mut in_sec = false;
    for l in text.lines() {
        let t = l.trim();
        if t.starts_with('[') {
            in_sec = t == header;
        } else if in_sec {
            if let Some((k, v)) = t.split_once('=') {
                if k.trim() == key {
                    return Some(
                        v.trim()
                            .trim_end_matches(';')
                            .split(';')
                            .next()
                            .unwrap_or("")
                            .to_string(),
                    );
                }
            }
        }
    }
    None
}

/// The default for an account: its own choice, else the system's (KDE's file first).
pub fn current(sys: &dyn System, home: &str) -> Option<(String, &'static str)> {
    let user = format!("{home}/.config/mimeapps.list");
    for (path, from) in [
        (user.as_str(), "your choice"),
        (SYSTEM_LIST, "system default"),
        ("/etc/xdg/mimeapps.list", "system default"),
    ] {
        if let Some(v) = sys
            .read(path)
            .and_then(|t| ini_get(&t, "Default Applications", "x-scheme-handler/https"))
        {
            if !v.is_empty() {
                return Some((v, from));
            }
        }
    }
    None
}

/// Files to write for a change: (path, new content).
pub fn writes(
    sys: &dyn System,
    b: &Browser,
    home: Option<&str>,
    system: bool,
) -> Vec<(String, String)> {
    let pairs: Vec<(&str, &str)> = MIMES.iter().map(|m| (*m, b.desktop.as_str())).collect();
    let mut w = Vec::new();
    if system {
        let old = sys.read(SYSTEM_LIST).unwrap_or_else(|| {
            "# Samurai OS: the default browser for new accounts (samurai browser default --system).\n".into()
        });
        w.push((
            SYSTEM_LIST.to_string(),
            ini_set(&old, "Default Applications", &pairs),
        ));
    }
    if let Some(h) = home {
        let p = format!("{h}/.config/mimeapps.list");
        w.push((
            p.clone(),
            ini_set(
                &sys.read(&p).unwrap_or_default(),
                "Default Applications",
                &pairs,
            ),
        ));
        let k = format!("{h}/.config/kdeglobals");
        w.push((
            k.clone(),
            ini_set(
                &sys.read(&k).unwrap_or_default(),
                "General",
                &[("BrowserApplication", &b.desktop)],
            ),
        ));
    }
    w
}

/// `name<TAB>home<TAB>uid<TAB>gid` from /etc/passwd.
pub fn account(sys: &dyn System, user: &str) -> Option<(String, u32, u32)> {
    sys.read("/etc/passwd")?.lines().find_map(|l| {
        let f: Vec<&str> = l.split(':').collect();
        (f.len() > 5 && f[0] == user)
            .then(|| Some((f[5].to_string(), f[2].parse().ok()?, f[3].parse().ok()?)))?
    })
}
