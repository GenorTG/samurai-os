//! `samurai pacnew`: review and settle `.pacnew` / `.pacsave` files left by pacman in /etc.
//!
//! Three ways to settle a `.pacnew`: it is identical (dropped automatically), keep the current file
//! (drop the `.pacnew`), or take the new one (the current file is saved as `<file>.samurai-bak`).
//! Every path is checked first: only `/etc/**.pacnew|.pacsave`, no `..`, so the command cannot be
//! pointed at other files.

use crate::health::system::System;

pub const USAGE: &str = "samurai pacnew: settle .pacnew/.pacsave files in /etc

  samurai pacnew [list]        list them, with what each one is (identical, differs, new file)
  samurai pacnew diff PATH     show current -> new as a unified diff
  samurai pacnew keep PATH     keep your current file, delete the .pacnew/.pacsave
  samurai pacnew take PATH     use the new file (yours is saved as PATH.samurai-bak)
  samurai pacnew auto          delete every .pacnew identical to the file it belongs to
  --json                       list as JSON

keep, take and auto change /etc: run them as root (sudo samurai pacnew ...).
";

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum State {
    /// Same bytes as the live file: nothing to merge.
    Identical,
    /// The live file does not exist any more (package file is new, or you removed yours).
    NoLiveFile,
    Differs,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Entry {
    pub path: String,
    pub live: String,
    pub state: State,
}

/// `/etc/x.pacnew` -> `/etc/x`, only for paths this command may touch.
pub fn live_path(path: &str) -> Result<String, String> {
    let base = path
        .strip_suffix(".pacnew")
        .or_else(|| path.strip_suffix(".pacsave"))
        .ok_or("not a .pacnew/.pacsave file")?;
    if !path.starts_with("/etc/") || path.split('/').any(|c| c == "..") || path.contains('\0') {
        return Err("only files under /etc are handled".into());
    }
    Ok(base.to_string())
}

pub fn find(sys: &dyn System) -> Vec<String> {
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
    let mut v: Vec<String> = sys
        .run("find", &args)
        .map(|o| {
            o.stdout
                .lines()
                .map(str::trim)
                .filter(|l| !l.is_empty())
                .map(str::to_string)
                .collect()
        })
        .unwrap_or_default();
    v.sort();
    v
}

pub fn state(sys: &dyn System, path: &str, live: &str) -> State {
    if path.ends_with(".pacsave") || !sys.exists(live) {
        return State::NoLiveFile;
    }
    match sys.run("cmp", &["-s", live, path]) {
        Some(o) if o.code == 0 => State::Identical,
        _ => State::Differs,
    }
}

pub fn list(sys: &dyn System) -> Vec<Entry> {
    find(sys)
        .into_iter()
        .filter_map(|p| {
            let live = live_path(&p).ok()?;
            let st = state(sys, &p, &live);
            Some(Entry {
                path: p,
                live,
                state: st,
            })
        })
        .collect()
}

pub fn diff(sys: &dyn System, path: &str) -> Result<String, String> {
    let live = live_path(path)?;
    if !sys.exists(path) {
        return Err(format!("{path} does not exist"));
    }
    if !sys.exists(&live) {
        return Ok(format!(
            "{live} does not exist; the new file would be created:\n{}",
            sys.read(path).unwrap_or_default()
        ));
    }
    let o = sys
        .run(
            "diff",
            &["-u", "--label", "current", "--label", "new", &live, path],
        )
        .ok_or("diff not available")?;
    Ok(if o.code == 0 {
        "identical\n".into()
    } else {
        o.stdout
    })
}

pub fn keep(sys: &dyn System, path: &str) -> Result<String, String> {
    live_path(path)?;
    sys.remove(path)?;
    Ok(format!("kept your file, deleted {path}"))
}

pub fn take(sys: &dyn System, path: &str) -> Result<String, String> {
    let live = live_path(path)?;
    if path.ends_with(".pacsave") {
        return Err(
            "a .pacsave is your old file; use keep to delete it or copy it back by hand".into(),
        );
    }
    if sys.exists(&live) {
        let bak = format!("{live}.samurai-bak");
        let o = sys
            .run("cp", &["-p", "--", &live, &bak])
            .ok_or("cp not available")?;
        if o.code != 0 {
            return Err(format!("could not save {live} as {bak}; nothing changed"));
        }
    }
    let o = sys
        .run("mv", &["-f", "--", path, &live])
        .ok_or("mv not available")?;
    if o.code != 0 {
        return Err(format!("could not move {path} over {live}"));
    }
    Ok(format!(
        "{live} is now the new version (yours: {live}.samurai-bak)"
    ))
}

/// Delete every `.pacnew` identical to its live file. Returns what was done.
pub fn auto(sys: &dyn System) -> Vec<String> {
    list(sys)
        .into_iter()
        .filter(|e| e.state == State::Identical)
        .filter_map(|e| {
            sys.remove(&e.path)
                .ok()
                .map(|()| format!("removed identical {}", e.path))
        })
        .collect()
}

pub fn render_list(entries: &[Entry]) -> String {
    if entries.is_empty() {
        return "no .pacnew or .pacsave files\n".into();
    }
    let mut s = String::new();
    for e in entries {
        let what = match e.state {
            State::Identical => "identical (samurai pacnew auto)",
            State::NoLiveFile if e.path.ends_with(".pacsave") => "your old file (keep deletes it)",
            State::NoLiveFile => "current file missing (take installs it)",
            State::Differs => "differs (diff, then keep or take)",
        };
        s.push_str(&format!("{}  {}\n", e.path, what));
    }
    s
}

pub fn render_json(entries: &[Entry]) -> String {
    let items: Vec<String> = entries
        .iter()
        .map(|e| {
            let st = match e.state {
                State::Identical => "identical",
                State::NoLiveFile => "no-live-file",
                State::Differs => "differs",
            };
            format!(
                "{{\"path\":{},\"live\":{},\"state\":\"{st}\"}}",
                json_str(&e.path),
                json_str(&e.live)
            )
        })
        .collect();
    format!("[{}]\n", items.join(","))
}

fn json_str(s: &str) -> String {
    let mut o = String::from("\"");
    for c in s.chars() {
        match c {
            '"' => o.push_str("\\\""),
            '\\' => o.push_str("\\\\"),
            c if (c as u32) < 0x20 => o.push_str(&format!("\\u{:04x}", c as u32)),
            c => o.push(c),
        }
    }
    o.push('"');
    o
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::health::system::fake::Fake;

    #[test]
    fn paths_are_confined() {
        assert_eq!(live_path("/etc/a/b.pacnew").unwrap(), "/etc/a/b");
        assert!(live_path("/etc/../root/x.pacnew").is_err());
        assert!(live_path("/home/u/x.pacnew").is_err());
        assert!(live_path("/etc/passwd").is_err());
    }

    #[test]
    fn auto_removes_only_identical() {
        let find = "find /etc -xdev ( -name *.pacnew -o -name *.pacsave )";
        let f = Fake::default()
            .cmd(find, 0, "/etc/a.pacnew\n/etc/b.pacnew\n")
            .path("/etc/a")
            .path("/etc/b")
            .cmd("cmp -s /etc/a /etc/a.pacnew", 0, "")
            .cmd("cmp -s /etc/b /etc/b.pacnew", 1, "");
        let done = auto(&f);
        assert_eq!(done, vec!["removed identical /etc/a.pacnew"]);
        assert_eq!(
            f.writes(),
            vec![("/etc/a.pacnew".into(), "<removed>".into())]
        );
    }

    #[test]
    fn take_saves_yours_first() {
        let f = Fake::default()
            .path("/etc/a")
            .cmd("cp -p -- /etc/a /etc/a.samurai-bak", 0, "")
            .cmd("mv -f -- /etc/a.pacnew /etc/a", 0, "");
        assert!(take(&f, "/etc/a.pacnew").unwrap().contains("samurai-bak"));
        assert_eq!(
            f.calls(),
            vec![
                "cp -p -- /etc/a /etc/a.samurai-bak",
                "mv -f -- /etc/a.pacnew /etc/a"
            ]
        );
        let g = Fake::default()
            .path("/etc/a")
            .cmd("cp -p -- /etc/a /etc/a.samurai-bak", 1, "");
        assert!(take(&g, "/etc/a.pacnew").is_err());
        assert_eq!(g.calls().len(), 1, "no mv after a failed backup");
    }

    #[test]
    fn pacsave_cannot_be_taken() {
        assert!(take(&Fake::default(), "/etc/a.pacsave").is_err());
    }
}
