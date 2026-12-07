// SPDX-FileCopyrightText: 2026 Samurai OS contributors
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
//! Record a console tab's commands and turn them into a script, a user service or a timer.
//!
//! While `<state>/<id>.recording` exists, the fish hook (samurai-console.fish,
//! `fish_postexec`) appends one JSON line per finished command to `<id>.rec`:
//! `{"cmd": "...", "cwd": "...", "status": 0}`. Commands typed with a leading space and
//! lines that look like secrets are never recorded.
//!
//!   samurai-desktopd rec start <tab>
//!   samurai-desktopd rec stop <tab>                  -> JSON steps
//!   samurai-desktopd rec save <tab> <name> script|service|timer [schedule] [keep,list]
//!       steps may contain {{param}}: each distinct one becomes a positional argument
//!   samurai-desktopd rec list                        -> saved recordings (JSON)

use crate::terminals;
use serde::{Deserialize, Serialize};
use std::path::{Path, PathBuf};
use std::process::Command;

#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
pub struct Step {
    pub cmd: String,
    pub cwd: String,
    pub status: i32,
}

fn state(home: &str) -> PathBuf {
    terminals::dir(home)
}

fn valid_id(s: &str) -> bool {
    !s.is_empty() && s.chars().all(|c| c.is_ascii_alphanumeric())
}

pub fn valid_name(s: &str) -> bool {
    !s.is_empty() && s.len() <= 48 && s.chars().all(|c| c.is_ascii_alphanumeric() || c == '-' || c == '_')
        && !s.starts_with('-')
}

pub fn read_steps(home: &str, id: &str) -> Vec<Step> {
    std::fs::read_to_string(state(home).join(format!("{id}.rec")))
        .unwrap_or_default()
        .lines()
        .filter_map(|l| serde_json::from_str::<Step>(l).ok())
        .filter(|s| !terminals::secret(&s.cmd) && !s.cmd.trim().is_empty())
        .collect()
}

/// POSIX single-quote
pub fn q(s: &str) -> String {
    format!("'{}'", s.replace('\'', "'\\''"))
}

/// Distinct {{params}} in order of first use.
pub fn params(steps: &[Step]) -> Vec<String> {
    let mut out: Vec<String> = Vec::new();
    for s in steps {
        let mut rest = s.cmd.as_str();
        while let Some(a) = rest.find("{{") {
            let Some(b) = rest[a + 2..].find("}}") else { break };
            let name = rest[a + 2..a + 2 + b].trim().to_string();
            if !name.is_empty() && name.chars().all(|c| c.is_ascii_alphanumeric() || c == '_') && !out.contains(&name) {
                out.push(name);
            }
            rest = &rest[a + 2 + b + 2..];
        }
    }
    out
}

/// The script: strict mode, the recorded directory changes kept, params as arguments.
pub fn script(name: &str, steps: &[Step]) -> String {
    let ps = params(steps);
    let mut s = String::from("#!/usr/bin/env bash\n");
    s += &format!("# {name}: recorded in a Samurai console tab; edit freely.\n");
    if !ps.is_empty() {
        s += &format!("# usage: {name} {}\n", ps.iter().map(|p| format!("<{p}>")).collect::<Vec<_>>().join(" "));
    }
    s += "set -euo pipefail\n\n";
    for (i, p) in ps.iter().enumerate() {
        s += &format!("{p}=\"${{{}:?usage: {name} {}}}\"\n", i + 1, ps.iter().map(|p| format!("<{p}>")).collect::<Vec<_>>().join(" "));
    }
    if !ps.is_empty() {
        s += "\n";
    }
    let mut cwd = String::new();
    for st in steps {
        if !st.cwd.is_empty() && st.cwd != cwd {
            s += &format!("cd {}\n", q(&st.cwd));
            cwd = st.cwd.clone();
        }
        // a recorded `cd` is already expressed by the cd lines above
        if st.cmd.trim_start().starts_with("cd ") || st.cmd.trim() == "cd" {
            continue;
        }
        let mut line = st.cmd.clone();
        for p in &ps {
            line = line.replace(&format!("{{{{{p}}}}}"), &format!("\"${p}\""));
        }
        s += &line;
        s += "\n";
    }
    s
}

pub fn service(name: &str, bin: &Path) -> String {
    format!(
        "[Unit]\nDescription={name} (recorded in a Samurai console tab)\n\n[Service]\nType=oneshot\nExecStart={}\n",
        bin.display()
    )
}

pub fn timer(name: &str, schedule: &str) -> String {
    format!(
        "[Unit]\nDescription=Run {name} ({schedule})\n\n[Timer]\nOnCalendar={schedule}\nPersistent=true\n\n[Install]\nWantedBy=timers.target\n"
    )
}

#[derive(Serialize, Deserialize, Clone, Debug)]
pub struct Saved {
    pub name: String,
    pub kind: String,
    pub schedule: String,
    pub script: String,
    pub unit: String,
    pub check: String,
    pub steps: usize,
}

fn registry(home: &str) -> PathBuf {
    Path::new(home).join(".local/state/samurai/recordings")
}

fn run_check(cmd: &str, args: &[&str]) -> Option<String> {
    let o = Command::new(cmd).args(args).output().ok()?;
    let mut t = String::from_utf8_lossy(&o.stdout).to_string();
    t += &String::from_utf8_lossy(&o.stderr);
    Some(if o.status.success() { "ok".into() } else { t.trim().lines().take(6).collect::<Vec<_>>().join("\n") })
}

pub fn save(home: &str, id: &str, name: &str, kind: &str, schedule: &str, keep: Option<Vec<usize>>, edited: Option<Vec<Step>>) -> Result<Saved, String> {
    if !valid_id(id) {
        return Err("bad tab id".into());
    }
    if !valid_name(name) {
        return Err("name: letters, digits, - and _ only".into());
    }
    let mut steps = edited.unwrap_or_else(|| read_steps(home, id));
    if let Some(k) = keep {
        steps = steps.into_iter().enumerate().filter(|(i, _)| k.contains(i)).map(|(_, s)| s).collect();
    }
    if steps.is_empty() {
        return Err("nothing to save: no commands recorded".into());
    }
    let bin_dir = Path::new(home).join(".local/bin");
    std::fs::create_dir_all(&bin_dir).map_err(|e| e.to_string())?;
    let bin = bin_dir.join(name);
    let text = script(name, &steps);
    std::fs::write(&bin, &text).map_err(|e| e.to_string())?;
    use std::os::unix::fs::PermissionsExt;
    std::fs::set_permissions(&bin, std::fs::Permissions::from_mode(0o755)).map_err(|e| e.to_string())?;
    let mut check = match run_check("shellcheck", &["-S", "warning", bin.to_str().unwrap_or("")]) {
        Some(c) => format!("shellcheck: {c}"),
        None => "shellcheck: not installed".into(),
    };
    let mut unit = String::new();
    if kind == "service" || kind == "timer" {
        if !params(&steps).is_empty() {
            return Err("a service cannot take arguments: remove the {{params}}".into());
        }
        let ud = Path::new(home).join(".config/systemd/user");
        std::fs::create_dir_all(&ud).map_err(|e| e.to_string())?;
        let sp = ud.join(format!("{name}.service"));
        std::fs::write(&sp, service(name, &bin)).map_err(|e| e.to_string())?;
        unit = sp.display().to_string();
        let mut files = vec![sp.display().to_string()];
        if kind == "timer" {
            let sched = if schedule.is_empty() { "daily" } else { schedule };
            if sched.chars().any(|c| c == '\n' || c == '[') {
                return Err("bad schedule".into());
            }
            let tp = ud.join(format!("{name}.timer"));
            std::fs::write(&tp, timer(name, sched)).map_err(|e| e.to_string())?;
            unit = tp.display().to_string();
            files.push(tp.display().to_string());
        }
        let mut args = vec!["--user", "verify"];
        args.extend(files.iter().map(String::as_str));
        check += &format!("\nsystemd-analyze: {}", run_check("systemd-analyze", &args).unwrap_or_else(|| "not available".into()));
        let _ = Command::new("systemctl").args(["--user", "daemon-reload"]).status();
    }
    let saved = Saved {
        name: name.into(),
        kind: kind.into(),
        schedule: schedule.into(),
        script: bin.display().to_string(),
        unit,
        check,
        steps: steps.len(),
    };
    std::fs::create_dir_all(registry(home)).map_err(|e| e.to_string())?;
    std::fs::write(registry(home).join(format!("{name}.json")), serde_json::to_string_pretty(&saved).unwrap_or_default())
        .map_err(|e| e.to_string())?;
    Ok(saved)
}

pub fn list(home: &str) -> Vec<Saved> {
    let mut v: Vec<Saved> = std::fs::read_dir(registry(home))
        .map(|rd| {
            rd.flatten()
                .filter_map(|e| std::fs::read_to_string(e.path()).ok())
                .filter_map(|t| serde_json::from_str(&t).ok())
                .collect()
        })
        .unwrap_or_default();
    v.sort_by(|a, b| a.name.cmp(&b.name));
    v
}

pub fn cli(args: &[String]) -> i32 {
    let home = std::env::var("HOME").unwrap_or_default();
    let d = state(&home);
    let a = |i: usize| args.get(i).map(String::as_str).unwrap_or("");
    match a(0) {
        "start" if valid_id(a(1)) => {
            let _ = std::fs::create_dir_all(&d);
            let _ = std::fs::write(d.join(format!("{}.rec", a(1))), "");
            let _ = std::fs::write(d.join(format!("{}.recording", a(1))), "");
            println!("recording {}", a(1));
            0
        }
        "stop" if valid_id(a(1)) => {
            let _ = std::fs::remove_file(d.join(format!("{}.recording", a(1))));
            println!("{}", serde_json::to_string(&read_steps(&home, a(1))).unwrap_or_default());
            0
        }
        "save" if args.len() >= 4 => {
            let keep = args.get(5).filter(|s| !s.is_empty() && *s != "-" && !s.starts_with("--")).map(|s| s.split(',').filter_map(|x| x.parse().ok()).collect());
            // edited steps (with {{params}}) may come on stdin as JSON
            let file = args.iter().position(|x| x == "--file").and_then(|i| args.get(i + 1));
            let edited = if let Some(f) = file {
                std::fs::read_to_string(f).ok().and_then(|t| serde_json::from_str::<Vec<Step>>(&t).ok())
            } else if args.iter().any(|x| x == "--stdin") {
                let mut t = String::new();
                use std::io::Read;
                let _ = std::io::stdin().read_to_string(&mut t);
                serde_json::from_str::<Vec<Step>>(&t).ok()
            } else {
                None
            };
            match save(&home, a(1), a(2), a(3), args.get(4).map(String::as_str).filter(|s| *s != "-").unwrap_or(""), keep, edited) {
                Ok(s) => {
                    println!("{}", serde_json::to_string(&s).unwrap_or_default());
                    0
                }
                Err(e) => {
                    eprintln!("{e}");
                    1
                }
            }
        }
        "list" => {
            println!("{}", serde_json::to_string(&list(&home)).unwrap_or_default());
            0
        }
        _ => {
            eprintln!("usage: samurai-desktopd rec start|stop <tab> | save <tab> <name> script|service|timer [schedule|-] [keep|-] [--stdin|--file F] | list");
            2
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    fn st(cmd: &str, cwd: &str) -> Step {
        Step { cmd: cmd.into(), cwd: cwd.into(), status: 0 }
    }
    #[test]
    fn script_keeps_dirs_and_params() {
        let s = script("deploy", &[st("cd /srv/app", "/home/u"), st("git pull", "/srv/app"), st("make install PREFIX={{prefix}}", "/srv/app")]);
        assert!(s.starts_with("#!/usr/bin/env bash\n"));
        assert!(s.contains("set -euo pipefail"));
        assert!(s.contains("prefix=\"${1:?usage: deploy <prefix>}\""));
        assert!(s.contains("cd '/home/u'\ncd '/srv/app'\ngit pull\nmake install PREFIX=\"$prefix\"\n"));
        assert!(!s.contains("cd /srv/app\n"));
    }
    #[test]
    fn names_and_quoting() {
        assert!(valid_name("backup-home_2"));
        assert!(!valid_name("../x") && !valid_name("-rf") && !valid_name("a b"));
        assert_eq!(q("it's"), "'it'\\''s'");
        assert!(timer("x", "daily").contains("OnCalendar=daily"));
    }
}
