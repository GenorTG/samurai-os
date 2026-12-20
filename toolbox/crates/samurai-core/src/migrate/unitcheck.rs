//! A carried unit is only switched on when what it starts is there: a ComfyUI service whose
//! venv wanted a Python that never got installed restarted 460 times (stealth-dragon).

use std::collections::VecDeque;
use std::fs;
use std::io::Read;
use std::path::{Component, Path, PathBuf};

const LIMIT: &str = "[Unit]\nStartLimitIntervalSec=300\nStartLimitBurst=5\n";

/// Where `abs` of the system at `root` really is, following links inside that system.
fn resolve(root: &Path, abs: &str) -> Option<PathBuf> {
    let parts = |p: &Path| {
        p.components()
            .filter(|c| !matches!(c, Component::RootDir | Component::CurDir))
            .map(|c| c.as_os_str().to_os_string())
            .collect::<Vec<_>>()
    };
    let mut todo: VecDeque<_> = parts(Path::new(abs)).into();
    let mut at = PathBuf::new();
    let mut hops = 0;
    while let Some(c) = todo.pop_front() {
        if c == ".." {
            at.pop();
            continue;
        }
        let next = at.join(&c);
        let meta = fs::symlink_metadata(root.join(&next)).ok()?;
        if meta.file_type().is_symlink() {
            hops += 1;
            if hops > 32 {
                return None;
            }
            let to = fs::read_link(root.join(&next)).ok()?;
            if to.is_absolute() {
                at = PathBuf::new();
            }
            for p in parts(&to).into_iter().rev() {
                todo.push_front(p);
            }
        } else {
            at = next;
        }
    }
    Some(root.join(at))
}

/// Under a drive of the new fstab that is not mounted right now: nothing can be said.
fn on_absent_drive(root: &Path, abs: &str) -> bool {
    fs::read_to_string(root.join("etc/fstab"))
        .unwrap_or_default()
        .lines()
        .filter(|l| !l.trim_start().starts_with('#'))
        .filter_map(|l| l.split_whitespace().nth(1))
        .filter(|mp| *mp != "/" && mp.starts_with('/') && Path::new(abs).starts_with(mp))
        .any(|mp| {
            fs::read_dir(root.join(mp.trim_start_matches('/')))
                .map_or(true, |mut d| d.next().is_none())
        })
}

fn found(root: &Path, cmd: &str) -> bool {
    if cmd.starts_with('/') {
        resolve(root, cmd).is_some() || on_absent_drive(root, cmd)
    } else {
        ["usr/local/bin", "usr/bin"]
            .iter()
            .any(|d| resolve(root, &format!("{d}/{cmd}")).is_some())
    }
}

/// The first `ExecStart=` program; None when there is none or it cannot be judged (`%`, `$`).
pub fn exec_of(unit: &str, home: &str) -> Option<String> {
    let line = unit
        .lines()
        .filter_map(|l| l.trim().strip_prefix("ExecStart="))
        .find(|v| !v.trim().is_empty())?;
    let line = line
        .trim()
        .trim_start_matches(['-', '@', '+', '!', ':', '|']);
    let cmd = match line.strip_prefix('"') {
        Some(q) => q.split('"').next()?,
        None => line.split_whitespace().next()?,
    };
    let cmd = cmd.replace("%h", home);
    (!cmd.contains(['%', '$']) && !cmd.is_empty()).then_some(cmd)
}

/// The missing program or interpreter of `cmd`.
pub fn missing(root: &Path, cmd: &str) -> Option<String> {
    if !found(root, cmd) {
        return Some(cmd.to_string());
    }
    let mut head = [0u8; 256];
    let n = resolve(root, cmd)
        .and_then(|p| fs::File::open(p).ok())
        .and_then(|mut f| f.read(&mut head).ok())
        .unwrap_or(0);
    let text = String::from_utf8_lossy(&head[..n]);
    let mut words = text.strip_prefix("#!")?.lines().next()?.split_whitespace();
    let mut interp = words.next()?;
    if interp.ends_with("/env") {
        interp = words.find(|w| !w.starts_with('-') && !w.contains('='))?;
    }
    (!found(root, interp)).then(|| interp.to_string())
}

/// What a system unit of `root` cannot start without, if anything.
pub fn missing_for_unit(root: &Path, unit: &str) -> Option<String> {
    let text = [
        "etc/systemd/system",
        "usr/local/lib/systemd/system",
        "usr/lib/systemd/system",
    ]
    .iter()
    .find_map(|d| resolve(root, &format!("{d}/{unit}")).and_then(|p| fs::read_to_string(p).ok()))?;
    missing(root, &exec_of(&text, "/root")?)
}

/// A drop-in so a broken service stops after five tries instead of looping for ever.
pub fn limit_restarts(unit_dir: &Path, unit: &str) -> std::io::Result<PathBuf> {
    let dir = unit_dir.join(format!("{unit}.d"));
    fs::create_dir_all(&dir)?;
    fs::write(dir.join("50-samurai-restart-limit.conf"), LIMIT)?;
    Ok(dir)
}

/// The users' own services came with /home and are already enabled: switch off those that
/// cannot start (the unit file stays) and limit the restarts of the rest. Returns (broken
/// lines, limited count).
pub fn check_user_units(root: &Path, dry: bool) -> (Vec<String>, usize) {
    let (mut broken, mut limited) = (Vec::new(), 0);
    for line in fs::read_to_string(root.join("etc/passwd"))
        .unwrap_or_default()
        .lines()
    {
        let f: Vec<&str> = line.split(':').collect();
        let human = f
            .get(2)
            .and_then(|u| u.parse::<u32>().ok())
            .is_some_and(|u| (1000..60000).contains(&u));
        let (true, Some(home)) = (human, f.get(5)) else {
            continue;
        };
        let units = root
            .join(home.trim_start_matches('/'))
            .join(".config/systemd/user");
        let wants = fs::read_dir(&units)
            .into_iter()
            .flatten()
            .flatten()
            .filter(|e| e.file_name().to_string_lossy().ends_with(".wants"));
        for w in wants {
            for link in fs::read_dir(w.path()).into_iter().flatten().flatten() {
                let name = link.file_name().to_string_lossy().into_owned();
                if !name.ends_with(".service") {
                    continue;
                }
                let own = units.join(&name);
                let text = fs::read_to_string(&own).ok().or_else(|| {
                    ["etc/systemd/user", "usr/lib/systemd/user"]
                        .iter()
                        .find_map(|d| {
                            resolve(root, &format!("{d}/{name}"))
                                .and_then(|p| fs::read_to_string(p).ok())
                        })
                });
                let gone = match &text {
                    Some(t) => exec_of(t, home).and_then(|c| missing(root, &c)),
                    None => Some(format!("its unit file {name}")),
                };
                if let Some(what) = gone {
                    broken.push(format!("{name} of {}: needs {what}", f[0]));
                    if !dry {
                        let _ = fs::remove_file(link.path());
                    }
                } else if own.is_file() && !dry {
                    if let Ok(dir) = limit_restarts(&units, &name) {
                        limited += 1;
                        if let Ok(m) = fs::metadata(&units) {
                            use std::os::unix::fs::MetadataExt;
                            for p in [dir.join("50-samurai-restart-limit.conf"), dir] {
                                let _ = std::os::unix::fs::lchown(p, Some(m.uid()), Some(m.gid()));
                            }
                        }
                    }
                }
            }
        }
    }
    (broken, limited)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::os::unix::fs::{symlink, PermissionsExt};

    fn put(p: PathBuf, text: &str) {
        fs::create_dir_all(p.parent().unwrap()).unwrap();
        fs::write(&p, text).unwrap();
        fs::set_permissions(&p, fs::Permissions::from_mode(0o755)).unwrap();
    }

    #[test]
    fn a_unit_without_its_interpreter_is_not_switched_on() {
        let d = std::env::temp_dir().join(format!("mig-unit-{}", std::process::id()));
        let _ = fs::remove_dir_all(&d);
        put(d.join("usr/bin/sh"), "x");
        symlink("usr/bin", d.join("bin")).unwrap();
        put(d.join("opt/ok"), "#!/usr/bin/env sh\n");
        put(d.join("opt/script"), "#!/usr/bin/python3.12\n");
        fs::create_dir_all(d.join("opt/venv/bin")).unwrap();
        symlink("/usr/bin/python3.12", d.join("opt/venv/bin/python")).unwrap();
        assert_eq!(missing(&d, "/bin/sh"), None);
        assert_eq!(missing(&d, "/opt/ok"), None);
        assert_eq!(missing(&d, "/opt/script").unwrap(), "/usr/bin/python3.12");
        assert!(missing(&d, "/opt/venv/bin/python").is_some());
        put(d.join("etc/passwd"), "g:x:1000:1000::/home/g:/bin/sh\n");
        let u = d.join("home/g/.config/systemd/user");
        put(
            u.join("comfy.service"),
            "[Service]\nExecStart=%h/comfy/python main.py\n",
        );
        put(
            u.join("fine.service"),
            "[Service]\nExecStart=-/bin/sh -c true\n",
        );
        fs::create_dir_all(u.join("default.target.wants")).unwrap();
        for n in ["comfy.service", "fine.service"] {
            symlink(u.join(n), u.join("default.target.wants").join(n)).unwrap();
        }
        let (broken, limited) = check_user_units(&d, false);
        assert_eq!((broken.len(), limited), (1, 1), "{broken:?}");
        assert!(fs::symlink_metadata(u.join("default.target.wants/comfy.service")).is_err());
        assert!(u.join("comfy.service").is_file());
        assert!(u
            .join("fine.service.d/50-samurai-restart-limit.conf")
            .is_file());
        fs::remove_dir_all(&d).unwrap();
    }
}
