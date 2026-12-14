//! `samurai migrate export`: the encrypted bundle of small state.
//!
//! Layout: an age-encrypted tar (`--numeric-owner --xattrs --acls`) holding `manifest.json` and
//! the selected files at their absolute paths (without the leading `/`). The output file is
//! created 0600 with `create_new`; no file content and no secret path list is ever printed.
//! Files below a `--keep` path (a partition or subvolume the reinstall keeps) are listed in the
//! manifest but not copied: they are already there after the install.

use super::model::{inventory_json, jstr, How, Inventory, Item};
use super::scan;
use std::fs;
use std::io::Write;
use std::os::unix::fs::OpenOptionsExt;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};

pub const FORMAT: &str = "samurai-migrate-bundle/1";

/// Names never worth carrying inside any copied tree (regenerable caches, sockets, locks).
pub const TAR_EXCLUDES: &[&str] = &[
    "cache2",
    "Cache",
    "Code Cache",
    "GPUCache",
    "ShaderCache",
    "GrShaderCache",
    "CachedData",
    "startupCache",
    "lock",
    ".parentlock",
    "SingletonLock",
    "SingletonSocket",
    "SingletonCookie",
    "S.gpg-agent*",
];

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Encrypt {
    /// `age -p`: age asks on the terminal.
    Passphrase,
    /// `age -r <recipient>` (or `-R <file>` when the value is a readable file).
    Recipient(String),
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ExportOpts {
    pub out: PathBuf,
    pub only: Vec<String>,
    pub skip: Vec<String>,
    pub keep: Vec<String>,
    pub encrypt: Encrypt,
    pub dry_run: bool,
    /// entries left out of their items (`<item-id>:<entry>`)
    pub omit: Vec<String>,
}

/// Items the export takes: `--only` wins, else every default-on copy/keep item minus `--skip`.
pub fn select<'a>(items: &'a [Item], only: &[String], skip: &[String]) -> Vec<&'a Item> {
    let hit = |list: &[String], id: &str| {
        list.iter().any(|p| {
            id == p || id.starts_with(&format!("{p}.")) || id.starts_with(&format!("{p}-"))
        })
    };
    items
        .iter()
        .filter(|i| i.how != How::Info)
        .filter(|i| {
            if only.is_empty() {
                i.default_on
            } else {
                hit(only, &i.id)
            }
        })
        .filter(|i| !hit(skip, &i.id))
        .collect()
}

/// Under one of the kept trees (component-wise, so `/home2` is not under `/home`).
pub fn under_kept(path: &str, keep: &[String]) -> bool {
    keep.iter()
        .any(|k| Path::new(path).starts_with(Path::new(k)))
}

/// The files an item contributes to the tar (absolute paths). Keep-in-place items contribute
/// nothing: their data stays on its drive, only the manifest records it.
pub fn item_files(item: &Item, home: &Path) -> Vec<String> {
    if item.how == How::Keep {
        return Vec::new();
    }
    match item.id.as_str() {
        "apps.dotfiles" => scan::dotfile_paths(home)
            .into_iter()
            .map(|p| p.display().to_string())
            .collect(),
        "packages.explicit" | "packages.flatpak" | "services.system-enabled" => Vec::new(),
        _ => item.paths.clone(),
    }
}

pub struct Plan {
    /// (item id, files copied, files left in place because they are kept)
    pub items: Vec<(String, Vec<String>, Vec<String>)>,
}

pub fn plan(inv: &Inventory, opts: &ExportOpts, home: &Path) -> Plan {
    let items = select(&inv.items, &opts.only, &opts.skip)
        .into_iter()
        .map(|i| {
            let (kept, copied): (Vec<String>, Vec<String>) = item_files(i, home)
                .into_iter()
                .filter(|p| Path::new(p).exists() || fs::symlink_metadata(p).is_ok())
                .filter(|p| !omitted(&opts.omit, &i.id, p))
                .partition(|p| under_kept(p, &opts.keep));
            (i.id.clone(), copied, kept)
        })
        .collect();
    Plan { items }
}

/// Items about the user's own apps, units and files share one namespace for path entries: one
/// path, one decision (`apps.chat-discord:~/.config/discord` also leaves it out of
/// `apps.dotfiles`). /etc items and everything else keep their own keys.
fn user_item(id: &str) -> bool {
    ["apps.", "services.", "home."]
        .iter()
        .any(|p| id.starts_with(p))
}

/// The entry (or a directory above it) is left out of the item.
pub fn omitted(omit: &[String], id: &str, entry: &str) -> bool {
    omit.iter().any(|k| {
        let Some((kid, e)) = k.split_once(':') else {
            return false;
        };
        let same = kid == id || (e.starts_with('/') && user_item(kid) && user_item(id));
        same && (entry == e || (e.starts_with('/') && Path::new(entry).starts_with(e)))
    })
}

/// `omit` travels in the manifest so the import leaves the same entries out (units of
/// `services.system-enabled` are filtered there, they have no files).
pub fn manifest_json(
    inv: &Inventory,
    plan: &Plan,
    keep: &[String],
    omit: &[String],
    created: &str,
) -> String {
    let copied = plan
        .items
        .iter()
        .map(|(id, c, k)| {
            format!(
                "{}:{{\"copied\":[{}],\"kept\":[{}]}}",
                jstr(id),
                c.iter().map(|p| jstr(p)).collect::<Vec<_>>().join(","),
                k.iter().map(|p| jstr(p)).collect::<Vec<_>>().join(",")
            )
        })
        .collect::<Vec<_>>()
        .join(",");
    format!(
        "{{\"format\":{},\"created\":{},\"keep\":[{}],\"omit\":[{}],\"selected\":{{{copied}}},\"inventory\":{}}}\n",
        jstr(FORMAT),
        jstr(created),
        keep.iter().map(|p| jstr(p)).collect::<Vec<_>>().join(","),
        omit.iter().map(|p| jstr(p)).collect::<Vec<_>>().join(","),
        inventory_json(inv).trim_end()
    )
}

fn age_args(e: &Encrypt) -> Vec<String> {
    match e {
        Encrypt::Passphrase => vec!["-p".into()],
        Encrypt::Recipient(r) if Path::new(r).is_file() => vec!["-R".into(), r.clone()],
        Encrypt::Recipient(r) => vec!["-r".into(), r.clone()],
    }
}

fn systemctl_active(unit: &str) -> bool {
    scan::run(&["systemctl", "is-active", unit]).is_some_and(|s| s.trim() == "active")
}

/// Write the bundle. Returns the number of bytes written.
pub fn write(inv: &Inventory, plan: &Plan, opts: &ExportOpts) -> Result<u64, String> {
    if scan::run(&["age", "--version"]).is_none() {
        return Err("age is not installed (pacman -S age)".into());
    }
    let stage = PathBuf::from(format!(
        "/run/samurai-migrate-export-{}",
        std::process::id()
    ));
    fs::create_dir(&stage).map_err(|e| format!("{}: {e}", stage.display()))?;
    let _ = fs::set_permissions(&stage, std::os::unix::fs::PermissionsExt::from_mode(0o700));
    let cleanup = Cleanup(stage.clone());
    let created = scan::run(&["date", "-u", "+%Y-%m-%dT%H:%M:%SZ"]).unwrap_or_default();
    fs::write(
        stage.join("manifest.json"),
        manifest_json(inv, plan, &opts.keep, &opts.omit, created.trim()),
    )
    .map_err(|e| e.to_string())?;
    let mut list = Vec::new();
    for (_, copied, _) in &plan.items {
        for p in copied {
            list.extend_from_slice(p.trim_start_matches('/').as_bytes());
            list.push(0);
        }
    }
    fs::write(stage.join("files.list"), &list).map_err(|e| e.to_string())?;
    let excl: String = TAR_EXCLUDES.iter().map(|e| format!("{e}\n")).collect();
    fs::write(stage.join("exclude.list"), excl).map_err(|e| e.to_string())?;

    // tailscaled rewrites its state while it runs: stop it for a consistent copy
    let ts = plan
        .items
        .iter()
        .any(|(id, c, _)| id == "identity.tailscale" && !c.is_empty())
        && systemctl_active("tailscaled.service");
    if ts {
        scan::run(&["systemctl", "stop", "tailscaled.service"]);
    }
    let out = fs::OpenOptions::new()
        .write(true)
        .create_new(true)
        .mode(0o600)
        .open(&opts.out)
        .map_err(|e| format!("{}: {e}", opts.out.display()));
    let result = out.and_then(|out| {
        let st = stage.display().to_string();
        let mut tar = Command::new("tar")
            .args([
                "--create",
                "--file=-",
                "--numeric-owner",
                "--xattrs",
                "--xattrs-include=*",
                "--acls",
            ])
            .args([
                "--ignore-failed-read",
                "--warning=no-file-changed",
                "--warning=no-file-removed",
            ])
            .arg(format!("--exclude-from={st}/exclude.list"))
            .args([
                "-C",
                &st,
                "manifest.json",
                "-C",
                "/",
                "--null",
                "--verbatim-files-from",
            ])
            .arg(format!("--files-from={st}/files.list"))
            .stdout(Stdio::piped())
            .stderr(Stdio::null())
            .spawn()
            .map_err(|e| format!("tar: {e}"))?;
        let age = Command::new("age")
            .args(age_args(&opts.encrypt))
            .stdin(tar.stdout.take().ok_or("tar: no stdout")?)
            .stdout(out)
            .status()
            .map_err(|e| format!("age: {e}"))?;
        let trc = tar.wait().map_err(|e| e.to_string())?;
        // tar exits 1 when a file changed while it was read; that is not fatal here
        if !age.success() || trc.code().unwrap_or(2) > 1 {
            return Err(format!("bundle failed (tar {trc}, age {age})"));
        }
        Ok(fs::metadata(&opts.out).map(|m| m.len()).unwrap_or(0))
    });
    if ts {
        scan::run(&["systemctl", "start", "tailscaled.service"]);
    }
    if result.is_err() {
        let _ = fs::remove_file(&opts.out);
    }
    drop(cleanup);
    result
}

struct Cleanup(PathBuf);
impl Drop for Cleanup {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

pub fn render_plan(plan: &Plan, inv: &Inventory) -> String {
    let mut o = String::new();
    for (id, copied, kept) in &plan.items {
        let secret = inv.items.iter().any(|i| &i.id == id && i.secret);
        let bytes: u64 = copied
            .iter()
            .filter_map(|p| scan::du(&[Path::new(p)]))
            .sum();
        o.push_str(&format!(
            "  {:<34} {:>4} path(s) {:>10}{}{}\n",
            id,
            copied.len(),
            super::parse::human(bytes),
            if secret { "  🔒 secret" } else { "" },
            if kept.is_empty() {
                String::new()
            } else {
                format!("  ({} on kept drives, not copied)", kept.len())
            }
        ));
    }
    o
}

/// Make the export's stdout honest: it only names ids and counts.
pub fn summary_line(bytes: u64, out: &Path) -> String {
    let mut s = Vec::new();
    let _ = writeln!(
        s,
        "bundle written: {} ({}), mode 0600",
        out.display(),
        super::parse::human(bytes)
    );
    String::from_utf8_lossy(&s).into_owned()
}
