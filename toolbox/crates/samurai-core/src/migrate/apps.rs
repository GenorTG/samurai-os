//! Scan details that make the wizard's list specific: chat apps and their logins, command-line
//! tools installed outside the package manager, Python environments and git checkouts.
//! Every app is its own item and every folder or tool inside it a separately tickable part.
//! Chat apps are `Copy` (their folders leave `apps.dotfiles`: one owner each); CLI tools are
//! `Keep`: they live in the kept home, a tick only decides whether the plan lists them.

use std::fs;
use std::path::Path;

use super::model::{How, Inventory, Item, Part};
use super::scan::{du, run};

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
        "Thunderbird (Flatpak)",
        &[".var/app/org.mozilla.Thunderbird"],
    ),
    ("KDE Connect", &[".config/kdeconnect"]),
    ("Beeper", &[".config/Beeper"]),
    ("Ferdium", &[".config/Ferdium"]),
];

/// Folders (relative to home) that chat apps own: `apps.dotfiles` leaves them to their items.
pub fn chat_rels() -> Vec<&'static str> {
    CHAT.iter().flat_map(|(_, r)| r.iter().copied()).collect()
}

fn slug(s: &str) -> String {
    let mut o = String::new();
    for c in s.chars() {
        if c.is_ascii_alphanumeric() {
            o.push(c.to_ascii_lowercase());
        } else if !o.ends_with('-') && !o.is_empty() {
            o.push('-');
        }
    }
    o.trim_end_matches('-').to_string()
}

fn size_of_path(p: &Path, sizes: bool) -> Option<u64> {
    match fs::symlink_metadata(p) {
        Ok(m) if !m.is_dir() => Some(m.len()),
        Ok(_) => sizes.then(|| du(&[p])).flatten(),
        Err(_) => None,
    }
}

pub fn chat_apps(home: &Path, sizes: bool, inv: &mut Inventory) {
    for (label, rels) in CHAT {
        let found: Vec<std::path::PathBuf> = rels
            .iter()
            .map(|r| home.join(r))
            .filter(|p| p.is_dir())
            .collect();
        if found.is_empty() {
            continue;
        }
        let mut it = Item::new(
            &format!("apps.chat-{}", slug(label)),
            "apps",
            format!("{label}: login, settings and chat data"),
            How::Copy,
        );
        it.secret = true;
        let parts: Vec<Part> = found
            .iter()
            .map(|p| {
                let flat = p.components().any(|c| c.as_os_str() == ".var");
                Part::new(
                    p.display().to_string(),
                    format!("~/{}", p.strip_prefix(home).unwrap_or(p).display()),
                    if flat { "Flatpak data" } else { "app data" },
                )
                .sized(size_of_path(p, sizes))
            })
            .collect();
        it.bytes = sizes.then(|| parts.iter().filter_map(|p| p.bytes).sum());
        it.set_parts(parts);
        it.detail.push(
            "a login that keeps its key in KWallet / GNOME keyring needs identity.kwallet or identity.keyring ticked"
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

pub fn cli_tools(home: &Path, sizes: bool, inv: &mut Inventory) {
    // one item per source; its tools (or environments, or toolchains) are the parts
    let mut add = |label: &str, dir: &Path, names: Vec<String>, is_path: bool| {
        if names.is_empty() {
            return;
        }
        let mut it = Item::new(
            &format!("apps.cli-{}", slug(label)),
            "apps",
            format!(
                "{label}: {} tool(s) outside pacman (in your home, they stay)",
                names.len()
            ),
            How::Keep,
        );
        it.paths.push(dir.display().to_string());
        let parts: Vec<Part> = names
            .iter()
            .map(|n| {
                let name = n.split(' ').next().unwrap_or(n);
                if is_path {
                    let p = dir.join(n);
                    Part::new(p.display().to_string(), n.clone(), "tools")
                        .sized(size_of_path(&p, sizes))
                } else {
                    Part::new(format!("pip:{name}"), n.clone(), "packages")
                }
            })
            .collect();
        it.parts = parts;
        inv.items.push(it);
    };
    let local_bin = home.join(".local/bin");
    add("~/.local/bin", &local_bin, entries(&local_bin), true);
    let cargo = home.join(".cargo/bin");
    add("cargo install", &cargo, entries(&cargo), true);
    let go = home.join("go/bin");
    add("go install", &go, entries(&go), true);
    let pipx = home.join(".local/share/pipx/venvs");
    add("pipx", &pipx, entries(&pipx), true);
    let uv = home.join(".local/share/uv/tools");
    add("uv tool", &uv, entries(&uv), true);
    for npm in [".npm-global/lib/node_modules", ".local/lib/node_modules"] {
        let d = home.join(npm);
        add("npm -g", &d, entries(&d), true);
    }
    let bun = home.join(".bun/bin");
    add("bun", &bun, entries(&bun), true);
    let deno = home.join(".deno/bin");
    add("deno", &deno, entries(&deno), true);
    // version managers: whole toolchains under home
    for (label, rel) in [
        ("nvm Node versions", ".nvm/versions/node"),
        ("pyenv Python versions", ".pyenv/versions"),
        ("rustup toolchains", ".rustup/toolchains"),
        ("conda / miniconda envs", "miniconda3/envs"),
        ("conda / anaconda envs", "anaconda3/envs"),
    ] {
        let d = home.join(rel);
        add(label, &d, entries(&d), true);
    }
    // pip install --user lands in ~/.local/lib/pythonX.Y/site-packages
    if let Ok(rd) = fs::read_dir(home.join(".local/lib")) {
        let mut dirs: Vec<_> = rd.flatten().collect();
        dirs.sort_by_key(|e| e.file_name());
        for e in dirs {
            let sp = e.path().join("site-packages");
            let pkgs = dist_infos(&sp);
            add(
                &format!("pip --user ({})", e.file_name().to_string_lossy()),
                &sp,
                pkgs,
                false,
            );
        }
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
