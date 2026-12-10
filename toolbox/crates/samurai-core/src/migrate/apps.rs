//! Scan details that make the wizard's list specific: chat apps and their logins, command-line
//! tools installed outside the package manager, Python environments and git checkouts.
//! Everything here lives in the kept home, so these items are `How::Info`: they come along with
//! `@home` and need no answer, the scan only names them.

use std::fs;
use std::path::Path;

use super::model::{How, Inventory, Item};
use super::scan::run;

/// (label, paths relative to home: native config, Flatpak data)
const CHAT: &[(&str, &[&str])] = &[
    (
        "Discord",
        &[".config/discord", ".var/app/com.discordapp.Discord"],
    ),
    (
        "Vesktop (Discord)",
        &[".config/vesktop", ".var/app/dev.vencord.Vesktop"],
    ),
    (
        "Vencord / Equicord",
        &[".config/Vencord", ".config/Equicord", ".config/equibop"],
    ),
    (
        "Telegram",
        &[
            ".local/share/TelegramDesktop",
            ".var/app/org.telegram.desktop",
        ],
    ),
    ("Signal", &[".config/Signal", ".var/app/org.signal.Signal"]),
    (
        "Element (Matrix)",
        &[".config/Element", ".var/app/im.riot.Riot"],
    ),
    ("Slack", &[".config/Slack", ".var/app/com.slack.Slack"]),
    (
        "Caprine (Messenger)",
        &[".config/Caprine", ".var/app/com.sindresorhus.Caprine"],
    ),
    (
        "WhatsApp (ZapZap)",
        &[".local/share/ZapZap", ".var/app/com.rtosta.zapzap"],
    ),
    (
        "WhatsApp (whatsapp-for-linux / wasistlos)",
        &[".local/share/whatsapp-for-linux", ".local/share/wasistlos"],
    ),
    ("WhatsApp (Altus)", &[".config/Altus"]),
    ("Teams for Linux", &[".config/teams-for-linux"]),
    ("Zoom", &[".zoom", ".var/app/us.zoom.Zoom"]),
    ("Skype", &[".config/skypeforlinux"]),
    (
        "Thunderbird",
        &[".thunderbird", ".var/app/org.mozilla.Thunderbird"],
    ),
    ("KDE Connect", &[".config/kdeconnect"]),
    ("Beeper", &[".config/Beeper"]),
    ("Ferdium", &[".config/Ferdium"]),
];

pub fn chat_apps(home: &Path, inv: &mut Inventory) {
    let mut it = Item::new(
        "apps.chat",
        "apps",
        "chat and messaging apps (logins stay: their data is in your home)",
        How::Info,
    );
    for (label, rels) in CHAT {
        let found: Vec<String> = rels
            .iter()
            .map(|r| home.join(r))
            .filter(|p| p.is_dir())
            .map(|p| p.display().to_string())
            .collect();
        if found.is_empty() {
            continue;
        }
        it.detail
            .push(format!("{label} \u{2014} {}", found.join(", ")));
        it.paths.extend(found);
    }
    if !it.detail.is_empty() {
        it.secret = true;
        it.detail.push(
            "logins that keep their key in KWallet / GNOME keyring need identity.kwallet or identity.keyring ticked"
                .into(),
        );
        inv.items.push(it);
    }
}

fn entries(dir: &Path) -> Vec<String> {
    let Ok(rd) = fs::read_dir(dir) else {
        return vec![];
    };
    let mut v: Vec<String> = rd
        .flatten()
        .map(|e| e.file_name().to_string_lossy().into_owned())
        .filter(|n| !n.starts_with('.'))
        .collect();
    v.sort();
    v
}

fn listed(names: &[String], max: usize) -> String {
    let mut s = names
        .iter()
        .take(max)
        .cloned()
        .collect::<Vec<_>>()
        .join(", ");
    if names.len() > max {
        s.push_str(&format!(", \u{2026} ({} more)", names.len() - max));
    }
    s
}

pub fn cli_tools(home: &Path, inv: &mut Inventory) {
    let mut it = Item::new(
        "apps.cli-tools",
        "apps",
        "command-line tools installed outside pacman (in your home: they stay)",
        How::Info,
    );
    let mut add = |label: &str, dir: &Path, names: Vec<String>| {
        if !names.is_empty() {
            it.detail
                .push(format!("{label} ({}): {}", names.len(), listed(&names, 25)));
            it.paths.push(dir.display().to_string());
        }
    };
    let local_bin = home.join(".local/bin");
    add("~/.local/bin", &local_bin, entries(&local_bin));
    let cargo = home.join(".cargo/bin");
    add("cargo install", &cargo, entries(&cargo));
    let go = home.join("go/bin");
    add("go install", &go, entries(&go));
    let pipx = home.join(".local/share/pipx/venvs");
    add("pipx", &pipx, entries(&pipx));
    let uv = home.join(".local/share/uv/tools");
    add("uv tool", &uv, entries(&uv));
    for npm in [".npm-global/lib/node_modules", ".local/lib/node_modules"] {
        let d = home.join(npm);
        add("npm -g", &d, entries(&d));
    }
    let bun = home.join(".bun/bin");
    add("bun", &bun, entries(&bun));
    let deno = home.join(".deno/bin");
    add("deno", &deno, entries(&deno));
    // version managers: whole toolchains under home
    for (label, rel) in [
        ("nvm Node versions", ".nvm/versions/node"),
        ("pyenv Python versions", ".pyenv/versions"),
        ("rustup toolchains", ".rustup/toolchains"),
        ("conda / miniconda envs", "miniconda3/envs"),
        ("conda / anaconda envs", "anaconda3/envs"),
    ] {
        let d = home.join(rel);
        add(label, &d, entries(&d));
    }
    // pip install --user lands in ~/.local/lib/pythonX.Y/site-packages
    if let Ok(rd) = fs::read_dir(home.join(".local/lib")) {
        for e in rd.flatten() {
            let sp = e.path().join("site-packages");
            let pkgs = dist_infos(&sp);
            add(
                &format!("pip --user ({})", e.file_name().to_string_lossy()),
                &sp,
                pkgs,
            );
        }
    }
    if !it.detail.is_empty() {
        inv.items.push(it);
    }
}

/// Distribution names in a site-packages folder (`foo-1.2.dist-info` -> `foo 1.2`).
fn dist_infos(site: &Path) -> Vec<String> {
    let mut v: Vec<String> = entries(site)
        .into_iter()
        .filter_map(|n| {
            n.strip_suffix(".dist-info")
                .or_else(|| n.strip_suffix(".egg-info"))
                .map(|s| s.replacen('-', " ", 1))
        })
        .collect();
    v.sort_by_key(|s| s.to_lowercase());
    v
}

/// `Python 3.12.7, 214 packages (torch 2.8.0, …)` for a virtual environment.
pub fn venv_summary(venv: &Path) -> String {
    let cfg = fs::read_to_string(venv.join("pyvenv.cfg")).unwrap_or_default();
    let ver = cfg
        .lines()
        .find(|l| l.starts_with("version"))
        .and_then(|l| l.split('=').nth(1))
        .map(|v| v.trim().to_string())
        .unwrap_or_else(|| "?".into());
    let mut pkgs = Vec::new();
    if let Ok(rd) = fs::read_dir(venv.join("lib")) {
        for e in rd.flatten() {
            pkgs.extend(dist_infos(&e.path().join("site-packages")));
        }
    }
    let key: Vec<&String> = pkgs
        .iter()
        .filter(|p| {
            let n = p.split(' ').next().unwrap_or("").to_lowercase();
            [
                "torch",
                "torchvision",
                "xformers",
                "onnxruntime-gpu",
                "triton",
                "sageattention",
                "transformers",
                "diffusers",
            ]
            .contains(&n.as_str())
        })
        .collect();
    let mut s = format!("Python {ver}, {} packages", pkgs.len());
    if !key.is_empty() {
        s.push_str(&format!(
            " ({})",
            key.iter()
                .map(|k| k.as_str())
                .collect::<Vec<_>>()
                .join(", ")
        ));
    }
    s
}

/// `origin <url>, branch <b> @ <short>` for a git checkout.
pub fn git_summary(dir: &Path) -> Option<String> {
    if !dir.join(".git").exists() {
        return None;
    }
    let d = dir.display().to_string();
    let git = |args: &[&str]| {
        let mut a = vec!["git", "-c", "safe.directory=*", "-C", d.as_str()];
        a.extend_from_slice(args);
        run(&a)
            .map(|s| s.trim().to_string())
            .filter(|s| !s.is_empty())
    };
    let url = git(&["remote", "get-url", "origin"]).unwrap_or_else(|| "no remote".into());
    let branch = git(&["rev-parse", "--abbrev-ref", "HEAD"])
        .filter(|b| b != "HEAD")
        .map(|b| format!("branch {b}"))
        .unwrap_or_else(|| "detached".into());
    let head = git(&["rev-parse", "--short", "HEAD"]).unwrap_or_else(|| "?".into());
    let dirty = git(&["status", "--porcelain", "--untracked-files=no"]).is_some();
    Some(format!(
        "{url}, {branch} @ {head}{}",
        if dirty { " (local changes)" } else { "" }
    ))
}
