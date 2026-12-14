//! Per-part selection: the pieces of every item that can be ticked separately (a browser profile,
//! a ComfyUI model folder, a user unit, one ssh key, one font). A scan fills `Item::parts`;
//! the omit list names a left-out piece `<item-id>:<entry>` (entry = path or name).
//!
//! What a tick means (docs/MIGRATION.md "Parts"):
//! - `Copy` items: an unticked piece is not copied into the bundle / not imported.
//! - `Keep` items (Steam, ComfyUI, containers, CLI tools): the files never move; an unticked piece
//!   is left out of the plan: not registered, its service not carried, named in the report.
//! - Path entries of `apps.*`, `services.*` and `home.*` items share one namespace (`bundle::omitted`).

use std::fs;
use std::path::{Path, PathBuf};

use super::model::{How, Inventory, Item, Part};
use super::scan::{du, run, unit_summary, Ctx};

/// Sorted children of a directory (hidden ones included); empty when unreadable.
pub fn kids(dir: &Path) -> Vec<PathBuf> {
    let mut v: Vec<PathBuf> = fs::read_dir(dir)
        .map(|rd| rd.flatten().map(|e| e.path()).collect())
        .unwrap_or_default();
    v.sort();
    v
}

pub fn fname(p: &Path) -> String {
    p.file_name()
        .unwrap_or_default()
        .to_string_lossy()
        .into_owned()
}

/// `~/rel` for a path in the home, else the path.
pub fn tilde(home: &Path, p: &Path) -> String {
    p.strip_prefix(home)
        .map(|r| format!("~/{}", r.display()))
        .unwrap_or_else(|_| p.display().to_string())
}

/// File size at no cost; a directory is measured with `du` only when sizes are on.
pub fn size_of(p: &Path, sizes: bool) -> Option<u64> {
    match fs::symlink_metadata(p) {
        Ok(m) if !m.is_dir() => Some(m.len()),
        Ok(_) => sizes.then(|| du(&[p])).flatten(),
        Err(_) => None,
    }
}

fn total(parts: &[Part]) -> Option<u64> {
    let known: Vec<u64> = parts.iter().filter_map(|p| p.bytes).collect();
    (!known.is_empty()).then(|| known.iter().sum())
}

/// One part per child of `dir` (skipping the names in `skip`).
pub fn child_parts(ctx: &Ctx, dir: &Path, group: &str, skip: &dyn Fn(&str) -> bool) -> Vec<Part> {
    kids(dir)
        .into_iter()
        .filter(|p| !skip(&fname(p)))
        .map(|p| Part::new(p.display().to_string(), fname(&p), group).sized(size_of(&p, ctx.sizes)))
        .collect()
}

// ---------------------------------------------------------------- dotfiles

/// Advice for ~/.config entries that override Samurai's audio or session setup.
pub fn home_advice(rel: &str) -> Option<&'static str> {
    super::conflicts::HOME_RULES
        .iter()
        .find(|(r, ..)| *r == rel)
        .map(|(_, _, _, advice)| *advice)
}

/// `apps.dotfiles`: every child of ~/.config and ~/.local/share it carries, one part each.
pub fn dotfile_parts(ctx: &Ctx, paths: &[PathBuf]) -> Vec<Part> {
    paths
        .iter()
        .map(|p| {
            let rel = p
                .strip_prefix(&ctx.home)
                .map(|r| r.display().to_string())
                .unwrap_or_default();
            let group = if rel.starts_with(".local/share") {
                "~/.local/share"
            } else {
                "~/.config"
            };
            let mut part = Part::new(p.display().to_string(), format!("~/{rel}"), group)
                .sized(size_of(p, ctx.sizes));
            if let Some(a) = home_advice(&rel) {
                part = part.note(format!(
                    "{a}. Your home is kept whole on an in-place install, so unticking it only matters for a bundle"
                ));
            }
            part
        })
        .collect()
}

// ---------------------------------------------------------------- units

/// Parts for unit files and drop-in folders (+ enablement links): one per file.
pub fn unit_parts(ctx: &Ctx, files: &[PathBuf]) -> Vec<Part> {
    files
        .iter()
        .map(|p| {
            let n = fname(p);
            let group = if p.is_dir() {
                "overrides (drop-ins)"
            } else if n.ends_with(".timer") {
                "timers"
            } else if n.ends_with(".service") {
                "services"
            } else {
                "sockets, paths, mounts, targets"
            };
            Part::new(p.display().to_string(), unit_summary(p), group).sized(size_of(p, ctx.sizes))
        })
        .collect()
}

/// `*.wants/` links of a user unit directory: what is enabled at login.
pub fn wants_links(udir: &Path) -> Vec<Part> {
    let mut v = Vec::new();
    for d in kids(udir)
        .into_iter()
        .filter(|d| fname(d).ends_with(".wants") && d.is_dir())
    {
        for l in kids(&d) {
            v.push(
                Part::new(
                    l.display().to_string(),
                    format!("{} ({})", fname(&l), fname(&d).trim_end_matches(".wants")),
                    "enabled at login",
                )
                .sized(None),
            );
        }
    }
    v
}

// ---------------------------------------------------------------- new items

/// `[Desktop Entry]` Name= of a .desktop file.
fn desktop_name(p: &Path) -> Option<String> {
    fs::read_to_string(p).ok()?.lines().find_map(|l| {
        l.strip_prefix("Name=")
            .map(|n| n.trim().to_string())
            .filter(|n| !n.is_empty())
    })
}

fn parts_item(id: &str, label: &str, parts: Vec<Part>) -> Option<Item> {
    if parts.is_empty() {
        return None;
    }
    let mut it = Item::new(id, "apps", label, How::Copy);
    it.bytes = total(&parts);
    it.set_parts(parts);
    Some(it)
}

pub fn fonts(ctx: &Ctx) -> Option<Item> {
    let mut parts = Vec::new();
    for rel in [".local/share/fonts", ".fonts"] {
        let d = ctx.home.join(rel);
        parts.extend(child_parts(ctx, &d, &format!("~/{rel}"), &|_| false));
    }
    parts_item("apps.fonts", "your fonts", parts)
}

/// Icon, cursor, colour, window and Plasma themes, one part per theme.
pub fn themes(ctx: &Ctx) -> Option<Item> {
    let mut parts = Vec::new();
    for rel in [
        ".local/share/icons",
        ".icons",
        ".local/share/themes",
        ".themes",
        ".local/share/color-schemes",
        ".local/share/aurorae/themes",
        ".local/share/plasma/desktoptheme",
        ".local/share/plasma/look-and-feel",
    ] {
        let d = ctx.home.join(rel);
        parts.extend(child_parts(ctx, &d, &format!("~/{rel}"), &|_| false));
    }
    parts_item(
        "apps.themes",
        "your themes, icons, cursors and colour schemes",
        parts,
    )
}

pub fn autostart(ctx: &Ctx) -> Option<Item> {
    let dir = ctx.home.join(".config/autostart");
    let parts: Vec<Part> = kids(&dir)
        .into_iter()
        .map(|p| {
            let n = fname(&p);
            let label = match desktop_name(&p) {
                Some(name) => format!("{name} ({n})"),
                None => n,
            };
            Part::new(p.display().to_string(), label, "start at login")
                .sized(size_of(&p, ctx.sizes))
        })
        .collect();
    parts_item(
        "apps.autostart",
        "programs started at login (autostart)",
        parts,
    )
}

/// cron: /etc/crontab, /etc/cron.d, the users' spool files, and `crontab -l` of this user.
pub fn cron(_ctx: &Ctx) -> Option<Item> {
    let mut parts = Vec::new();
    let one = |p: &Path, group: &str, parts: &mut Vec<Part>| {
        if fs::symlink_metadata(p).is_ok() {
            parts.push(
                Part::new(p.display().to_string(), p.display().to_string(), group)
                    .sized(size_of(p, false)),
            );
        }
    };
    one(Path::new("/etc/crontab"), "system cron", &mut parts);
    for f in kids(Path::new("/etc/cron.d")) {
        // cronie's own hourly job comes with the package
        if fname(&f) != "0hourly" {
            one(&f, "system cron", &mut parts);
        }
    }
    for f in kids(Path::new("/var/spool/cron")) {
        one(&f, "user crontabs", &mut parts);
    }
    let own = run(&["crontab", "-l"]).unwrap_or_default();
    if parts.is_empty() && own.trim().is_empty() {
        return None;
    }
    let mut it = Item::new(
        "services.cron",
        "services",
        "cron jobs (system and user crontabs)",
        How::Copy,
    );
    it.set_parts(parts);
    it.detail = own
        .lines()
        .filter(|l| !l.trim().is_empty() && !l.starts_with('#'))
        .map(|l| format!("crontab -l: {l}"))
        .collect();
    Some(it)
}

// ---------------------------------------------------------------- refined existing items

/// Browser profile folders and the browser-wide files, as parts.
pub fn browser_parts(ctx: &Ctx, dir: &Path) -> Vec<Part> {
    kids(dir)
        .into_iter()
        .map(|p| {
            let profile =
                p.is_dir() && (p.join("prefs.js").exists() || p.join("Preferences").exists());
            let group = if profile {
                "profiles"
            } else {
                "browser-wide files"
            };
            Part::new(p.display().to_string(), fname(&p), group).sized(size_of(&p, ctx.sizes))
        })
        .collect()
}

/// Connection files of NetworkManager: name and type only; no secret line is ever read.
pub fn nm_parts(dir: &Path) -> Vec<Part> {
    kids(dir)
        .into_iter()
        .filter(|p| p.is_file())
        .map(|p| {
            let text = fs::read_to_string(&p).unwrap_or_default();
            let get = |k: &str| {
                text.lines()
                    .find_map(|l| l.strip_prefix(k))
                    .map(|v| v.trim().to_string())
            };
            let id = get("id=").unwrap_or_else(|| fname(&p));
            let ty = get("type=").unwrap_or_else(|| "other".into());
            let ty = match ty.as_str() {
                "802-11-wireless" => "Wi-Fi",
                "802-3-ethernet" => "wired",
                "vpn" | "wireguard" | "openvpn" => "VPN",
                _ => "other",
            };
            Part::new(p.display().to_string(), id, ty).sized(size_of(&p, false))
        })
        .collect()
}

/// ~/.ssh: one part per file; key pairs name their fingerprint.
pub fn ssh_parts(dir: &Path, fingerprint: &dyn Fn(&Path) -> String) -> Vec<Part> {
    kids(dir)
        .into_iter()
        .map(|p| {
            let n = fname(&p);
            let (group, label) = if n.ends_with(".pub") {
                ("public keys", format!("{n} {}", fingerprint(&p)))
            } else if n == "config" || n == "authorized_keys" || n.starts_with("config.") {
                ("config and access", n)
            } else if n.starts_with("known_hosts") {
                ("known hosts", n)
            } else if p.is_dir() {
                ("other", n)
            } else {
                ("private keys", n)
            };
            Part::new(p.display().to_string(), label.trim().to_string(), group)
                .sized(size_of(&p, false))
        })
        .collect()
}

/// ~/.gnupg: keys, trust, config; sockets and lock files are never carried.
pub fn gnupg_parts(ctx: &Ctx, dir: &Path) -> Vec<Part> {
    kids(dir)
        .into_iter()
        .filter(|p| {
            let n = fname(p);
            !(n.starts_with("S.") || n.ends_with(".lock") || n.starts_with(".#"))
        })
        .map(|p| {
            let n = fname(&p);
            let group = match n.as_str() {
                "private-keys-v1.d" | "secring.gpg" => "private keys",
                "pubring.kbx" | "pubring.gpg" | "openpgp-revocs.d" => {
                    "public keyring and revocation"
                }
                "trustdb.gpg" => "trust",
                _ if n.ends_with(".conf") => "config",
                _ => "other",
            };
            Part::new(p.display().to_string(), n, group).sized(size_of(&p, ctx.sizes))
        })
        .collect()
}

/// libvirt: VM definitions, networks and autostart links; the disk images stay out.
pub fn libvirt_parts(ctx: &Ctx) -> Vec<Part> {
    let mut v = Vec::new();
    let qemu = Path::new("/etc/libvirt/qemu");
    for p in kids(qemu) {
        let n = fname(&p);
        if p.is_dir() {
            for c in kids(&p) {
                v.push(
                    Part::new(c.display().to_string(), format!("{n}/{}", fname(&c)), &n)
                        .sized(size_of(&c, false)),
                );
            }
        } else {
            v.push(
                Part::new(p.display().to_string(), n, "VM definitions").sized(size_of(&p, false)),
            );
        }
    }
    for p in kids(Path::new("/var/lib/libvirt")) {
        let n = fname(&p);
        // disk images are big and stay where they are ("disks stay where they are")
        if n != "images" {
            v.push(
                Part::new(
                    p.display().to_string(),
                    format!("/var/lib/libvirt/{n}"),
                    "VM state",
                )
                .sized(size_of(&p, ctx.sizes)),
            );
        }
    }
    v
}

/// Flatpak apps (`id installation` lines): one part per app, grouped by installation.
pub fn flatpak_parts(lines: &[String]) -> Vec<Part> {
    lines
        .iter()
        .filter_map(|l| {
            let mut w = l.split_whitespace();
            let id = w.next()?;
            let inst = w.next().unwrap_or("system");
            Some(Part::new(id, id, &format!("{inst} installation")))
        })
        .collect()
}

/// Docker/Podman: one part per container (`name image state`).
pub fn container_parts(lines: &[String]) -> Vec<Part> {
    lines
        .iter()
        .filter_map(|l| {
            let mut w = l.split_whitespace();
            let name = w.next()?;
            let rest: Vec<&str> = w.collect();
            Some(Part::new(
                name,
                format!("{name} ({})", rest.join(", ")),
                "containers",
            ))
        })
        .collect()
}

/// Steam libraries (group "libraries") and the games in each (group = the library).
pub fn steam_parts(libs: &[String], read: &dyn Fn(&Path) -> String) -> Vec<Part> {
    let mut v = Vec::new();
    for lib in libs {
        let apps = Path::new(lib).join("steamapps");
        v.push(Part::new(lib.clone(), lib.clone(), "libraries"));
        let mut manifests: Vec<PathBuf> = kids(&apps)
            .into_iter()
            .filter(|p| {
                let n = fname(p);
                n.starts_with("appmanifest_") && n.ends_with(".acf")
            })
            .collect();
        manifests.sort();
        for m in manifests {
            let text = read(&m);
            let name = super::parse::acf_field(&text, "name")
                .map(str::to_string)
                .unwrap_or_else(|| fname(&m));
            let dir = super::parse::acf_field(&text, "installdir").unwrap_or_default();
            if dir.is_empty() {
                continue;
            }
            let bytes = super::parse::acf_field(&text, "SizeOnDisk").and_then(|s| s.parse().ok());
            v.push(
                Part::new(
                    apps.join("common").join(dir).display().to_string(),
                    name,
                    &format!("games in {lib}"),
                )
                .sized(bytes),
            );
        }
    }
    v
}

/// ComfyUI: folder, Python environments, config, models, custom nodes, services.
/// Only `models/` and `custom_nodes/` are listed: `user/`, `input/`, `output/`, `temp/` never.
pub fn comfy_parts(ctx: &Ctx, dir: &Path, venvs: &[PathBuf], services: &[PathBuf]) -> Vec<Part> {
    let mut v = vec![Part::new(
        dir.display().to_string(),
        format!(
            "{} (the whole folder: code, git checkout and everything below)",
            dir.display()
        ),
        "install folder",
    )];
    for venv in venvs {
        let label = format!("{}: {}", fname(venv), super::apps::venv_summary(venv));
        v.push(
            Part::new(venv.display().to_string(), label, "Python environment")
                .note(venv.display().to_string()),
        );
    }
    let yaml = dir.join("extra_model_paths.yaml");
    if yaml.is_file() {
        v.push(Part::new(
            yaml.display().to_string(),
            "extra_model_paths.yaml",
            "config",
        ));
    }
    for m in kids(&dir.join("models")).into_iter().filter(|p| p.is_dir()) {
        v.push(
            Part::new(
                m.display().to_string(),
                format!("models/{}", fname(&m)),
                "models",
            )
            .sized(size_of(&m, ctx.sizes)),
        );
    }
    for n in kids(&dir.join("custom_nodes")).into_iter().filter(|p| {
        let n = fname(p);
        p.is_dir() && !n.starts_with('.') && n != "__pycache__"
    }) {
        v.push(
            Part::new(n.display().to_string(), fname(&n), "custom nodes")
                .sized(size_of(&n, ctx.sizes)),
        );
    }
    for u in services {
        v.push(Part::new(
            u.display().to_string(),
            unit_summary(u),
            "service",
        ));
    }
    v
}

// ---------------------------------------------------------------- the post-pass

/// A part for an /etc path or unit name: group = the conflict area (audio, network…) or a plain
/// bucket; note = why it is flagged.
fn etc_part(entry: &str, item: &str) -> Part {
    match super::conflicts::classify(item, entry) {
        Some(f) => {
            Part::new(entry, entry, f.area).note(format!("{}: {}", f.level.as_str(), f.reason))
        }
        None => Part::new(
            entry,
            entry,
            if item == "services.system-enabled" {
                "other services"
            } else {
                "other /etc files"
            },
        ),
    }
}

fn item_mut<'a>(inv: &'a mut Inventory, id: &str) -> Option<&'a mut Item> {
    inv.items.iter_mut().find(|i| i.id == id)
}

/// Files nothing owns: one tick per path. Run after the leftover items exist (the scan adds them
/// after `enrich`).
pub fn leftover_parts(inv: &mut Inventory) {
    // "other /etc files" are judged like modified ones
    for it in inv
        .items
        .iter_mut()
        .filter(|i| i.id.starts_with("leftover.") && i.how == super::model::How::Copy)
        .filter(|i| i.paths.len() > 1)
    {
        let id = it.id.clone();
        let group = if id == "leftover.etc" {
            "other /etc files".to_string()
        } else {
            it.label.clone()
        };
        let parts = it
            .paths
            .iter()
            .map(|p| match super::conflicts::classify(&id, p) {
                Some(f) => Part::new(p.as_str(), p.as_str(), f.area).note(format!(
                    "{}: {}",
                    f.level.as_str(),
                    f.reason
                )),
                None => Part::new(p.as_str(), p.as_str(), &group),
            })
            .collect();
        it.set_parts(parts);
    }
}

/// Add the parts of the items the scan built whole, and the new part-only items.
pub fn enrich(ctx: &Ctx, inv: &mut Inventory) {
    let udir = ctx.home.join(".config/systemd/user");
    if let Some(it) = item_mut(inv, "services.user-custom") {
        let files: Vec<PathBuf> = it.paths.iter().map(PathBuf::from).collect();
        let mut parts = unit_parts(ctx, &files);
        parts.extend(wants_links(&udir));
        // everything else directly in the folder that is neither a unit nor a *.wants dir
        let known: Vec<String> = files.iter().map(|p| p.display().to_string()).collect();
        for p in kids(&udir) {
            let n = fname(&p);
            if !known.contains(&p.display().to_string()) && !n.ends_with(".wants") {
                parts.push(
                    Part::new(p.display().to_string(), n, "other files").sized(size_of(&p, false)),
                );
            }
        }
        it.set_parts(parts);
    }
    if let Some(it) = item_mut(inv, "services.system-custom") {
        let files: Vec<PathBuf> = it.paths.iter().map(PathBuf::from).collect();
        let parts = unit_parts(ctx, &files);
        it.set_parts(parts);
    }
    // one tick per modified /etc file, filed by what it configures; per enabled unit likewise
    if let Some(it) = item_mut(inv, "config.etc-modified") {
        let parts = it
            .paths
            .iter()
            .map(|p| etc_part(p, "config.etc-modified"))
            .collect();
        it.set_parts(parts);
    }
    if let Some(it) = item_mut(inv, "services.system-enabled") {
        let parts = it
            .detail
            .iter()
            .map(|u| etc_part(u, "services.system-enabled"))
            .collect();
        it.set_parts(parts);
    }
    if let Some(it) = item_mut(inv, "config.networkmanager") {
        it.set_parts(nm_parts(Path::new(
            "/etc/NetworkManager/system-connections",
        )));
    }
    if let Some(it) = item_mut(inv, "identity.user-ssh") {
        let dir = ctx.home.join(".ssh");
        let fp = |p: &Path| {
            run(&["ssh-keygen", "-lf", &p.display().to_string()])
                .map(|s| s.trim().to_string())
                .unwrap_or_default()
        };
        it.set_parts(ssh_parts(&dir, &fp));
    }
    if let Some(it) = item_mut(inv, "identity.gnupg") {
        it.set_parts(gnupg_parts(ctx, &ctx.home.join(".gnupg")));
    }
    for (id, rel, group) in [
        ("identity.keyring", ".local/share/keyrings", "keyring files"),
        ("identity.kwallet", ".local/share/kwalletd", "wallet files"),
        (
            "identity.password-store",
            ".password-store",
            "password store",
        ),
    ] {
        if let Some(it) = item_mut(inv, id) {
            it.set_parts(child_parts(ctx, &ctx.home.join(rel), group, &|n| {
                n == ".git"
            }));
        }
    }
    if let Some(it) = item_mut(inv, "services.libvirt") {
        it.set_parts(libvirt_parts(ctx));
    }
    // firewall rule files: one tick each, so a conflicting ufw/nftables file can go alone
    if let Some(it) = item_mut(inv, "config.firewall") {
        let parts: Vec<Part> = it
            .paths
            .iter()
            .map(|p| etc_part(p, "config.firewall"))
            .collect();
        if parts.len() > 1 {
            it.set_parts(parts);
        }
    }
    for it in inv
        .items
        .iter_mut()
        .filter(|i| i.id.starts_with("apps.browser-"))
    {
        if let Some(dir) = it.paths.first().map(PathBuf::from) {
            it.set_parts(browser_parts(ctx, &dir));
        }
    }
    if let Some(it) = item_mut(inv, "packages.flatpak") {
        it.set_parts(flatpak_parts(&it.detail.clone()));
    }
    for id in ["services.docker", "services.podman"] {
        if let Some(it) = item_mut(inv, id) {
            let names: Vec<String> = it
                .detail
                .iter()
                .filter(|d| !d.starts_with("containers not listable"))
                .cloned()
                .collect();
            it.set_parts(container_parts(&names));
        }
    }
    for it in [fonts(ctx), themes(ctx), autostart(ctx), cron(ctx)]
        .into_iter()
        .flatten()
    {
        inv.items.push(it);
    }
}
