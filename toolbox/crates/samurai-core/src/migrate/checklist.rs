//! Pass/fail list after the import, from what is on disk. What only shows at run time (network,
//! reachable ports) is named as not checked.

use std::fs;
use std::path::Path;

pub const FILE: &str = "var/lib/samurai/migrate/checklist.txt";

#[derive(Default)]
pub struct Facts {
    /// (item id, text) of failed import items
    pub failed: Vec<(String, String)>,
    pub ran_sshd: bool,
    pub linger: Vec<String>,
}

fn lines(root: &Path, rel: &str) -> Vec<String> {
    fs::read_to_string(root.join(rel))
        .unwrap_or_default()
        .lines()
        .filter(|l| !l.is_empty())
        .map(str::to_string)
        .collect()
}

pub fn build(root: &Path, f: &Facts) -> String {
    let mut out = String::new();
    let mut row = |ok: bool, what: String, fix: &str| {
        if ok {
            out += &format!("PASS  {what}\n");
        } else {
            out += &format!("FAIL  {what}\n      fix: {fix}\n");
        }
    };
    row(
        f.failed.is_empty(),
        match f.failed.as_slice() {
            [] => "every import step ran".into(),
            v => format!(
                "failed steps: {}",
                v.iter()
                    .map(|(i, t)| format!("{i} ({t})"))
                    .collect::<Vec<_>>()
                    .join("; ")
            ),
        },
        "see /var/log/samurai/install.log, then run samurai migrate import --from-root again",
    );
    let skipped = lines(root, super::import::SKIPPED_PACKAGES);
    row(
        skipped.is_empty(),
        match skipped.len() {
            0 => "all repository packages installed".into(),
            n => format!("{n} package(s) not installed: {}", skipped.join("; ")),
        },
        "sudo pacman -Syu <name> one at a time",
    );
    let broken = lines(root, "var/lib/samurai/migrate/broken-units");
    row(
        broken.is_empty(),
        match broken.len() {
            0 => "every carried service has its program".into(),
            _ => format!("services left off: {}", broken.join("; ")),
        },
        "install what it needs, then sudo systemctl enable <unit>",
    );
    if f.ran_sshd {
        row(
            fs::symlink_metadata(
                root.join("etc/systemd/system/multi-user.target.wants/sshd.service"),
            )
            .is_ok(),
            "sshd switched on, as before".into(),
            "sudo pacman -Syu openssh && sudo systemctl enable --now sshd",
        );
    }
    for user in &f.linger {
        row(
            root.join("var/lib/systemd/linger").join(user).exists(),
            format!("{user}'s services run without a login"),
            "sudo loginctl enable-linger <user>",
        );
    }
    for k in super::pkgsafe::kernels(root) {
        let dkms = fs::read_dir(root.join("var/lib/dkms"))
            .into_iter()
            .flatten()
            .flatten()
            .any(|e| e.path().is_dir());
        if dkms {
            row(
                fs::read_dir(root.join("usr/lib/modules"))
                    .into_iter()
                    .flatten()
                    .flatten()
                    .filter(|e| lines(&e.path(), "pkgbase").contains(&k))
                    .any(|e| e.path().join("build").exists()),
                format!("headers for {k} (DKMS)"),
                "sudo samurai update, then sudo dkms autoinstall",
            );
        }
    }
    out +=
        "NOT CHECKED: network and Wi-Fi, ports reachable from other machines, services running.\n";
    out += &format!(
        "Firewall: see /{} for what was carried.\n",
        super::fwcarry::REPORT
    );
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn failures_show_with_a_fix() {
        let d = std::env::temp_dir().join(format!("mig-check-{}", std::process::id()));
        fs::create_dir_all(d.join("var/lib/samurai/migrate")).unwrap();
        fs::write(
            d.join(super::super::import::SKIPPED_PACKAGES),
            "a: conflict\n",
        )
        .unwrap();
        let t = build(
            &d,
            &Facts {
                ran_sshd: true,
                ..Default::default()
            },
        );
        assert!(t.contains("PASS  every import step ran"));
        assert!(t.contains("FAIL  1 package(s) not installed: a: conflict\n      fix:"));
        assert!(t.contains("FAIL  sshd"));
        fs::remove_dir_all(&d).unwrap();
    }
}
