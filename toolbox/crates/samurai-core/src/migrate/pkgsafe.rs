//! The package step must not be all-or-nothing: one `-git` twin threw out ~300 packages
//! (stealth-dragon, 2026-12-17). Twins and declared conflicts are dropped up front; a failed
//! transaction is split until the culprits are alone, and every skipped name is reported.

use std::collections::{BTreeMap, BTreeSet};
use std::fs;
use std::path::Path;

fn twin_base(name: &str) -> Option<&str> {
    name.strip_suffix("-git")
        .or_else(|| name.strip_suffix("-bin"))
}

/// `pacman -Si` output -> package -> unversioned `Conflicts With` names (a versioned conflict
/// may not apply: pacman decides that one in the transaction).
pub fn parse_conflicts(si: &str) -> BTreeMap<String, Vec<String>> {
    let mut out: BTreeMap<String, Vec<String>> = BTreeMap::new();
    let (mut name, mut in_conflicts) = (String::new(), false);
    for line in si.lines() {
        let value = if line.starts_with(' ') {
            line.trim()
        } else {
            let Some((k, v)) = line.split_once(" :") else {
                in_conflicts = false;
                continue;
            };
            if k.trim() == "Name" {
                name = v.trim().to_string();
            }
            in_conflicts = k.trim() == "Conflicts With";
            v.trim()
        };
        if in_conflicts && !out.contains_key(&name) || in_conflicts && line.starts_with(' ') {
            out.entry(name.clone()).or_default().extend(
                value
                    .split_whitespace()
                    .filter(|w| *w != "None" && !w.contains(['<', '>', '=']))
                    .map(str::to_string),
            );
        }
    }
    out
}

/// (packages to ask for, packages left out with the reason).
pub fn plan(
    want: &[String],
    installed: &BTreeSet<String>,
    conflicts: &BTreeMap<String, Vec<String>>,
) -> (Vec<String>, Vec<(String, String)>) {
    let mut keep: BTreeSet<&str> = want.iter().map(String::as_str).collect();
    let mut dropped = Vec::new();
    for n in want {
        if let Some(b) = twin_base(n) {
            if installed.contains(b) || keep.contains(b) {
                keep.remove(n.as_str());
                dropped.push((n.clone(), format!("twin of {b}, which is used instead")));
            }
        }
    }
    for n in want {
        for c in conflicts.get(n).into_iter().flatten() {
            if c == n || !keep.contains(n.as_str()) {
                continue;
            }
            if installed.contains(c) {
                keep.remove(n.as_str());
                dropped.push((n.clone(), format!("conflicts with installed {c}")));
            } else if keep.contains(c.as_str()) {
                let (lose, win) = if twin_base(c).is_some() || twin_base(n).is_none() {
                    (c.as_str(), n.as_str())
                } else {
                    (n.as_str(), c.as_str())
                };
                keep.remove(lose);
                dropped.push((lose.to_string(), format!("conflicts with {win}")));
            }
        }
    }
    let kept = want
        .iter()
        .filter(|n| keep.contains(n.as_str()))
        .cloned()
        .collect();
    (kept, dropped)
}

/// One transaction; if it fails, halves, down to single packages. Returns (installed, failed).
pub fn install_resilient(
    names: &[String],
    run: &mut dyn FnMut(&[String]) -> Result<(), String>,
) -> (Vec<String>, Vec<(String, String)>) {
    if names.is_empty() {
        return (vec![], vec![]);
    }
    match run(names) {
        Ok(()) => (names.to_vec(), vec![]),
        Err(e) if names.len() == 1 => (vec![], vec![(names[0].clone(), e)]),
        Err(_) => {
            let (a, b) = names.split_at(names.len() / 2);
            let (mut ok, mut bad) = install_resilient(a, run);
            let (ok2, bad2) = install_resilient(b, run);
            ok.extend(ok2);
            bad.extend(bad2);
            (ok, bad)
        }
    }
}

/// The line of pacman's output that says why.
pub fn reason(output: &str) -> String {
    output
        .lines()
        .find(|l| l.contains("are in conflict") || l.contains("exists in filesystem"))
        .or_else(|| output.lines().find(|l| l.starts_with("error:")))
        .unwrap_or("transaction failed")
        .trim()
        .trim_start_matches(":: ")
        .to_string()
}

/// Kernel packages of the system at `root` (`/usr/lib/modules/*/pkgbase`).
pub fn kernels(root: &Path) -> Vec<String> {
    let mut v: Vec<String> = fs::read_dir(root.join("usr/lib/modules"))
        .into_iter()
        .flatten()
        .flatten()
        .filter_map(|e| fs::read_to_string(e.path().join("pkgbase")).ok())
        .map(|s| s.trim().to_string())
        .filter(|s| !s.is_empty())
        .collect();
    v.sort();
    v.dedup();
    v
}

pub fn needs_dkms<'a>(mut names: impl Iterator<Item = &'a String>) -> bool {
    names.any(|n| n == "dkms" || n.contains("-dkms"))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn s(v: &[&str]) -> Vec<String> {
        v.iter().map(|x| x.to_string()).collect()
    }

    #[test]
    fn twins_and_conflicts_are_dropped_before_the_transaction() {
        let si = "Name            : goverlay-git\nConflicts With  : goverlay\n\nName            : a\nConflicts With  : None\n\nName            : w\nConflicts With  : x  y>=2\n                  z\nReplaces : q\n";
        let c = parse_conflicts(si);
        assert_eq!(c["w"], s(&["x", "z"]));
        let want = s(&[
            "goverlay",
            "goverlay-git",
            "bazaar-git",
            "highs-bin",
            "w",
            "lsb-release",
        ]);
        let installed: BTreeSet<String> = s(&["highs", "z"]).into_iter().collect();
        let (keep, dropped) = plan(&want, &installed, &c);
        assert_eq!(keep, s(&["goverlay", "bazaar-git", "lsb-release"]));
        assert_eq!(dropped.len(), 3);
    }

    #[test]
    fn one_bad_package_does_not_block_the_others() {
        let names = s(&["a", "b", "bad", "c", "d"]);
        let mut calls = 0;
        let (ok, failed) = install_resilient(&names, &mut |n| {
            calls += 1;
            if n.iter().any(|x| x == "bad") {
                Err(reason(":: bad and a are in conflict\nerror: unresolvable"))
            } else {
                Ok(())
            }
        });
        assert_eq!(ok, s(&["a", "b", "c", "d"]));
        assert_eq!(
            failed,
            vec![("bad".into(), "bad and a are in conflict".into())]
        );
        assert!(calls < 8);
    }

    #[test]
    fn dkms_packages_need_headers_of_the_installed_kernels() {
        let d = std::env::temp_dir().join(format!("mig-kern-{}", std::process::id()));
        let m = d.join("usr/lib/modules/7.0-cachyos");
        fs::create_dir_all(&m).unwrap();
        fs::write(m.join("pkgbase"), "linux-cachyos\n").unwrap();
        assert_eq!(kernels(&d), s(&["linux-cachyos"]));
        assert!(needs_dkms(s(&["msi-ec-dkms-git"]).iter()));
        assert!(!needs_dkms(s(&["firefox"]).iter()));
        fs::remove_dir_all(&d).unwrap();
    }
}
