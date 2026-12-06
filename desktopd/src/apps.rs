// SPDX-FileCopyrightText: 2026 Samurai OS contributors
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
//! The application index behind the Search widget.
//!
//! search.sh parsed every desktop file with awk on each keystroke: ~800 ms per query on
//! the laptop (230 entries). Here the index is built once, rebuilt only when an
//! applications directory changes, and written to `apps.json`; the widget filters it
//! in-process, so typing starts no process at all.

use serde::Serialize;
use std::collections::BTreeMap;
use std::path::{Path, PathBuf};
use std::time::SystemTime;

#[derive(Serialize, Clone, PartialEq, Debug)]
pub struct App {
    pub id: String,
    pub name: String,
    pub icon: String,
    pub comment: String,
    /// lower-case name, generic name, comment, keywords and Exec: what a query matches
    pub hay: String,
}

pub fn dirs() -> Vec<PathBuf> {
    let home = std::env::var("HOME").unwrap_or_default();
    let mut v: Vec<PathBuf> = vec![PathBuf::from(format!("{home}/.local/share/applications"))];
    let data = std::env::var("XDG_DATA_DIRS").unwrap_or_else(|_| "/usr/local/share:/usr/share".into());
    for d in data.split(':').filter(|d| !d.is_empty()) {
        v.push(Path::new(d).join("applications"));
    }
    v.push("/var/lib/flatpak/exports/share/applications".into());
    v.push(format!("{home}/.local/share/flatpak/exports/share/applications").into());
    v.dedup();
    v
}

/// Directory modification times: a desktop file added or removed changes its directory.
pub fn stamp(dirs: &[PathBuf]) -> Vec<Option<SystemTime>> {
    dirs.iter().map(|d| std::fs::metadata(d).and_then(|m| m.modified()).ok()).collect()
}

pub fn parse(id: &str, text: &str) -> Option<App> {
    let mut in_entry = false;
    let (mut name, mut generic, mut comment, mut keywords, mut exec, mut icon) =
        (None::<String>, None::<String>, None::<String>, String::new(), String::new(), String::new());
    let mut hidden = false;
    for line in text.lines() {
        if line.starts_with('[') {
            in_entry = line.trim() == "[Desktop Entry]";
            continue;
        }
        if !in_entry {
            continue;
        }
        let Some((k, v)) = line.split_once('=') else { continue };
        match k {
            "Name" if name.is_none() => name = Some(v.to_string()),
            "GenericName" if generic.is_none() => generic = Some(v.to_string()),
            "Comment" if comment.is_none() => comment = Some(v.to_string()),
            "Keywords" => keywords = v.to_string(),
            "Exec" => exec = v.to_string(),
            "Icon" => icon = v.to_string(),
            "NoDisplay" | "Hidden" if v == "true" => hidden = true,
            "Type" if v != "Application" => hidden = true,
            _ => {}
        }
    }
    let name = name?;
    if hidden || name.is_empty() || icon.is_empty() {
        return None;
    }
    let generic = generic.unwrap_or_default();
    let hay = format!("{name} {generic} {} {keywords} {exec}", comment.as_deref().unwrap_or("")).to_lowercase();
    let comment = comment.filter(|c| !c.is_empty()).unwrap_or(generic);
    Some(App { id: id.to_string(), name, icon, comment, hay })
}

/// Every launchable entry; the first directory that has an id wins (local over system).
pub fn scan(dirs: &[PathBuf]) -> Vec<App> {
    let mut by_id: BTreeMap<String, Option<App>> = BTreeMap::new();
    for d in dirs {
        let Ok(rd) = std::fs::read_dir(d) else { continue };
        for e in rd.flatten() {
            let p = e.path();
            let Some(id) = p.file_name().and_then(|n| n.to_str()).and_then(|n| n.strip_suffix(".desktop")) else { continue };
            if by_id.contains_key(id) {
                continue; // shadowed, even when the winner is hidden
            }
            let app = std::fs::read_to_string(&p).ok().and_then(|t| parse(id, &t));
            by_id.insert(id.to_string(), app);
        }
    }
    let mut v: Vec<App> = by_id.into_values().flatten().collect();
    v.sort_by(|a, b| a.name.to_lowercase().cmp(&b.name.to_lowercase()));
    v
}

#[cfg(test)]
mod tests {
    use super::parse;
    #[test]
    fn entries() {
        let ok = parse("firefox", "[Desktop Entry]\nName=Firefox\nComment=Browser\nIcon=firefox\nExec=firefox %u\n[Desktop Action new]\nName=New window\n").unwrap();
        assert_eq!((ok.name.as_str(), ok.comment.as_str()), ("Firefox", "Browser"));
        assert!(ok.hay.contains("firefox %u"));
        assert!(parse("x", "[Desktop Entry]\nName=X\nIcon=x\nNoDisplay=true\n").is_none());
        assert!(parse("x", "[Desktop Entry]\nName=X\nIcon=x\nType=Link\n").is_none());
        assert!(parse("x", "[Desktop Entry]\nName=X\n").is_none());
        let g = parse("k", "[Desktop Entry]\nName=K\nGenericName=Terminal\nIcon=k\n").unwrap();
        assert_eq!(g.comment, "Terminal");
    }
}
