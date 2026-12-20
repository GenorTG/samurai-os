//! `samurai migrate import`: apply a bundle to this system (or to an installed target with
//! `--root`), item by item, idempotently. Every item reports `applied`, `already` or `skipped`.
//!
//! Overwrite policy: system identity (host keys, Tailscale, NetworkManager, machine-id, custom
//! units, changed /etc files) replaces what a fresh install generated, keeping the replaced file
//! as `<name>.pre-migrate`. Anything in a home directory never overwrites an existing different
//! file: a kept `/home` is newer than the bundle.

use super::bundle::FORMAT;
use super::checklist;
use super::fwcarry;
use super::homefix;
use super::pkgmap::{self, Disposition};
use super::pkgsafe;
use super::unitcheck;
use crate::security::json::{self, Json};
use std::cell::RefCell;
use std::collections::{BTreeSet, HashMap};
use std::fs;
use std::os::unix::fs::{MetadataExt, PermissionsExt};
use std::path::{Path, PathBuf};
use std::process::Command;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ImportOpts {
    pub bundle: PathBuf,
    /// age identity file; None = age asks for the passphrase on the terminal.
    pub identity: Option<PathBuf>,
    pub root: PathBuf,
    pub only: Vec<String>,
    pub skip: Vec<String>,
    pub dry_run: bool,
    /// also build AUR packages with yay as the user (live system only)
    pub aur: bool,
    /// the old system's root, mounted read-only (installer, same-disk btrfs): used instead
    /// of a bundle; `bundle` is then empty
    pub from_root: Option<PathBuf>,
    pub keep_machine_id: bool,
    /// things on kept drives the new system must not take over (`openclaw-node`)
    pub exclude: Vec<String>,
    /// entries left out of their items (`<item-id>:<entry>`)
    pub omit: Vec<String>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Outcome {
    Applied(String),
    Already(String),
    Skipped(String),
    Failed(String),
}

impl Outcome {
    pub fn word(&self) -> &'static str {
        match self {
            Outcome::Applied(_) => "applied",
            Outcome::Already(_) => "already",
            Outcome::Skipped(_) => "skipped",
            Outcome::Failed(_) => "FAILED",
        }
    }
    fn text(&self) -> &str {
        match self {
            Outcome::Applied(s)
            | Outcome::Already(s)
            | Outcome::Skipped(s)
            | Outcome::Failed(s) => s,
        }
    }
}

// ---------------------------------------------------------------- manifest access

pub struct Manifest {
    pub json: Json,
    /// entries left out (`<item-id>:<entry>`): the manifest's own list plus `import --omit`
    pub omit: Vec<String>,
}

fn texts(j: Option<&Json>) -> Vec<String> {
    match j {
        Some(Json::List(l)) => l
            .iter()
            .filter_map(|v| v.text().map(str::to_string))
            .collect(),
        _ => Vec::new(),
    }
}

impl Manifest {
    pub fn parse(text: &str) -> Result<Manifest, String> {
        let json = json::parse(text).ok_or("manifest.json is not valid JSON")?;
        if json.get("format").and_then(Json::text) != Some(FORMAT) {
            return Err(format!("not a {FORMAT} manifest"));
        }
        let omit = texts(json.get("omit"));
        Ok(Manifest { json, omit })
    }
    pub fn with_omit(mut self, extra: &[String]) -> Manifest {
        for k in extra {
            if !self.omit.contains(k) {
                self.omit.push(k.clone());
            }
        }
        self
    }
    fn keep_entries(&self, id: &str, v: Vec<String>) -> Vec<String> {
        v.into_iter()
            .filter(|e| !super::bundle::omitted(&self.omit, id, e))
            .collect()
    }
    fn inv(&self) -> Option<&Json> {
        self.json.get("inventory")
    }
    pub fn selected(&self) -> Vec<String> {
        self.json
            .get("selected")
            .map(|s| s.entries().iter().map(|(k, _)| k.clone()).collect())
            .unwrap_or_default()
    }
    pub fn copied(&self, id: &str) -> Vec<String> {
        let v = texts(
            self.json
                .get("selected")
                .and_then(|s| s.get(id))
                .and_then(|i| i.get("copied")),
        );
        self.keep_entries(id, v)
    }
    pub fn item(&self, id: &str) -> Option<&Json> {
        match self.inv()?.get("items")? {
            Json::List(l) => l
                .iter()
                .find(|i| i.get("id").and_then(Json::text) == Some(id)),
            _ => None,
        }
    }
    pub fn item_paths(&self, id: &str) -> Vec<String> {
        self.keep_entries(id, texts(self.item(id).and_then(|i| i.get("paths"))))
    }
    /// (entry, label) of the item's parts in the manifest's inventory
    pub fn parts(&self, id: &str) -> Vec<(String, String)> {
        match self.item(id).and_then(|i| i.get("parts")) {
            Some(Json::List(l)) => l
                .iter()
                .filter_map(|p| {
                    Some((
                        p.get("entry")?.text()?.to_string(),
                        p.get("label")?.text()?.to_string(),
                    ))
                })
                .collect(),
            _ => Vec::new(),
        }
    }
    /// Labels of the item's parts the user left out.
    pub fn left_out(&self, id: &str) -> Vec<String> {
        self.parts(id)
            .into_iter()
            .filter(|(e, _)| super::bundle::omitted(&self.omit, id, e))
            .map(|(_, l)| l)
            .collect()
    }
    pub fn item_detail(&self, id: &str) -> Vec<String> {
        self.keep_entries(id, texts(self.item(id).and_then(|i| i.get("detail"))))
    }
    /// (name, map kind, replacement)
    pub fn packages(&self) -> Vec<(String, String, String)> {
        match self.inv().and_then(|i| i.get("packages")) {
            Some(Json::List(l)) => l
                .iter()
                .filter_map(|p| {
                    Some((
                        p.get("name")?.text()?.to_string(),
                        p.get("map")?.text()?.to_string(),
                        p.get("with").and_then(Json::text).unwrap_or("").to_string(),
                    ))
                })
                .collect(),
            _ => Vec::new(),
        }
    }
}

// ---------------------------------------------------------------- file placement

#[derive(Debug, Default, Clone, Copy, PartialEq, Eq)]
pub struct Counts {
    pub new: usize,
    pub same: usize,
    pub replaced: usize,
    /// existing and different, left alone (home policy)
    pub kept: usize,
}

impl Counts {
    fn outcome(&self, dry: bool) -> Outcome {
        let w = if dry { "would copy" } else { "copied" };
        if self.new + self.replaced == 0 {
            let mut s = format!("{} file(s) identical", self.same);
            if self.kept > 0 {
                s.push_str(&format!(", {} newer on this system kept", self.kept));
            }
            return Outcome::Already(s);
        }
        let mut s = format!("{w} {}", self.new);
        if self.replaced > 0 {
            s.push_str(&format!(
                ", replaced {} (old kept as .pre-migrate)",
                self.replaced
            ));
        }
        s.push_str(&format!(", {} identical", self.same));
        if self.kept > 0 {
            s.push_str(&format!(", {} newer on this system kept", self.kept));
        }
        Outcome::Applied(s)
    }
}

/// Numeric ids that differ between the old system and the target for the same account name.
/// Service accounts (git, deluge, libvirt-qemu, docker's group...) get their uid/gid from the
/// installing distro, so the same name is a different number on a fresh install: a copied file
/// keeps its owner by *name*, never by the old number.
#[derive(Debug, Default, Clone, PartialEq, Eq)]
pub struct IdMap {
    pub uid: HashMap<u32, u32>,
    pub gid: HashMap<u32, u32>,
}

fn name_ids(text: &str) -> Vec<(String, u32)> {
    text.lines()
        .filter_map(|l| {
            let f: Vec<&str> = l.split(':').collect();
            Some((f.first()?.to_string(), f.get(2)?.parse().ok()?))
        })
        .collect()
}

fn id_pairs(old: &str, new: &str) -> HashMap<u32, u32> {
    let target: HashMap<String, u32> = name_ids(new).into_iter().collect();
    name_ids(old)
        .into_iter()
        .filter_map(|(n, o)| target.get(&n).filter(|t| **t != o).map(|t| (o, *t)))
        .collect()
}

/// The remap from the old system's passwd/group to the target's (same account name).
pub fn id_map(old_passwd: &str, old_group: &str, new_passwd: &str, new_group: &str) -> IdMap {
    IdMap {
        uid: id_pairs(old_passwd, new_passwd),
        gid: id_pairs(old_group, new_group),
    }
}

thread_local! {
    static IDS: RefCell<IdMap> = RefCell::new(IdMap::default());
}

fn set_ids(m: IdMap) {
    IDS.with(|c| *c.borrow_mut() = m);
}

/// (uid, gid) as the target knows them.
fn owner_of(uid: u32, gid: u32) -> (u32, u32) {
    IDS.with(|c| {
        let c = c.borrow();
        (
            c.uid.get(&uid).copied().unwrap_or(uid),
            c.gid.get(&gid).copied().unwrap_or(gid),
        )
    })
}

fn same_content(a: &Path, b: &Path) -> bool {
    match (fs::symlink_metadata(a), fs::symlink_metadata(b)) {
        (Ok(ma), Ok(mb)) => {
            if ma.file_type().is_symlink() || mb.file_type().is_symlink() {
                return fs::read_link(a).ok() == fs::read_link(b).ok();
            }
            ma.len() == mb.len()
                && ma.mode() & 0o7777 == mb.mode() & 0o7777
                && owner_of(ma.uid(), 0).0 == mb.uid()
                && fs::read(a).ok() == fs::read(b).ok()
        }
        _ => false,
    }
}

fn copy_one(src: &Path, dst: &Path) -> std::io::Result<()> {
    let m = fs::symlink_metadata(src)?;
    if let Some(parent) = dst.parent() {
        make_parents(parent)?;
    }
    let tmp = dst.with_file_name(format!(
        ".{}.migrate-tmp",
        dst.file_name().unwrap_or_default().to_string_lossy()
    ));
    let _ = fs::remove_file(&tmp);
    if m.file_type().is_symlink() {
        std::os::unix::fs::symlink(fs::read_link(src)?, &tmp)?;
    } else {
        // create with the final mode so a secret is never readable, not even for a moment
        let mut f = fs::OpenOptions::new();
        std::os::unix::fs::OpenOptionsExt::mode(&mut f, m.mode() & 0o7777);
        let mut out = f.write(true).create_new(true).open(&tmp)?;
        std::io::copy(&mut fs::File::open(src)?, &mut out)?;
        fs::set_permissions(&tmp, fs::Permissions::from_mode(m.mode() & 0o7777))?;
    }
    let (u, g) = owner_of(m.uid(), m.gid());
    let _ = std::os::unix::fs::lchown(&tmp, Some(u), Some(g));
    match fs::rename(&tmp, dst) {
        // a bind-mounted file (/etc/hostname in a container) cannot be replaced, only rewritten
        Err(e) if e.raw_os_error() == Some(16) && !m.file_type().is_symlink() => {
            let r = fs::copy(&tmp, dst).map(|_| ());
            let _ = fs::remove_file(&tmp);
            r
        }
        r => r,
    }
}

/// Create the missing directories of `dir`, each owned like its nearest existing ancestor:
/// below a home that is the user (`~/.local/share` must never become root's), elsewhere root.
pub fn make_parents(dir: &Path) -> std::io::Result<()> {
    if dir.is_dir() {
        return Ok(());
    }
    let mut missing = Vec::new();
    let mut cur = dir;
    while !cur.is_dir() {
        missing.push(cur.to_path_buf());
        cur = match cur.parent() {
            Some(p) => p,
            None => break,
        };
    }
    let owner = fs::metadata(cur)?;
    for d in missing.iter().rev() {
        fs::create_dir(d)?;
        let _ = std::os::unix::fs::lchown(d, Some(owner.uid()), Some(owner.gid()));
    }
    Ok(())
}

/// Mirror `src` (file, symlink or tree) onto `dst`.
pub fn place(
    src: &Path,
    dst: &Path,
    overwrite: bool,
    dry: bool,
    c: &mut Counts,
) -> std::io::Result<()> {
    let m = fs::symlink_metadata(src)?;
    if m.is_dir() {
        if !dry && !dst.is_dir() {
            if let Some(parent) = dst.parent() {
                make_parents(parent)?;
            }
            fs::create_dir(dst)?;
            fs::set_permissions(dst, fs::Permissions::from_mode(m.mode() & 0o7777))?;
            let (u, g) = owner_of(m.uid(), m.gid());
            let _ = std::os::unix::fs::lchown(dst, Some(u), Some(g));
        }
        let mut names: Vec<_> = fs::read_dir(src)?
            .flatten()
            .map(|e| e.file_name())
            .collect();
        names.sort();
        for n in names {
            place(&src.join(&n), &dst.join(&n), overwrite, dry, c)?;
        }
        return Ok(());
    }
    // sockets, pipes and device nodes are not data: opening a socket fails (ENXIO, qemu and
    // samba under /var/lib) and reading a pipe never returns
    if !m.is_file() && !m.file_type().is_symlink() {
        return Ok(());
    }
    if fs::symlink_metadata(dst).is_err() {
        c.new += 1;
        if !dry {
            copy_one(src, dst)?;
        }
    } else if same_content(src, dst) {
        c.same += 1;
    } else if overwrite {
        c.replaced += 1;
        if !dry {
            let bak = dst.with_file_name(format!(
                "{}.pre-migrate",
                dst.file_name().unwrap_or_default().to_string_lossy()
            ));
            if fs::symlink_metadata(&bak).is_err() {
                if fs::symlink_metadata(dst)?.file_type().is_symlink() {
                    std::os::unix::fs::symlink(fs::read_link(dst)?, &bak)?;
                } else {
                    fs::copy(dst, &bak)?;
                }
            }
            copy_one(src, dst)?;
        }
    } else {
        c.kept += 1;
    }
    Ok(())
}

fn rooted(root: &Path, abs: &str) -> PathBuf {
    root.join(abs.trim_start_matches('/'))
}

// ---------------------------------------------------------------- text merges (pure)

const SYSTEM_MOUNTS: &[&str] = &["/", "/boot", "/efi", "/boot/efi", "swap", "none", "/tmp"];

/// A spec this machine can look up: only those can be called absent. A network share, a bind
/// or FUSE source is always taken as it is.
fn lookup_spec(spec: &str) -> bool {
    ["UUID=", "PARTUUID=", "LABEL=", "PARTLABEL=", "/dev/"]
        .iter()
        .any(|p| spec.starts_with(p))
}

/// Subvolumes Samurai mounts itself: a drive the old system had there takes their place.
const OWN_SUBVOLS: &[&str] = &[
    "@home",
    "@root",
    "@srv",
    "@cache",
    "@log",
    "@tmp",
    "@docker",
    "@containers",
    "@vm",
];

fn entries(text: &str) -> impl Iterator<Item = (&str, Vec<&str>)> {
    text.lines()
        .map(|l| (l, l.split_whitespace().collect::<Vec<_>>()))
        .filter(|(l, w)| !l.trim_start().starts_with('#') && w.len() >= 3)
}

fn spec_of<'a>(text: &'a str, mount: &str) -> Option<&'a str> {
    entries(text)
        .find(|(_, w)| w[1] == mount)
        .map(|(_, w)| w[0])
}

/// `line` with `nofail` added to its options (the fourth field, `defaults` when there is none).
fn with_nofail(line: &str) -> String {
    let mut w: Vec<&str> = line.split_whitespace().collect();
    if w.len() < 4 {
        w.push("defaults");
    }
    if w[3].split(',').any(|o| o == "nofail") {
        return line.to_string();
    }
    let opts = format!("{},nofail", w[3]);
    w[3] = &opts;
    w.join(" ")
}

#[derive(Debug, Default, PartialEq, Eq)]
pub struct FstabMerge {
    /// the source's data mounts, as they are written there
    pub add: Vec<String>,
    /// mount points whose Samurai entry one of `add` replaces
    pub replace: Vec<String>,
    /// mount points of `add` whose device is not attached: carried with `nofail`
    pub absent: Vec<String>,
}

/// The data mounts of the old fstab for the new one: every entry that is not the system's own
/// (root and its boot partitions, swap, /tmp), word for word. A device that is not attached
/// (`present` is false) gets `nofail`, or the boot would stop at it.
pub fn fstab_merge(source: &str, target: &str, present: &dyn Fn(&str) -> bool) -> FstabMerge {
    let old_root = spec_of(source, "/");
    let new_root = spec_of(target, "/");
    let mut out = FstabMerge::default();
    for (line, w) in entries(source) {
        let (spec, mount) = (w[0], w[1]);
        if SYSTEM_MOUNTS.contains(&mount) || w[2] == "swap" || mount == "/dev/shm" {
            continue;
        }
        if let Some((_, have)) = entries(target).find(|(_, t)| t[1] == mount) {
            let ours = Some(have[0]) == new_root
                && have.get(3).is_some_and(|o| {
                    o.split(',').any(|o| {
                        o.strip_prefix("subvol=")
                            .is_some_and(|s| OWN_SUBVOLS.contains(&s.trim_start_matches('/')))
                    })
                });
            // a subvolume of the old root file system is what Samurai's own entry stands for
            if !ours || Some(spec) == old_root || spec == have[0] {
                continue;
            }
            out.replace.push(mount.to_string());
        }
        if lookup_spec(spec) && !present(spec) {
            out.absent.push(mount.to_string());
            out.add.push(with_nofail(line));
        } else {
            out.add.push(line.to_string());
        }
    }
    out
}

/// The target's fstab with the merge applied.
pub fn fstab_apply(target: &str, merge: &FstabMerge) -> String {
    let mut text = String::new();
    for line in target.lines() {
        let mount = line.split_whitespace().nth(1).unwrap_or("");
        if !line.trim_start().starts_with('#') && merge.replace.iter().any(|m| m == mount) {
            text.push_str("# replaced by the old system's drive: ");
        }
        text.push_str(line);
        text.push('\n');
    }
    if !merge.add.is_empty() {
        text.push_str("# data drives of the old system, added by samurai migrate import\n");
        for l in &merge.add {
            text.push_str(l);
            text.push('\n');
        }
    }
    text
}

/// A mount point as written in fstab (`\040` is a space).
fn fstab_path(mount: &str) -> String {
    mount
        .replace("\\040", " ")
        .replace("\\011", "\t")
        .replace("\\134", "\\")
}

/// crypttab lines of data volumes the target lacks. Swap and scratch volumes, and volumes the
/// old system's own mounts sit on, belong to the old layout.
pub fn crypttab_additions(
    source: &str,
    target: &str,
    old_fstab: &str,
    present: &dyn Fn(&str) -> bool,
) -> Vec<String> {
    let system: BTreeSet<&str> = entries(old_fstab)
        .filter(|(_, w)| SYSTEM_MOUNTS.contains(&w[1]) || w[2] == "swap")
        .filter_map(|(_, w)| w[0].strip_prefix("/dev/mapper/"))
        .collect();
    let have: BTreeSet<&str> = target
        .lines()
        .filter(|l| !l.trim_start().starts_with('#'))
        .filter_map(|l| l.split_whitespace().next())
        .collect();
    source
        .lines()
        .filter(|l| !l.trim_start().starts_with('#'))
        .filter_map(|l| {
            let w: Vec<&str> = l.split_whitespace().collect();
            if w.len() < 2 || system.contains(w[0]) || have.contains(w[0]) {
                return None;
            }
            let opts = w.get(3).copied().unwrap_or("");
            if opts.split(',').any(|o| o == "swap" || o == "tmp") {
                return None;
            }
            if lookup_spec(w[1]) && !present(w[1]) && !opts.split(',').any(|o| o == "nofail") {
                let key = w.get(2).copied().unwrap_or("none");
                let opts = if opts.is_empty() || opts == "-" {
                    "nofail".to_string()
                } else {
                    format!("{opts},nofail")
                };
                return Some(format!("{} {} {key} {opts}", w[0], w[1]));
            }
            Some(l.to_string())
        })
        .collect()
}

/// Container layers, images and VM disks (`leftover::STAYS`): too big to copy, and copying
/// them byte by byte would break them. `cp --reflink=always` shares their blocks with the old
/// root and keeps links, xattrs and whiteouts; the old root keeps its own.
pub const STORES: &[(&str, &[&str])] = &[
    ("services.docker", &["var/lib/docker", "var/lib/containerd"]),
    ("services.podman", &["var/lib/containers"]),
    ("services.libvirt", &["var/lib/libvirt/images"]),
];

fn share_stores(cx: &Ctx, id: &str) -> Result<String, String> {
    let Some(old) = cx.old.filter(|_| !cx.live()) else {
        return Ok("data stays in the old root".into());
    };
    let mut done = Vec::new();
    for rel in STORES
        .iter()
        .filter(|(i, _)| *i == id)
        .flat_map(|(_, d)| d.iter())
    {
        let from = old.join(rel);
        if !from.is_dir() {
            continue;
        }
        if !cx.dry {
            let to = cx.root.join(rel);
            fs::create_dir_all(&to).map_err(|e| e.to_string())?;
            let mut cmd = Command::new("cp");
            cmd.args(["-a", "--reflink=always", "--update=none", "--"])
                .arg(from.join("."))
                .arg(&to);
            run_shown(cmd).map_err(|e| {
                format!("/{rel} could not be shared ({e}); it is complete in the old root")
            })?;
        }
        done.push(format!("/{rel}"));
    }
    Ok(if done.is_empty() {
        "no data to carry".into()
    } else {
        format!(
            "{} {} (shared with the old root, no extra space)",
            if cx.dry { "would share" } else { "shared" },
            done.join(" ")
        )
    })
}

/// A colon file (`passwd`, `group`, `shadow`) as name -> line.
fn colon_map(text: &str) -> Vec<(String, String)> {
    text.lines()
        .filter(|l| l.contains(':'))
        .map(|l| (l.split(':').next().unwrap_or("").to_string(), l.to_string()))
        .collect()
}

#[derive(Debug, Default, PartialEq, Eq)]
pub struct UserMerge {
    pub passwd: String,
    pub shadow: String,
    pub group: String,
    pub notes: Vec<String>,
    pub changed: bool,
}

/// Bring the source's human users (uid 1000-59999) into the target files: same name and uid,
/// same password hash (the keyrings unlock with it), primary group and memberships in groups
/// the target has. A same-name user with another uid is reported, never renumbered.
/// System accounts (uid 1-999) that can log in or run a login shell (a `git` user with
/// git-shell, a service shell) and that the target does not have: no package will create them,
/// so the data they own would be orphaned. They get the old uid when it is free, else the
/// highest free system uid; their group likewise. Accounts the target already has are left
/// alone (the file copy maps their ownership by name). Nologin accounts belong to packages.
#[allow(clippy::too_many_arguments)]
fn carry_service_accounts(
    sp: &[(String, String)],
    ss: &[(String, String)],
    sg: &[(String, String)],
    dp: &mut Vec<(String, String)>,
    ds: &mut Vec<(String, String)>,
    dg: &mut Vec<(String, String)>,
    notes: &mut Vec<String>,
    changed: &mut bool,
) {
    let ids = |v: &[(String, String)]| -> Vec<u32> {
        v.iter()
            .filter_map(|(_, l)| l.split(':').nth(2)?.parse().ok())
            .collect()
    };
    let free = |taken: Vec<u32>, want: u32| -> u32 {
        if !taken.contains(&want) {
            return want;
        }
        (100..1000)
            .rev()
            .find(|n| !taken.contains(n))
            .unwrap_or(want)
    };
    for (name, line) in sp {
        let f: Vec<&str> = line.split(':').collect();
        let Some(uid) = f.get(2).and_then(|u| u.parse::<u32>().ok()) else {
            continue;
        };
        let shell = f.get(6).copied().unwrap_or("");
        let login = !(shell.is_empty() || shell.ends_with("/nologin") || shell.ends_with("/false"));
        if !(1..1000).contains(&uid) || !login || dp.iter().any(|(n, _)| n == name) {
            continue;
        }
        let new_uid = free(ids(dp), uid);
        // its primary group, by name
        let old_gid: u32 = f.get(3).and_then(|g| g.parse().ok()).unwrap_or(uid);
        let gname = sg
            .iter()
            .find(|(_, l)| l.split(':').nth(2).and_then(|g| g.parse::<u32>().ok()) == Some(old_gid))
            .map(|(n, _)| n.clone());
        let new_gid = match gname.as_ref().and_then(|g| dg.iter().find(|(n, _)| n == g)) {
            Some((_, l)) => l
                .split(':')
                .nth(2)
                .and_then(|g| g.parse().ok())
                .unwrap_or(new_uid),
            None => {
                let gid = free(ids(dg), old_gid);
                if let Some(g) = &gname {
                    dg.push((g.clone(), format!("{g}:x:{gid}:")));
                }
                gid
            }
        };
        let mut nf: Vec<String> = f.iter().map(|x| x.to_string()).collect();
        nf[2] = new_uid.to_string();
        nf[3] = new_gid.to_string();
        dp.push((name.clone(), nf.join(":")));
        if let Some((_, sl)) = ss.iter().find(|(n, _)| n == name) {
            ds.push((name.clone(), sl.clone()));
        }
        notes.push(format!(
            "{name}: service account added (uid {new_uid}, was {uid})"
        ));
        *changed = true;
    }
}

pub fn merge_users(src: [&str; 3], dst: [&str; 3]) -> UserMerge {
    let (sp, ss, sg) = (colon_map(src[0]), colon_map(src[1]), colon_map(src[2]));
    let (mut dp, mut ds, mut dg) = (colon_map(dst[0]), colon_map(dst[1]), colon_map(dst[2]));
    let mut notes = Vec::new();
    let mut changed = false;
    carry_service_accounts(
        &sp,
        &ss,
        &sg,
        &mut dp,
        &mut ds,
        &mut dg,
        &mut notes,
        &mut changed,
    );
    for (name, line) in &sp {
        let f: Vec<&str> = line.split(':').collect();
        let Some(uid) = f.get(2).and_then(|u| u.parse::<u32>().ok()) else {
            continue;
        };
        if !(1000..60000).contains(&uid) {
            continue;
        }
        let gid = f.get(3).copied().unwrap_or("");
        match dp.iter().find(|(n, _)| n == name) {
            Some((_, dl)) if dl.split(':').nth(2) != Some(f[2]) => {
                notes.push(format!("{name}: uid differs here, left alone"));
                continue;
            }
            Some(_) => {}
            None => {
                if let Some((other, _)) = dp.iter().find(|(_, l)| l.split(':').nth(2) == Some(f[2]))
                {
                    notes.push(format!("{name}: uid {uid} is taken by {other}, left alone"));
                    continue;
                }
                dp.push((name.clone(), line.clone()));
                notes.push(format!("{name}: added (uid {uid})"));
                changed = true;
            }
        }
        if let Some((_, sl)) = ss.iter().find(|(n, _)| n == name) {
            match ds.iter_mut().find(|(n, _)| n == name) {
                Some((_, dl)) if dl != sl => {
                    *dl = sl.clone();
                    notes.push(format!("{name}: password from the old system"));
                    changed = true;
                }
                Some(_) => {}
                None => {
                    ds.push((name.clone(), sl.clone()));
                    changed = true;
                }
            }
        }
        // primary group
        if let Some((gname, gline)) = sg.iter().find(|(_, l)| l.split(':').nth(2) == Some(gid)) {
            if !dg.iter().any(|(n, _)| n == gname)
                && !dg.iter().any(|(_, l)| l.split(':').nth(2) == Some(gid))
            {
                dg.push((gname.clone(), gline.clone()));
                changed = true;
            }
        }
        // supplementary memberships, only in groups both systems have
        for (gname, gline) in &sg {
            let members = gline.split(':').nth(3).unwrap_or("");
            if !members.split(',').any(|m| m == name) {
                continue;
            }
            if let Some((_, dl)) = dg.iter_mut().find(|(n, _)| n == gname) {
                let mut parts: Vec<String> = dl.split(':').map(str::to_string).collect();
                while parts.len() < 4 {
                    parts.push(String::new());
                }
                let mut m: Vec<String> = parts[3]
                    .split(',')
                    .filter(|s| !s.is_empty())
                    .map(str::to_string)
                    .collect();
                if !m.iter().any(|x| x == name) {
                    m.push(name.clone());
                    parts[3] = m.join(",");
                    *dl = parts.join(":");
                    changed = true;
                }
            }
        }
    }
    let join = |v: &[(String, String)]| v.iter().map(|(_, l)| format!("{l}\n")).collect::<String>();
    UserMerge {
        passwd: join(&dp),
        shadow: join(&ds),
        group: join(&dg),
        notes,
        changed,
    }
}

/// libraryfolders.vdf with `libs` registered (existing entries untouched).
pub fn vdf_add_libraries(vdf: &str, libs: &[String]) -> (String, usize) {
    let have = super::parse::steam_library_paths(vdf);
    let missing: Vec<&String> = libs.iter().filter(|l| !have.contains(l)).collect();
    if missing.is_empty() {
        return (vdf.to_string(), 0);
    }
    let next = vdf
        .lines()
        .filter_map(|l| {
            let t = l.trim();
            (t.starts_with('"') && t.ends_with('"') && t.len() > 2)
                .then(|| t.trim_matches('"').parse::<u32>().ok())
                .flatten()
        })
        .max()
        .map_or(0, |n| n + 1);
    let mut body = if vdf.trim().is_empty() {
        "\"libraryfolders\"\n{\n}\n".to_string()
    } else {
        vdf.to_string()
    };
    let close = body.rfind('}').unwrap_or(body.len());
    let mut add = String::new();
    for (k, l) in missing.iter().enumerate() {
        let n = next + k as u32;
        add.push_str(&format!(
            "\t\"{n}\"\n\t{{\n\t\t\"path\"\t\t\"{}\"\n\t\t\"label\"\t\t\"\"\n\t\t\"contentid\"\t\t\"0\"\n\t\t\"totalsize\"\t\t\"0\"\n\t\t\"apps\"\n\t\t{{\n\t\t}}\n\t}}\n",
            l.replace('\\', "\\\\")
        ));
    }
    body.insert_str(close, &add);
    (body, missing.len())
}

// ---------------------------------------------------------------- the import

/// Order matters: users before files they own, packages before enabling their units, and
/// packages before any file is copied into /etc: a copied file a package owns (openssh's
/// `sshd_config.d/99-archlinux.conf`) made pacman refuse the whole transaction ("exists in
/// filesystem", Garuda chain VM 2026-12-07). The old files then replace the package defaults.
pub const ORDER: &[&str] = &[
    "config.users",
    "packages.explicit",
    "packages.flatpak",
    "config.locale",
    "config.fstab",
    "config.etc-modified",
    "config.networkmanager",
    "config.firewall",
    "identity.ssh-host-keys",
    "identity.tailscale",
    "identity.machine-id",
    "identity.",
    "services.system-custom",
    "services.user-custom",
    "services.libvirt",
    "services.system-enabled",
    "services.",
    "apps.",
];

pub fn ordered(ids: &[String]) -> Vec<String> {
    let mut out: Vec<String> = Vec::new();
    for key in ORDER {
        for id in ids {
            let hit = if key.ends_with('.') {
                id.starts_with(key)
            } else {
                id == key
            };
            if hit && !out.contains(id) {
                out.push(id.clone());
            }
        }
    }
    for id in ids {
        if !out.contains(id) {
            out.push(id.clone());
        }
    }
    out
}

/// /etc files never taken over from another distro: identity files are merged by their own
/// items, the rest describe the old distro's boot, repositories or packaging.
pub const ETC_NEVER: &[&str] = &[
    "/etc/passwd",
    "/etc/group",
    "/etc/shadow",
    "/etc/gshadow",
    "/etc/fstab",
    "/etc/crypttab",
    "/etc/pacman.conf",
    "/etc/pacman.d/mirrorlist",
    "/etc/default/grub",
    "/etc/mkinitcpio.conf",
    "/etc/resolv.conf",
    "/etc/hostname",
    "/etc/locale.gen",
    "/etc/shells",
    "/etc/subuid",
    "/etc/subgid",
    "/etc/plymouth/plymouthd.conf",
    "/etc/sddm.conf",
    "/etc/os-release",
];

pub fn etc_takeover(path: &str) -> bool {
    !ETC_NEVER.contains(&path)
        && !path.starts_with("/etc/garuda")
        && !path.starts_with("/etc/default/grub")
        && !path.starts_with("/etc/pacman.d/")
        && !path.starts_with("/etc/mkinitcpio")
        && !path.starts_with("/etc/pam.d/")
        && !path.starts_with("/etc/security/")
}

pub struct Ctx<'a> {
    pub stage: &'a Path,
    pub root: &'a Path,
    pub m: &'a Manifest,
    pub dry: bool,
    pub aur: bool,
    /// the old system's root, when it is mounted (in-place migration)
    pub old: Option<&'a Path>,
}

impl Ctx<'_> {
    fn live(&self) -> bool {
        self.root == Path::new("/")
    }
    fn systemctl(&self, args: &[&str]) -> Option<String> {
        let mut a: Vec<String> = vec!["systemctl".into()];
        if !self.live() {
            a.push(format!("--root={}", self.root.display()));
        }
        a.extend(args.iter().map(|s| s.to_string()));
        let r: Vec<&str> = a.iter().map(String::as_str).collect();
        super::scan::run(&r)
    }
    fn files(&self, paths: &[String], overwrite: bool) -> Result<Counts, String> {
        let mut c = Counts::default();
        let rd = |b: &Path, f: &str| fs::read_to_string(b.join("etc").join(f)).unwrap_or_default();
        set_ids(id_map(
            &rd(self.stage, "passwd"),
            &rd(self.stage, "group"),
            &rd(self.root, "passwd"),
            &rd(self.root, "group"),
        ));
        for p in paths {
            let src = rooted(self.stage, p);
            if fs::symlink_metadata(&src).is_err() {
                continue;
            }
            place(&src, &rooted(self.root, p), overwrite, self.dry, &mut c)
                .map_err(|e| format!("{p}: {e}"))?;
        }
        Ok(c)
    }
}

pub fn apply_item(cx: &Ctx, id: &str) -> Outcome {
    let copied = cx.m.copied(id);
    let r = match id {
        "config.users" => users(cx),
        "config.fstab" => fstab(cx),
        "config.etc-modified" => {
            let take: Vec<String> = copied.into_iter().filter(|p| etc_takeover(p)).collect();
            cx.files(&take, true).map(|c| c.outcome(cx.dry))
        }
        "identity.tailscale" => tailscale(cx, &copied),
        "identity.ssh-host-keys" => cx.files(&copied, true).map(|c| {
            if !cx.dry && cx.live() && c.new + c.replaced > 0 {
                super::scan::run(&["systemctl", "try-reload-or-restart", "sshd.service"]);
            }
            c.outcome(cx.dry)
        }),
        "config.networkmanager" => cx.files(&copied, true).map(|c| {
            if !cx.dry && cx.live() && c.new + c.replaced > 0 {
                super::scan::run(&["nmcli", "connection", "reload"]);
            }
            c.outcome(cx.dry)
        }),
        "config.locale" | "config.firewall" | "identity.machine-id" | "services.system-custom" => {
            cx.files(&copied, true).map(|c| {
                if !cx.dry && cx.live() && id == "services.system-custom" {
                    super::scan::run(&["systemctl", "daemon-reload"]);
                }
                c.outcome(cx.dry)
            })
        }
        "services.libvirt" => cx.files(&copied, true).and_then(|c| {
            let disks = share_stores(cx, id)?;
            Ok(match c.outcome(cx.dry) {
                Outcome::Applied(t) => Outcome::Applied(format!("{t}; disks: {disks}")),
                Outcome::Already(t) => Outcome::Already(format!("{t}; disks: {disks}")),
                other => other,
            })
        }),
        "packages.explicit" => {
            let r = packages(cx);
            // Packages create groups (docker, libvirt, sambashare, ...) that did not exist when
            // config.users ran, so their memberships were skipped. The merge is idempotent:
            // run it again now that the groups exist.
            if !cx.dry {
                let _ = users(cx);
                // the same for units: a later run brings in the packages of those still waiting
                enable_pending(cx);
            }
            r
        }
        "packages.flatpak" => flatpak(cx),
        "services.system-enabled" => enable_units(cx),
        "apps.steam" => steam(cx),
        _ if id.starts_with("apps.comfyui") => comfyui(cx, id),
        // unowned files of the old root: what is missing, never over what the new system has,
        // never the old distro's boot, repository or PAM files
        _ if id.starts_with("leftover.") => {
            let take: Vec<String> = copied
                .into_iter()
                .filter(|p| !p.starts_with("/etc/") || etc_takeover(p))
                .collect();
            cx.files(&take, false).map(|c| c.outcome(cx.dry))
        }
        "services.docker" | "services.podman" => {
            share_stores(cx, id).map(|s| Outcome::Applied(format!("{s}{}", left_out_note(cx, id))))
        }
        // tools in the kept home: nothing moves, the plan names what it keeps and what it leaves out
        _ if id.starts_with("apps.cli-") => {
            let all = cx.m.parts(id).len();
            let out = cx.m.left_out(id).len();
            Ok(Outcome::Already(format!(
                "{} tool(s) stay in your home{}",
                all - out,
                left_out_note(cx, id)
            )))
        }
        // home items and everything else: copy what is missing, never overwrite newer files
        _ => cx.files(&copied, false).map(|c| c.outcome(cx.dry)),
    };
    r.unwrap_or_else(Outcome::Failed)
}

/// `; left out (n): a, b, c` for the parts of a Keep item the user ticked off (files never move).
fn left_out_note(cx: &Ctx, id: &str) -> String {
    let out = cx.m.left_out(id);
    if out.is_empty() {
        return String::new();
    }
    let shown: Vec<&str> = out.iter().take(8).map(String::as_str).collect();
    format!(
        "; left out of the plan ({}): {}{}",
        out.len(),
        shown.join(", "),
        if out.len() > 8 { ", …" } else { "" }
    )
}

fn users(cx: &Ctx) -> Result<Outcome, String> {
    let rd =
        |base: &Path, f: &str| fs::read_to_string(base.join("etc").join(f)).unwrap_or_default();
    let src = [
        rd(cx.stage, "passwd"),
        rd(cx.stage, "shadow"),
        rd(cx.stage, "group"),
    ];
    if src[0].is_empty() {
        return Ok(Outcome::Skipped("the bundle holds no /etc/passwd".into()));
    }
    let dst = [
        rd(cx.root, "passwd"),
        rd(cx.root, "shadow"),
        rd(cx.root, "group"),
    ];
    let m = merge_users([&src[0], &src[1], &src[2]], [&dst[0], &dst[1], &dst[2]]);
    if !m.changed {
        return Ok(Outcome::Already(if m.notes.is_empty() {
            "users match".into()
        } else {
            m.notes.join("; ")
        }));
    }
    if !cx.dry {
        for (f, text, mode) in [
            ("passwd", &m.passwd, 0o644),
            ("shadow", &m.shadow, 0o600),
            ("group", &m.group, 0o644),
        ] {
            let p = cx.root.join("etc").join(f);
            let tmp = p.with_extension("migrate-tmp");
            fs::write(&tmp, text).map_err(|e| e.to_string())?;
            fs::set_permissions(&tmp, fs::Permissions::from_mode(mode))
                .map_err(|e| e.to_string())?;
            fs::rename(&tmp, &p).map_err(|e| e.to_string())?;
        }
    }
    Ok(Outcome::Applied(m.notes.join("; ")))
}

fn device_present(spec: &str) -> bool {
    let by = |kind: &str, v: &str| Path::new(&format!("/dev/disk/by-{kind}/{v}")).exists();
    if let Some(v) = spec.strip_prefix("UUID=") {
        by("uuid", v.trim_matches('"'))
    } else if let Some(v) = spec.strip_prefix("PARTUUID=") {
        by("partuuid", v.trim_matches('"'))
    } else if let Some(v) = spec.strip_prefix("LABEL=") {
        by("label", v.trim_matches('"'))
    } else {
        Path::new(spec).exists()
    }
}

fn fstab(cx: &Ctx) -> Result<Outcome, String> {
    let read = |base: &Path, f: &str| fs::read_to_string(base.join("etc").join(f));
    let src = read(cx.stage, "fstab").unwrap_or_default();
    let dst = read(cx.root, "fstab").unwrap_or_default();
    let merge = fstab_merge(&src, &dst, &device_present);
    let crypt_src = read(cx.stage, "crypttab").unwrap_or_default();
    let crypt_dst = read(cx.root, "crypttab").unwrap_or_default();
    let crypt = crypttab_additions(&crypt_src, &crypt_dst, &src, &device_present);
    let note = if merge.absent.is_empty() {
        String::new()
    } else {
        format!(
            " (drive not attached, kept with nofail: {})",
            merge.absent.join(" ")
        )
    };
    if merge.add.is_empty() && crypt.is_empty() {
        return Ok(Outcome::Already(format!("data mounts present{note}")));
    }
    if !cx.dry {
        if !merge.add.is_empty() {
            fs::write(cx.root.join("etc/fstab"), fstab_apply(&dst, &merge))
                .map_err(|e| e.to_string())?;
            for l in &merge.add {
                if let Some(mp) = l.split_whitespace().nth(1) {
                    if mp.starts_with('/') {
                        let _ = fs::create_dir_all(rooted(cx.root, &fstab_path(mp)));
                    }
                }
            }
        }
        if !crypt.is_empty() {
            let mut text = crypt_dst;
            if !text.ends_with('\n') && !text.is_empty() {
                text.push('\n');
            }
            for l in &crypt {
                text.push_str(l);
                text.push('\n');
                // its key file, when it has one of its own
                if let Some(key) = l.split_whitespace().nth(2) {
                    if key.starts_with('/') && !key.starts_with("/dev/") {
                        let from = rooted(cx.stage, key);
                        if from.is_file() {
                            let mut c = Counts::default();
                            place(&from, &rooted(cx.root, key), false, false, &mut c)
                                .map_err(|e| e.to_string())?;
                        }
                    }
                }
            }
            fs::write(cx.root.join("etc/crypttab"), text).map_err(|e| e.to_string())?;
        }
        if cx.live() {
            super::scan::run(&["systemctl", "daemon-reload"]);
            super::scan::run(&["mount", "-a"]);
        }
    }
    let mps: Vec<&str> = merge
        .add
        .iter()
        .filter_map(|l| l.split_whitespace().nth(1))
        .collect();
    let locked = if crypt.is_empty() {
        String::new()
    } else {
        format!("; {} encrypted volume(s) in crypttab", crypt.len())
    };
    Ok(Outcome::Applied(format!(
        "{} {}{locked}{note}",
        if cx.dry { "would mount" } else { "mounts" },
        mps.join(" ")
    )))
}

fn tailscale(cx: &Ctx, copied: &[String]) -> Result<Outcome, String> {
    let running = cx.live()
        && !cx.dry
        && super::scan::run(&["systemctl", "is-active", "tailscaled.service"])
            .is_some_and(|s| s.trim() == "active");
    let mut c = Counts::default();
    // compare first so a running tailscaled is only stopped when the state really changes
    for p in copied {
        place(
            &rooted(cx.stage, p),
            &rooted(cx.root, p),
            true,
            true,
            &mut c,
        )
        .map_err(|e| e.to_string())?;
    }
    if c.new + c.replaced == 0 || cx.dry {
        return Ok(c.outcome(cx.dry));
    }
    if running {
        super::scan::run(&["systemctl", "stop", "tailscaled.service"]);
    }
    let r = cx.files(copied, true);
    if running {
        super::scan::run(&["systemctl", "start", "tailscaled.service"]);
    }
    r.map(|c| c.outcome(false))
}

fn pacman(cx: &Ctx, args: &[&str]) -> Option<String> {
    let mut a: Vec<String> = vec!["pacman".into()];
    if !cx.live() {
        a.push(format!("--sysroot={}", cx.root.display()));
    }
    a.extend(args.iter().map(|s| s.to_string()));
    let r: Vec<&str> = a.iter().map(String::as_str).collect();
    super::scan::run(&r)
}

/// The package names a manifest asks for, and the ones only the AUR or nobody provides.
pub fn wanted_packages(
    pkgs: &[(String, String, String)],
) -> (Vec<String>, Vec<String>, Vec<String>) {
    let (mut repo, mut aur, mut none) = (BTreeSet::new(), Vec::new(), Vec::new());
    for (name, map, with) in pkgs {
        match map.as_str() {
            "keep" | "chaotic" => {
                repo.insert(name.clone());
            }
            "replace" => {
                repo.insert(with.clone());
            }
            "aur" => aur.push(name.clone()),
            "unmapped" => none.push(name.clone()),
            _ => {}
        }
    }
    (repo.into_iter().collect(), aur, none)
}

fn packages(cx: &Ctx) -> Result<Outcome, String> {
    let (want, aur, none) = wanted_packages(&cx.m.packages());
    let installed: BTreeSet<String> = pacman(cx, &["-Qq"])
        .unwrap_or_default()
        .lines()
        .map(str::to_string)
        .collect();
    let index = pkgmap::sync_index(&pacman(cx, &["-Sl"]).unwrap_or_default());
    let mut want = want;
    // a machine that ran sshd stays reachable, whether or not openssh was marked explicit
    let ran_sshd =
        cx.m.item_detail("services.system-enabled")
            .iter()
            .any(|u| u.starts_with("sshd."));
    if ran_sshd && !want.iter().any(|n| n == "openssh") {
        want.push("openssh".into());
    }
    // DKMS modules need the headers of every kernel this system boots (msi-ec and xpadneo were
    // built for another kernel, 2026-12-17)
    let mut skew = None;
    if pkgsafe::needs_dkms(want.iter().chain(installed.iter())) {
        for k in pkgsafe::kernels(cx.root) {
            let headers = format!("{k}-headers");
            if !installed.contains(&headers) && index.contains_key(&headers) {
                if cx.live() && kernel_behind(cx, &k, &headers) {
                    skew = Some(headers.clone());
                }
                want.retain(|n| n != &headers);
                want.insert(0, headers);
            }
        }
    }
    let todo: Vec<&String> = want.iter().filter(|n| !installed.contains(*n)).collect();
    let (avail, missing): (Vec<&String>, Vec<&String>) =
        todo.into_iter().partition(|n| index.contains_key(*n));
    let mut notes = Vec::new();
    if let Some(h) = skew {
        notes.push(format!(
            "{h} is newer than the installed kernel: run samurai update and reboot, so DKMS builds for the kernel that boots"
        ));
    }
    if !missing.is_empty() {
        let chaotic = !index.values().flatten().any(|r| r == "chaotic-aur");
        notes.push(format!(
            "{} not in the enabled repositories{}: {}",
            missing.len(),
            if chaotic {
                " (Chaotic-AUR is off: samurai adopt --with chaotic)"
            } else {
                ""
            },
            missing
                .iter()
                .map(|s| s.as_str())
                .collect::<Vec<_>>()
                .join(" ")
        ));
    }
    let aur_todo: Vec<&String> = aur.iter().filter(|n| !installed.contains(*n)).collect();
    if !aur_todo.is_empty() {
        notes.push(format!(
            "AUR ({}): {}",
            aur_todo.len(),
            aur_todo
                .iter()
                .map(|s| s.as_str())
                .collect::<Vec<_>>()
                .join(" ")
        ));
    }
    if !none.is_empty() {
        notes.push(format!(
            "no equivalent ({}): {}",
            none.len(),
            none.join(" ")
        ));
    }
    if avail.is_empty() {
        let mut s = format!("{} package(s) installed", want.len() - missing.len());
        if !notes.is_empty() {
            s = format!("{s}; {}", notes.join("; "));
        }
        return Ok(Outcome::Already(s));
    }
    if cx.dry {
        return Ok(Outcome::Applied(format!(
            "would install {}: {}; {}",
            avail.len(),
            avail
                .iter()
                .map(|s| s.as_str())
                .collect::<Vec<_>>()
                .join(" "),
            notes.join("; ")
        )));
    }
    let names: Vec<String> = avail.iter().map(|s| s.to_string()).collect();
    let si = {
        let mut a = vec!["-Si"];
        a.extend(names.iter().map(String::as_str));
        pacman(cx, &a).unwrap_or_default()
    };
    let (names, mut skipped) = pkgsafe::plan(&names, &installed, &pkgsafe::parse_conflicts(&si));
    // one transaction (ADR-0002) when it works; --needed keeps it a no-op for what is there
    let (ok, failed) = pkgsafe::install_resilient(&names, &mut |batch| {
        let mut cmd = Command::new("pacman");
        if !cx.live() {
            cmd.arg(format!("--sysroot={}", cx.root.display()));
        }
        cmd.args(["-S", "--needed", "--noconfirm", "--"])
            .args(batch);
        run_shown(cmd)
    });
    skipped.extend(failed);
    if cx.aur && cx.live() && !aur_todo.is_empty() {
        if let Some(user) = std::env::var("SUDO_USER").ok().filter(|u| !u.is_empty()) {
            let aur_names: Vec<String> = aur_todo.iter().map(|s| s.to_string()).collect();
            let (built, failed) = pkgsafe::install_resilient(&aur_names, &mut |batch| {
                let mut cmd = Command::new("sudo");
                cmd.args(["-u", &user, "yay", "-S", "--needed", "--noconfirm", "--"])
                    .args(batch);
                run_shown(cmd)
            });
            notes.push(format!("yay built {} AUR package(s)", built.len()));
            skipped.extend(failed);
        }
    }
    save_skipped(cx, &skipped);
    if !skipped.is_empty() {
        notes.insert(
            0,
            format!(
                "SKIPPED {}: {}",
                skipped.len(),
                skipped
                    .iter()
                    .map(|(n, why)| format!("{n} ({why})"))
                    .collect::<Vec<_>>()
                    .join(", ")
            ),
        );
    }
    if ok.is_empty() && !names.is_empty() {
        return Err(format!(
            "no package could be installed; {}",
            notes.join("; ")
        ));
    }
    Ok(Outcome::Applied(format!(
        "installed {}; {}",
        ok.len(),
        notes.join("; ")
    )))
}

/// The repositories hold another version than the installed kernel `k`.
fn kernel_behind(cx: &Ctx, k: &str, headers: &str) -> bool {
    let version = |args: &[&str]| {
        pacman(cx, args).and_then(|out| {
            out.lines().find_map(|l| {
                l.strip_prefix("Version")
                    .map(|v| v.trim_start_matches([' ', ':']).to_string())
            })
        })
    };
    version(&["-Qi", k]) != version(&["-Si", headers])
}

/// Run a package command, show its output, and give back the line that says why it failed.
fn run_shown(mut cmd: Command) -> Result<(), String> {
    let out = cmd.output().map_err(|e| e.to_string())?;
    let mut text = String::from_utf8_lossy(&out.stdout).into_owned();
    text.push_str(&String::from_utf8_lossy(&out.stderr));
    print!("{text}");
    if out.status.success() {
        Ok(())
    } else {
        Err(pkgsafe::reason(&text))
    }
}

/// The names the checklist shows as missing.
pub const SKIPPED_PACKAGES: &str = "var/lib/samurai/migrate/skipped-packages";

fn save_skipped(cx: &Ctx, skipped: &[(String, String)]) {
    let text: String = skipped.iter().map(|(n, w)| format!("{n}: {w}\n")).collect();
    let _ = fs::write(cx.root.join(SKIPPED_PACKAGES), text);
}

fn flatpak(cx: &Ctx) -> Result<Outcome, String> {
    let apps: Vec<String> =
        cx.m.item_detail("packages.flatpak")
            .iter()
            .filter_map(|l| l.split_whitespace().next().map(str::to_string))
            .filter(|a| !super::bundle::omitted(&cx.m.omit, "packages.flatpak", a))
            .collect();
    if apps.is_empty() {
        return Ok(Outcome::Already("no Flatpak apps".into()));
    }
    if !cx.live() {
        return Ok(Outcome::Skipped(format!(
            "run `samurai migrate import --only packages.flatpak` after the first boot ({} apps)",
            apps.len()
        )));
    }
    if super::scan::run(&["flatpak", "--version"]).is_none() {
        return Ok(Outcome::Skipped("flatpak is not installed".into()));
    }
    let have = super::scan::run(&["flatpak", "list", "--app", "--columns=application"])
        .unwrap_or_default();
    let todo: Vec<&String> = apps
        .iter()
        .filter(|a| !have.lines().any(|l| l.trim() == a.as_str()))
        .collect();
    if todo.is_empty() {
        return Ok(Outcome::Already(format!("{} apps installed", apps.len())));
    }
    if cx.dry {
        return Ok(Outcome::Applied(format!(
            "would install {} from flathub",
            todo.len()
        )));
    }
    let mut a = vec!["install", "-y", "--noninteractive", "--system", "flathub"];
    a.extend(todo.iter().map(|s| s.as_str()));
    let st = Command::new("flatpak")
        .args(&a)
        .status()
        .map_err(|e| e.to_string())?;
    if st.success() {
        Ok(Outcome::Applied(format!("installed {}", todo.len())))
    } else {
        Err(format!("flatpak failed ({st})"))
    }
}

/// Units that came with the old distro and have no meaning on Samurai.
/// Core systemd units follow the target's own presets; the old distro's tooling, boot loader,
/// snapshot and provisioning units have no meaning on Samurai.
pub fn unit_skipped(u: &str) -> bool {
    const PREFIXES: &[&str] = &[
        "systemd-",
        "garuda-",
        "grub-",
        "snapper-",
        "cloud-",
        "pacman-init",
        "eos-",
        "cachyos-",
        "manjaro-",
        "getty@",
        "serial-getty@",
        "autovt@",
    ];
    // targets are wired by presets and by the units that want them
    u.ends_with("@.service")
        || u.ends_with(".target")
        // Samurai logs in through SDDM; the old login manager would take its place. ufw is
        // replaced by firewalld (its rules are carried: fwcarry)
        || matches!(
            u,
            "sddm.service"
                | "plasmalogin.service"
                | "gdm.service"
                | "lightdm.service"
                | "lxdm.service"
                | "greetd.service"
                | "ly.service"
                | "display-manager.service"
                | "ufw.service"
        )
        || PREFIXES.iter().any(|p| u.starts_with(p))
        || matches!(
            u,
            "linux-modules-cleanup.service"
                | "remote-fs.target"
                | "dbus-org.freedesktop.resolve1.service"
        )
}

/// A Steam library holds games, not just the client's empty `steamapps`.
pub fn is_library(dir: &Path) -> bool {
    let apps = dir.join("steamapps");
    apps.join("common").is_dir()
        || fs::read_dir(&apps).is_ok_and(|rd| {
            rd.flatten()
                .any(|e| e.file_name().to_string_lossy().starts_with("appmanifest_"))
        })
}

/// Units the import could not enable because their package was not installed yet (a failed
/// package step: opensnitch arrived 40 minutes later and opensnitchd stayed off, 2026-12-19).
const BROKEN_UNITS: &str = "var/lib/samurai/migrate/broken-units";
const PENDING_UNITS: &str = "var/lib/samurai/migrate/pending-units";

/// Split waiting units by a `list-unit-files` listing: (enable now, still not installed).
/// A unit that is installed and already enabled drops out of both.
pub fn split_pending(listing: &str, pending: &str) -> (Vec<String>, Vec<String>) {
    let (mut now, mut later) = (Vec::new(), Vec::new());
    for u in pending.lines().filter(|u| !u.is_empty()) {
        match unit_state(listing, u) {
            None => later.push(u.to_string()),
            Some("disabled") => now.push(u.to_string()),
            Some(_) => {}
        }
    }
    (now, later)
}

fn unit_state<'a>(listing: &'a str, unit: &str) -> Option<&'a str> {
    listing.lines().find_map(|l| {
        let mut w = l.split_whitespace();
        (w.next()? == unit).then(|| w.next().unwrap_or(""))
    })
}

fn save_pending(cx: &Ctx, units: &[String]) {
    let file = cx.root.join(PENDING_UNITS);
    if units.is_empty() {
        let _ = fs::remove_file(file);
    } else {
        let _ = fs::write(file, units.join("\n") + "\n");
    }
}

fn enable_pending(cx: &Ctx) {
    let Ok(pending) = fs::read_to_string(cx.root.join(PENDING_UNITS)) else {
        return;
    };
    let Some(listing) = cx.systemctl(&["list-unit-files", "--no-legend", "--no-pager"]) else {
        return;
    };
    let (now, mut later) = split_pending(&listing, &pending);
    for u in now {
        if unitcheck::missing_for_unit(cx.root, &u).is_some() {
            later.push(u);
            continue;
        }
        // one at a time: one refusal must not keep the others off
        if cx.systemctl(&["enable", &u]).is_some() {
            println!("  enabled  {u}");
        } else {
            later.push(u);
        }
    }
    save_pending(cx, &later);
}

fn enable_units(cx: &Ctx) -> Result<Outcome, String> {
    let units: Vec<String> =
        cx.m.item_detail("services.system-enabled")
            .into_iter()
            .filter(|u| !unit_skipped(u))
            .collect();
    let listing = cx
        .systemctl(&["list-unit-files", "--no-legend", "--no-pager"])
        .unwrap_or_default();
    let (mut on, mut todo, mut gone) = (0, Vec::new(), Vec::new());
    let mut broken = Vec::new();
    for u in &units {
        let state = unit_state(&listing, u);
        if state.is_some() {
            if let Some(what) = unitcheck::missing_for_unit(cx.root, u) {
                if !cx.dry && state == Some("enabled") {
                    cx.systemctl(&["disable", u]);
                }
                broken.push(format!("{u} needs {what}"));
                continue;
            }
        }
        match state {
            Some("enabled") | Some("static") | Some("alias") | Some("indirect")
            | Some("generated") => on += 1,
            Some(_) => todo.push(u.clone()),
            None => gone.push(u.clone()),
        }
    }
    if !cx.dry {
        save_pending(cx, &gone);
    }
    let gone_note = if gone.is_empty() {
        String::new()
    } else {
        format!("; not installed here ({}): {}", gone.len(), gone.join(" "))
    };
    if !cx.dry {
        let _ = fs::write(cx.root.join(BROKEN_UNITS), broken.join("\n"));
        // only units of the user's own: packaged ones keep their packager's limits
        for u in todo.iter().filter(|u| u.ends_with(".service")) {
            let dir = cx.root.join("etc/systemd/system");
            if dir.join(u).is_file() {
                let _ = unitcheck::limit_restarts(&dir, u);
            }
        }
    }
    let gone_note = if broken.is_empty() {
        gone_note
    } else {
        format!(
            "{gone_note}; NOT enabled, will not start: {}",
            broken.join(", ")
        )
    };
    if todo.is_empty() {
        return Ok(Outcome::Already(format!("{on} unit(s) enabled{gone_note}")));
    }
    if !cx.dry {
        let mut a = vec!["enable"];
        a.extend(todo.iter().map(String::as_str));
        if cx.systemctl(&a).is_none() {
            return Err(format!(
                "systemctl enable failed for some of: {}",
                todo.join(" ")
            ));
        }
    }
    Ok(Outcome::Applied(format!(
        "{} {}: {}{gone_note}",
        if cx.dry { "would enable" } else { "enabled" },
        todo.len(),
        todo.join(" ")
    )))
}

fn steam(cx: &Ctx) -> Result<Outcome, String> {
    let libs = cx.m.item_paths("apps.steam");
    let left = left_out_note(cx, "apps.steam");
    let Some(main) = libs.first() else {
        return Ok(Outcome::Skipped(format!("no Steam library kept{left}")));
    };
    // a library holds games (`steamapps/common` or app manifests); the client's own
    // `steamapps` without games is not one, so registering stays idempotent
    let here: Vec<String> = libs
        .iter()
        .filter(|l| is_library(&rooted(cx.root, l)))
        .cloned()
        .collect();
    let absent = libs.len() - here.len();
    let vdf_path = rooted(cx.root, main).join("steamapps/libraryfolders.vdf");
    let vdf = fs::read_to_string(&vdf_path).unwrap_or_default();
    let (new, added) = vdf_add_libraries(&vdf, &here);
    let note = if absent > 0 {
        format!(" ({absent} on drives not attached: register them in Steam when they are)")
    } else {
        String::new()
    };
    if added == 0 {
        return Ok(Outcome::Already(format!(
            "{} librar(ies) registered{note}{left}",
            here.len()
        )));
    }
    if !cx.dry {
        let dir = vdf_path.parent().unwrap_or(Path::new("/"));
        // owned like the home it is in, never root (a root ~/.local breaks the user's shell)
        make_parents(dir).map_err(|e| e.to_string())?;
        let owner = fs::metadata(dir).ok();
        fs::write(&vdf_path, new).map_err(|e| e.to_string())?;
        if let Some(o) = owner {
            let _ = std::os::unix::fs::lchown(&vdf_path, Some(o.uid()), Some(o.gid()));
        }
    }
    Ok(Outcome::Applied(format!(
        "{} {added} librar(ies){note}{left}",
        if cx.dry {
            "would register"
        } else {
            "registered"
        }
    )))
}

fn comfyui(cx: &Ctx, id: &str) -> Result<Outcome, String> {
    // the folder is the first path; unticked, the item's other paths (venvs) must not take its place
    let raw = texts(cx.m.item(id).and_then(|i| i.get("paths")));
    let Some(dir) = raw.into_iter().next() else {
        return Ok(Outcome::Skipped("no path".into()));
    };
    if super::bundle::omitted(&cx.m.omit, id, &dir) {
        return Ok(Outcome::Skipped(format!(
            "{dir} left out of the plan (its files stay)"
        )));
    }
    let d = rooted(cx.root, &dir);
    let left = left_out_note(cx, id);
    if !d.join("main.py").is_file() {
        return Ok(Outcome::Skipped(format!(
            "{dir} is not on this system: keep its drive or /home"
        )));
    }
    let target = super::scan::run(&[
        "python3",
        "-c",
        "import sys;print('%d.%d'%sys.version_info[:2])",
    ])
    .unwrap_or_default();
    let mut notes = Vec::new();
    for v in ["venv", ".venv", "env"] {
        if super::bundle::omitted(&cx.m.omit, id, &d.join(v).display().to_string()) {
            continue;
        }
        let cfg = fs::read_to_string(d.join(v).join("pyvenv.cfg")).unwrap_or_default();
        if let Some(ver) = cfg.lines().find_map(|l| {
            l.strip_prefix("version").map(|r| {
                r.trim_start_matches([' ', '=', '_', 'i', 'n', 'f', 'o'])
                    .trim()
                    .to_string()
            })
        }) {
            let mm: String = ver.split('.').take(2).collect::<Vec<_>>().join(".");
            if mm == target.trim() {
                notes.push(format!("{v}: Python {mm} matches"));
            } else {
                notes.push(format!("{v}: Python {mm}, this system has {} — rebuild: samurai upstream install python{mm} or recreate the venv and pip install -r requirements.txt", target.trim()));
            }
        }
    }
    Ok(Outcome::Already(format!(
        "{dir} in place; {}{left}",
        if notes.is_empty() {
            "no venv checked".into()
        } else {
            notes.join("; ")
        }
    )))
}

/// Runs whatever was ticked: a machine that was reachable stays reachable, never more open.
fn firewall_carry(cx: &Ctx) -> Outcome {
    let hint = cx.m.item_detail("config.firewall").join(" ");
    let Some(carry) = fwcarry::read_old(cx.stage, &hint) else {
        return Outcome::Skipped("the old system had no firewall switched on".into());
    };
    let added = match fwcarry::apply(cx.root, &carry, cx.dry) {
        Ok(a) => a,
        Err(e) => return Outcome::Failed(e),
    };
    let mut report = String::from("Carried into firewalld:\n");
    report.extend(added.iter().map(|l| format!("  {l}\n")));
    report.push_str("NOT carried (stays closed):\n");
    report.extend(carry.lost.iter().map(|l| format!("  {l}\n")));
    print!("{report}");
    if !cx.dry {
        let _ = fs::write(cx.root.join(fwcarry::REPORT), &report);
        if cx.live() && !added.is_empty() {
            super::scan::run(&["firewall-cmd", "--reload"]);
        }
    }
    Outcome::Applied(format!(
        "{} rule(s) carried, {} not carried (see {})",
        added.len(),
        carry.lost.len(),
        fwcarry::REPORT
    ))
}

// ---------------------------------------------------------------- driver

pub fn decrypt(opts: &ImportOpts, stage: &Path) -> Result<(), String> {
    let mut age = Command::new("age");
    age.arg("-d");
    if let Some(i) = &opts.identity {
        age.arg("-i").arg(i);
    }
    let mut child = age
        .arg(&opts.bundle)
        .stdout(std::process::Stdio::piped())
        .spawn()
        .map_err(|e| format!("age: {e}"))?;
    let tar = Command::new("tar")
        .args([
            "--extract",
            "--file=-",
            "--numeric-owner",
            "--same-owner",
            "--preserve-permissions",
            "--xattrs",
            "--xattrs-include=*",
            "--acls",
            "-C",
        ])
        .arg(stage)
        .stdin(child.stdout.take().ok_or("age: no stdout")?)
        .status()
        .map_err(|e| format!("tar: {e}"))?;
    let a = child.wait().map_err(|e| e.to_string())?;
    if !a.success() || !tar.success() {
        return Err(format!(
            "cannot open the bundle (age {a}, tar {tar}): wrong key or passphrase?"
        ));
    }
    Ok(())
}

/// Known exclusions: (id, user-unit names, home-relative state paths). Per the OpenClaw docs
/// (cli/node.md) a node host is the `openclaw-node` systemd user service plus its state
/// directory `~/.openclaw` (identity in `client/credentials.sqlite`).
pub const EXCLUSIONS: &[(&str, &[&str], &[&str])] =
    &[("openclaw-node", &["openclaw-node.service"], &[".openclaw"])];

/// Move an excluded install aside in every human home under `root` (kept /home: the files
/// are there already). Never deletes: everything goes to
/// `~/.local/share/samurai-migrate/excluded/<id>/`.
pub fn exclude(root: &Path, id: &str, dry: bool) -> Outcome {
    let Some((_, units, state)) = EXCLUSIONS.iter().find(|(i, _, _)| *i == id) else {
        return Outcome::Failed(format!("unknown exclusion {id}"));
    };
    let passwd = fs::read_to_string(root.join("etc/passwd")).unwrap_or_default();
    let homes: Vec<(PathBuf, u32, u32)> = passwd
        .lines()
        .filter_map(|l| {
            let f: Vec<&str> = l.split(':').collect();
            let uid: u32 = f.get(2)?.parse().ok()?;
            if !(1000..60000).contains(&uid) {
                return None;
            }
            Some((rooted(root, f.get(5)?), uid, f.get(3)?.parse().ok()?))
        })
        .collect();
    let mut moved = Vec::new();
    for (home, uid, gid) in homes {
        let dest = home.join(".local/share/samurai-migrate/excluded").join(id);
        let mut found: Vec<(PathBuf, String)> = Vec::new();
        let udir = home.join(".config/systemd/user");
        for u in *units {
            if fs::symlink_metadata(udir.join(u)).is_ok() {
                found.push((udir.join(u), format!("systemd-user/{u}")));
            }
            // enablement symlinks in *.wants/
            if let Ok(rd) = fs::read_dir(&udir) {
                for w in rd
                    .flatten()
                    .filter(|e| e.file_name().to_string_lossy().ends_with(".wants"))
                {
                    let l = w.path().join(u);
                    if fs::symlink_metadata(&l).is_ok() {
                        found.push((
                            l,
                            format!("systemd-user/{}/{u}", w.file_name().to_string_lossy()),
                        ));
                    }
                }
            }
        }
        for rel in *state {
            if fs::symlink_metadata(home.join(rel)).is_ok() {
                found.push((home.join(rel), format!("home/{rel}")));
            }
        }
        for (src, name) in found {
            moved.push(src.display().to_string());
            if dry {
                continue;
            }
            let to = dest.join(&name);
            if let Err(e) = make_parents(to.parent().unwrap_or(&dest)) {
                return Outcome::Failed(e.to_string());
            }
            if fs::symlink_metadata(&to).is_ok() {
                return Outcome::Failed(format!(
                    "{} exists: an earlier exclusion left it",
                    to.display()
                ));
            }
            if let Err(e) = fs::rename(&src, &to) {
                return Outcome::Failed(format!("{}: {e}", src.display()));
            }
            let _ = std::os::unix::fs::lchown(&to, Some(uid), Some(gid));
        }
    }
    if moved.is_empty() {
        Outcome::Already(format!("no {id} install found"))
    } else {
        Outcome::Applied(format!(
            "{} {} path(s) to ~/.local/share/samurai-migrate/excluded/{id}/ (kept, not deleted)",
            if dry { "would move" } else { "moved" },
            moved.len()
        ))
    }
}

pub fn run(opts: &ImportOpts) -> Result<Vec<(String, Outcome)>, String> {
    let base = opts.root.join("var/lib/samurai/migrate");
    fs::create_dir_all(&base).map_err(|e| format!("{}: {e}", base.display()))?;
    fs::set_permissions(&base, fs::Permissions::from_mode(0o700)).map_err(|e| e.to_string())?;
    struct Rm(Option<PathBuf>);
    impl Drop for Rm {
        fn drop(&mut self) {
            if let Some(p) = &self.0 {
                let _ = fs::remove_dir_all(p);
            }
        }
    }
    let (stage, _rm, manifest) = match &opts.from_root {
        // the old root is read, never written or removed
        Some(old) => {
            if !old.join("etc").is_dir() {
                return Err(format!(
                    "{} does not look like a system root",
                    old.display()
                ));
            }
            // the answers' items (--only) are exact ids: a non-default one (a log group the
            // user ticked) must be in the manifest too
            (
                old.clone(),
                Rm(None),
                super::offline::manifest(old, &opts.only, opts.keep_machine_id),
            )
        }
        None => {
            let stage = base.join(format!("stage-{}", std::process::id()));
            let _ = fs::remove_dir_all(&stage);
            fs::create_dir(&stage).map_err(|e| e.to_string())?;
            let rm = Rm(Some(stage.clone()));
            decrypt(opts, &stage)?;
            let text =
                fs::read_to_string(stage.join("manifest.json")).map_err(|e| e.to_string())?;
            (stage, rm, text)
        }
    };
    let m = Manifest::parse(&manifest)?.with_omit(&opts.omit);
    let pick = |id: &str| {
        let hit = |l: &[String]| {
            l.iter().any(|p| {
                id == p || id.starts_with(&format!("{p}.")) || id.starts_with(&format!("{p}-"))
            })
        };
        (opts.only.is_empty() || hit(&opts.only)) && !hit(&opts.skip)
    };
    let ids: Vec<String> = ordered(&m.selected())
        .into_iter()
        .filter(|i| pick(i))
        .collect();
    let cx = Ctx {
        stage: &stage,
        root: &opts.root,
        m: &m,
        dry: opts.dry_run,
        aur: opts.aur,
        old: opts.from_root.as_deref(),
    };
    let mut out = Vec::new();
    for id in ids {
        let o = apply_item(&cx, &id);
        println!("  {:<8} {:<30} {}", o.word(), id, o.text());
        out.push((id, o));
    }
    if !opts.skip.iter().any(|s| s == "config.firewall") {
        let o = firewall_carry(&cx);
        println!("  {:<8} {:<30} {}", o.word(), "firewall.carry", o.text());
        out.push(("firewall.carry".to_string(), o));
    }
    let (mut broken, limited) = unitcheck::check_user_units(&opts.root, opts.dry_run);
    if !broken.is_empty() || limited > 0 {
        let note = format!("{limited} user service(s) restart-limited");
        let o = if broken.is_empty() {
            Outcome::Applied(note)
        } else {
            broken.push(note);
            Outcome::Failed(format!("switched off: {}", broken.join("; ")))
        };
        println!(
            "  {:<8} {:<30} {}",
            o.word(),
            "services.user-check",
            o.text()
        );
        out.push(("services.user-check".to_string(), o));
    }
    let notes = homefix::clean_homes(&opts.root, opts.dry_run);
    if !notes.is_empty() {
        let o = Outcome::Applied(notes.join("; "));
        println!("  {:<8} {:<30} {}", o.word(), "home.leftovers", o.text());
        out.push(("home.leftovers".to_string(), o));
    }
    for id in &opts.exclude {
        let o = exclude(&opts.root, id, opts.dry_run);
        let name = format!("exclude.{id}");
        println!("  {:<8} {:<30} {}", o.word(), name, o.text());
        out.push((name, o));
    }
    if !opts.dry_run {
        let log = base.join("last-import.txt");
        let text: String = out
            .iter()
            .map(|(i, o)| format!("{} {} {}\n", o.word(), i, o.text()))
            .collect();
        let _ = fs::write(log, text);
        let facts = checklist::Facts {
            failed: out
                .iter()
                .filter(|(_, o)| matches!(o, Outcome::Failed(_)))
                .map(|(i, o)| (i.clone(), o.text().to_string()))
                .collect(),
            ran_sshd: m
                .item_detail("services.system-enabled")
                .iter()
                .any(|u| u.starts_with("sshd.")),
            linger: m.item_detail("identity.linger"),
        };
        let list = checklist::build(&opts.root, &facts);
        print!("\nAfter the migration:\n{list}");
        let _ = fs::write(opts.root.join(checklist::FILE), list);
    }
    Ok(out)
}

pub fn disposition_name(d: &Disposition) -> &'static str {
    d.kind()
}
