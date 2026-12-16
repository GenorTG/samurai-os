//! `samurai migrate prep`: runs on the OLD system. Fetches and verifies the Samurai ISO, then
//! writes a migration USB stick: the ISO image byte for byte, plus one extra FAT partition
//! labelled [`USB_LABEL`] holding `answers.toml` and, for moves to another disk or machine,
//! the encrypted bundle. The installer finds that label and starts migration mode.
//!
//! Safety (a wrong device destroys data): the target must be a whole disk that is removable
//! or on USB, with nothing mounted, not holding `/`, and large enough; `--yes` is required to
//! write; a regular file works too (an image for a VM or for `dd` later).

use super::scan::run;
use std::fs;
use std::io::Write;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};

/// FAT labels hold 11 characters.
pub const USB_LABEL: &str = "SAMURAI-MIG";
pub const RELEASES_API: &str = "https://api.github.com/repos/GenorTG/samurai-os/releases/latest";
/// Primary key of the Samurai OS build key (docs/KEYS.md); its subkey signs SHA256SUMS.
pub const BUILD_KEY_FPR: &str = "DFE8C148C042AA3C199AAEA08436E12731EDD3FA";
pub const BUILD_KEY: &str = include_str!("../../data/build-key.txt");
/// Smallest answers partition; a bundle makes it grow to fit.
pub const PART_MIB: u64 = 64;

pub fn part_mib(bundle_bytes: u64) -> u64 {
    PART_MIB.max(bundle_bytes.div_ceil(1 << 20) + 32)
}

// ---------------------------------------------------------------- ISO download + verification

/// `SHA256SUMS` line for `name`: the expected digest.
pub fn expected_sum<'a>(sums: &'a str, name: &str) -> Option<&'a str> {
    sums.lines().find_map(|l| {
        let mut w = l.split_whitespace();
        let sum = w.next()?;
        let file = w.next()?.trim_start_matches('*');
        (file == name).then_some(sum)
    })
}

/// gpg `--status-fd` output: a good signature whose primary key is the build key.
pub fn signature_ok(status: &str) -> bool {
    status.lines().any(|l| l.starts_with("[GNUPG:] GOODSIG"))
        && status.lines().any(|l| {
            l.starts_with("[GNUPG:] VALIDSIG") && l.split_whitespace().last() == Some(BUILD_KEY_FPR)
        })
}

/// Check `SHA256SUMS.sig` over `SHA256SUMS` with the embedded build key, in a throwaway keyring.
pub fn verify_sums(sums: &Path, sig: &Path) -> Result<(), String> {
    let home = std::env::temp_dir().join(format!("samurai-prep-gpg-{}", std::process::id()));
    let _ = fs::remove_dir_all(&home);
    fs::create_dir(&home).map_err(|e| e.to_string())?;
    let _ = fs::set_permissions(&home, std::os::unix::fs::PermissionsExt::from_mode(0o700));
    let key = home.join("build-key.txt");
    fs::write(&key, BUILD_KEY).map_err(|e| e.to_string())?;
    let h = home.display().to_string();
    let import = Command::new("gpg")
        .args(["--batch", "--quiet", "--homedir", &h, "--import"])
        .arg(&key)
        .stderr(Stdio::null())
        .status()
        .map_err(|e| format!("gpg: {e}"))?;
    let out = Command::new("gpg")
        .args(["--batch", "--homedir", &h, "--status-fd", "1", "--verify"])
        .arg(sig)
        .arg(sums)
        .stderr(Stdio::null())
        .output()
        .map_err(|e| format!("gpg: {e}"));
    let _ = fs::remove_dir_all(&home);
    let out = out?;
    if !import.success() || !signature_ok(&String::from_utf8_lossy(&out.stdout)) {
        return Err(
            "SHA256SUMS is not signed by the Samurai OS build key: not using this download".into(),
        );
    }
    Ok(())
}

pub fn sha256(file: &Path) -> Result<String, String> {
    let o = run(&["sha256sum", &file.display().to_string()]).ok_or("sha256sum failed")?;
    Ok(o.split_whitespace().next().unwrap_or("").to_string())
}

/// Small metadata files (API answer, SHA256SUMS): always fetched whole, never resumed.
fn curl_fresh(url: &str, out: &Path) -> Result<(), String> {
    let _ = fs::remove_file(out);
    curl_args(url, out, false)
}

fn curl(url: &str, out: &Path) -> Result<(), String> {
    curl_args(url, out, true)
}

fn curl_args(url: &str, out: &Path, resume: bool) -> Result<(), String> {
    let mut cmd = Command::new("curl");
    cmd.args(["-fL", "--retry", "3", "--progress-bar"]);
    if resume {
        cmd.args(["-C", "-"]);
    }
    let st = cmd
        .arg("-o")
        .arg(out)
        .arg(url)
        .status()
        .map_err(|e| format!("curl: {e}"))?;
    st.success()
        .then_some(())
        .ok_or(format!("download failed: {url}"))
}

/// (name, url) of a release's assets from the GitHub API answer.
pub fn release_assets(api_json: &str) -> Vec<(String, String)> {
    use crate::security::json::{parse, Json};
    let Some(j) = parse(api_json) else {
        return vec![];
    };
    match j.get("assets") {
        Some(Json::List(l)) => l
            .iter()
            .filter_map(|a| {
                Some((
                    a.get("name")?.text()?.to_string(),
                    a.get("browser_download_url")?.text()?.to_string(),
                ))
            })
            .collect(),
        _ => vec![],
    }
}

/// Download the latest online or offline ISO into `dir`, verified. Returns the ISO path.
pub fn fetch_iso(dir: &Path, offline: bool) -> Result<PathBuf, String> {
    fs::create_dir_all(dir).map_err(|e| e.to_string())?;
    let api = dir.join("release.json");
    curl_fresh(RELEASES_API, &api)?;
    let assets = release_assets(&fs::read_to_string(&api).unwrap_or_default());
    let get = |n: &str| assets.iter().find(|(a, _)| a == n).map(|(_, u)| u.clone());
    let (sums, sig) = (dir.join("SHA256SUMS"), dir.join("SHA256SUMS.sig"));
    curl_fresh(
        &get("SHA256SUMS").ok_or("release has no SHA256SUMS")?,
        &sums,
    )?;
    curl_fresh(
        &get("SHA256SUMS.sig").ok_or("release has no SHA256SUMS.sig (unsigned release)")?,
        &sig,
    )?;
    verify_sums(&sums, &sig)?;
    let flavor = if offline { "-offline-" } else { "-online-" };
    let mut parts: Vec<&(String, String)> = assets
        .iter()
        .filter(|(n, _)| n.contains(flavor) && n.contains(".iso"))
        .collect();
    parts.sort();
    let iso_name = parts
        .first()
        .map(|(n, _)| n.split(".iso").next().unwrap_or(n).to_string() + ".iso")
        .ok_or("release has no matching ISO")?;
    let text = fs::read_to_string(&sums).map_err(|e| e.to_string())?;
    let iso = dir.join(&iso_name);
    // a finished download from an earlier run is verified and reused, never fetched again
    if let Some(want) = expected_sum(&text, &iso_name) {
        if iso.is_file() && sha256(&iso).is_ok_and(|h| h == want) {
            return Ok(iso);
        }
    }
    let multi = parts.iter().any(|(n, _)| n != &iso_name);
    let mut joined = if multi {
        Some(fs::File::create(&iso).map_err(|e| e.to_string())?)
    } else {
        None
    };
    for (name, url) in parts {
        let p = dir.join(name);
        curl(url, &p)?;
        let want = expected_sum(&text, name).ok_or(format!("{name} is not in SHA256SUMS"))?;
        if sha256(&p)? != want {
            // a stale partial file must not poison the next try
            let _ = fs::remove_file(&p);
            return Err(format!("{name}: checksum mismatch (removed; run it again)"));
        }
        if let (true, Some(joined)) = (name != &iso_name, joined.as_mut()) {
            std::io::copy(&mut fs::File::open(&p).map_err(|e| e.to_string())?, joined)
                .map_err(|e| e.to_string())?;
            let _ = fs::remove_file(&p);
        }
    }
    drop(joined);
    let want = expected_sum(&text, &iso_name).ok_or("the ISO is not in SHA256SUMS")?;
    if sha256(&iso)? != want {
        let _ = fs::remove_file(&iso);
        return Err("ISO checksum mismatch".into());
    }
    Ok(iso)
}

// ---------------------------------------------------------------- the stick

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Device {
    pub path: String,
    pub size: u64,
    pub removable: bool,
    pub tran: String,
    pub mounted: Vec<String>,
    pub model: String,
}

/// `lsblk -P -b -o PATH,TYPE,SIZE,RM,TRAN,MOUNTPOINTS,MODEL,PKNAME` rows for one disk.
pub fn device_from_lsblk(listing: &str, path: &str) -> Option<Device> {
    let rows: Vec<_> = listing.lines().map(super::parse::lsblk_pairs).collect();
    let disk = rows
        .iter()
        .find(|r| r.get("PATH").map(String::as_str) == Some(path))?;
    if disk.get("TYPE").map(String::as_str) != Some("disk") {
        return None;
    }
    let name = path.rsplit('/').next().unwrap_or(path);
    let mounted = rows
        .iter()
        .filter(|r| {
            r.get("PATH").map(String::as_str) == Some(path)
                || r.get("PKNAME").map(String::as_str) == Some(name)
        })
        .flat_map(|r| {
            r.get("MOUNTPOINTS")
                .cloned()
                .unwrap_or_default()
                .split('\n')
                .map(str::to_string)
                .collect::<Vec<_>>()
        })
        .filter(|m| !m.is_empty())
        .collect();
    Some(Device {
        path: path.into(),
        size: disk.get("SIZE")?.parse().ok()?,
        removable: disk.get("RM").map(String::as_str) == Some("1"),
        tran: disk.get("TRAN").cloned().unwrap_or_default(),
        mounted,
        model: disk.get("MODEL").cloned().unwrap_or_default(),
    })
}

/// Every whole disk in an lsblk listing (see [`device_from_lsblk`]).
pub fn devices_from_lsblk(listing: &str) -> Vec<Device> {
    listing
        .lines()
        .map(super::parse::lsblk_pairs)
        .filter(|r| r.get("TYPE").map(String::as_str) == Some("disk"))
        .filter_map(|r| r.get("PATH").cloned())
        .filter_map(|p| device_from_lsblk(listing, &p))
        .collect()
}

/// `prep disks --json`: the removable/USB disks a stick could be written to, with the reason a
/// disk is refused today (mounted, too small for `needed`). Fixed disks are never listed.
pub fn disks_json(needed: u64) -> Result<String, String> {
    let listing = sh(
        &[
            "lsblk",
            "-P",
            "-b",
            "-o",
            "PATH,TYPE,SIZE,RM,TRAN,MOUNTPOINTS,MODEL,PKNAME",
        ],
        "lsblk",
    )?;
    Ok(disks_to_json(&devices_from_lsblk(&listing), needed))
}

pub fn disks_to_json(devs: &[Device], needed: u64) -> String {
    use super::model::jstr;
    let rows: Vec<String> = devs
        .iter()
        .filter(|d| d.removable || d.tran == "usb")
        .map(|d| {
            format!(
                "{{\"path\": {}, \"size\": {}, \"model\": {}, \"tran\": {}, \"refused\": {}}}",
                jstr(&d.path),
                d.size,
                jstr(d.model.trim()),
                jstr(&d.tran),
                refuse(d, needed, false)
                    .map(|r| jstr(&r))
                    .unwrap_or_else(|| "null".into())
            )
        })
        .collect();
    format!("{{\"disks\": [{}]}}\n", rows.join(", "))
}

/// Why `dev` must not be written (None: it may).
pub fn refuse(dev: &Device, needed: u64, force: bool) -> Option<String> {
    if !dev.mounted.is_empty() {
        return Some(format!(
            "{} has mounted file systems ({}): unmount them first",
            dev.path,
            dev.mounted.join(" ")
        ));
    }
    if dev.size < needed {
        return Some(format!(
            "{} is too small ({} needed)",
            dev.path,
            super::parse::human(needed)
        ));
    }
    if !(dev.removable || dev.tran == "usb") && !force {
        return Some(format!(
            "{} is not a removable or USB disk ({}); pass --force-fixed-disk if you are sure",
            dev.path, dev.model
        ));
    }
    None
}

/// First sector of the answers partition: after the image, 1 MiB aligned.
pub fn part_start(iso_bytes: u64) -> u64 {
    let s = iso_bytes.div_ceil(512);
    s.div_ceil(2048) * 2048
}

fn sh(argv: &[&str], what: &str) -> Result<String, String> {
    let o = Command::new(argv[0])
        .args(&argv[1..])
        .env("LC_ALL", "C")
        .stdin(Stdio::null())
        .output()
        .map_err(|e| format!("{what}: {e}"))?;
    if !o.status.success() {
        return Err(format!(
            "{what} failed: {}",
            String::from_utf8_lossy(&o.stderr).trim()
        ));
    }
    Ok(String::from_utf8_lossy(&o.stdout).into_owned())
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct UsbOpts {
    pub iso: PathBuf,
    pub target: PathBuf,
    pub answers: PathBuf,
    pub bundle: Option<PathBuf>,
    pub yes: bool,
    pub force_fixed: bool,
}

/// Programs `write_usb` runs, with the package that ships them on Arch-based systems.
pub const STICK_TOOLS: &[(&str, &str)] = &[
    ("dd", "coreutils"),
    ("sfdisk", "util-linux"),
    ("mkfs.fat", "dosfstools"),
    ("mcopy", "mtools"),
];

/// The tools of `STICK_TOOLS` that `present` does not find, as an install hint (empty: all
/// there). Checked before anything is written: a stick erased and then left without its
/// answers partition is worse than no stick (VM 2026-12-07: mkfs.fat missing on a default
/// install, after dd had already run).
pub fn missing_tools(present: &dyn Fn(&str) -> bool) -> String {
    let missing: Vec<&(&str, &str)> = STICK_TOOLS.iter().filter(|(p, _)| !present(p)).collect();
    if missing.is_empty() {
        return String::new();
    }
    let progs: Vec<&str> = missing.iter().map(|(p, _)| *p).collect();
    let mut pkgs: Vec<&str> = missing.iter().map(|(_, k)| *k).collect();
    pkgs.dedup();
    format!(
        "missing {}: install them first (pacman -S {}); nothing was written",
        progs.join(", "),
        pkgs.join(" ")
    )
}

fn on_path(name: &str) -> bool {
    std::env::var_os("PATH")
        .and_then(|p| p.into_string().ok())
        .unwrap_or_else(|| "/usr/bin:/bin:/usr/sbin:/sbin".into())
        .split(':')
        .any(|d| crate::is_executable(&Path::new(d).join(name)))
}

/// Write the stick (or image file). Returns a one-line summary.
pub fn write_usb(o: &UsbOpts) -> Result<String, String> {
    let missing = missing_tools(&on_path);
    if !missing.is_empty() {
        return Err(missing);
    }
    let iso_len = fs::metadata(&o.iso)
        .map_err(|e| format!("{}: {e}", o.iso.display()))?
        .len();
    let start = part_start(iso_len);
    let blen = match &o.bundle {
        Some(b) => fs::metadata(b)
            .map_err(|e| format!("{}: {e}", b.display()))?
            .len(),
        None => 0,
    };
    let size = part_mib(blen) * 2048;
    let needed = (start + size) * 512;
    let t = o.target.display().to_string();
    // a /dev path that is not there (the stick got another name when it was replugged) is an
    // error, never an image file to create: that once wrote 2.2 GB into /dev (RAM)
    if t.starts_with("/dev/") && !o.target.exists() || t.starts_with("/dev/") && o.target.is_file()
    {
        return Err(format!(
            "{t} does not exist: the stick may have another name now (lsblk -o PATH,SIZE,TRAN,MODEL)"
        ));
    }
    let is_file = o.target.is_file() || !o.target.exists();
    if is_file {
        if o.target.exists() && !o.yes {
            return Err(format!("{t} exists: pass --yes to overwrite it"));
        }
    } else {
        let listing = sh(
            &[
                "lsblk",
                "-P",
                "-b",
                "-o",
                "PATH,TYPE,SIZE,RM,TRAN,MOUNTPOINTS,MODEL,PKNAME",
            ],
            "lsblk",
        )?;
        let dev = device_from_lsblk(&listing, &t).ok_or(format!("{t} is not a whole disk"))?;
        if let Some(why) = refuse(&dev, needed, o.force_fixed) {
            return Err(why);
        }
        if !o.yes {
            return Err(format!(
                "this ERASES {t} ({} {}): pass --yes",
                dev.model,
                super::parse::human(dev.size)
            ));
        }
    }
    // 1. the image, byte for byte
    let mut args = vec![
        format!("if={}", o.iso.display()),
        format!("of={t}"),
        "bs=4M".into(),
        "status=progress".into(),
    ];
    args.push(if is_file {
        "conv=fsync".into()
    } else {
        "oflag=direct".into()
    });
    let st = Command::new("dd")
        .args(&args)
        .status()
        .map_err(|e| format!("dd: {e}"))?;
    if !st.success() {
        return Err("dd failed".into());
    }
    if is_file {
        let f = fs::OpenOptions::new()
            .write(true)
            .open(&o.target)
            .map_err(|e| e.to_string())?;
        f.set_len(needed).map_err(|e| e.to_string())?;
    }
    // 2. the answers partition after the image (MBR slot 3, FAT)
    let mut sf = Command::new("sfdisk")
        .args(["--append", "--no-reread", "--no-tell-kernel", &t])
        .stdin(Stdio::piped())
        .stdout(Stdio::null())
        .stderr(Stdio::piped())
        .spawn()
        .map_err(|e| format!("sfdisk: {e}"))?;
    sf.stdin
        .take()
        .ok_or("sfdisk: no stdin")?
        .write_all(format!("start={start}, size={size}, type=c\n").as_bytes())
        .map_err(|e| e.to_string())?;
    let out = sf.wait_with_output().map_err(|e| e.to_string())?;
    if !out.status.success() {
        return Err(format!(
            "sfdisk failed: {}",
            String::from_utf8_lossy(&out.stderr).trim()
        ));
    }
    // 3. a FAT file system inside it and the files, without mounting (mtools)
    let off = (start * 512).to_string();
    let fat = if size / 2048 > 1024 { "32" } else { "16" };
    sh(
        &[
            "mkfs.fat",
            // -I: a real stick already has the ISO's own partitions by now, and mkfs.fat
            // refuses to write at an offset on a partitioned disk without it (real run 2026-12-16)
            "-I",
            "-F",
            fat,
            "-n",
            USB_LABEL,
            "--offset",
            &start.to_string(),
            &t,
            &(size / 2).to_string(),
        ],
        "mkfs.fat",
    )?;
    let img = format!("{t}@@{off}");
    sh(
        &[
            "mcopy",
            "-o",
            "-i",
            &img,
            &o.answers.display().to_string(),
            "::/answers.toml",
        ],
        "mcopy answers",
    )?;
    if let Some(b) = &o.bundle {
        sh(
            &[
                "mcopy",
                "-o",
                "-i",
                &img,
                &b.display().to_string(),
                "::/bundle.age",
            ],
            "mcopy bundle",
        )?;
    }
    let _ = sh(&["sync"], "sync");
    if !is_file {
        let _ = sh(&["partprobe", &t], "partprobe");
    }
    Ok(format!(
        "{t}: Samurai ISO + {USB_LABEL} partition (answers{}); boot it and the installer starts migration mode",
        if o.bundle.is_some() { " + bundle" } else { "" }
    ))
}
