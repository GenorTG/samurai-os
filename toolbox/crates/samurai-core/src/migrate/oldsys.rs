//! The way back after a same-disk migration (docs/MIGRATION.md "Old system").
//!
//! The installer renamed the old system's subvolumes aside (`@` -> `@old-garuda`, ...). This
//! keeps that system bootable:
//! - `entry`: its kernels, microcode and initramfs images are copied from the old root's
//!   `/boot` to `<ESP>/old-<id>/` and an "Old system" entry is appended to Limine's menu
//!   (LAST: Limine boots the first entry). `samurai boot` keeps entries it did not write.
//! - its fstab inside the old root is rewritten for the new subvolume names.
//! - `rollback`: from Samurai or a rescue shell, renames everything back (Samurai's own
//!   subvolumes go aside as `@samurai-rolled-back*`), restores the old fstab and makes the
//!   old entry the default with the original names.
//!
//! The renames are recorded in `/var/lib/samurai/migrate/renames` of the NEW root, one
//! `original renamed` pair per line.

use std::fs;
use std::path::{Path, PathBuf};

pub const TITLE_PREFIX: &str = "/Old system: ";
pub const RENAMES_FILE: &str = "var/lib/samurai/migrate/renames";

/// `@=@old-garuda,@log=@old-garuda_log` (installer fact) -> pairs.
pub fn parse_renames(text: &str) -> Vec<(String, String)> {
    text.split([',', '\n'])
        .filter_map(|p| {
            let p = p.trim();
            let (a, b) = p.split_once('=').or_else(|| p.split_once(' '))?;
            let ok = |s: &str| {
                s.starts_with('@')
                    && s.chars()
                        .all(|c| c.is_ascii_alphanumeric() || "@_.-".contains(c))
            };
            (ok(a) && ok(b.trim())).then(|| (a.to_string(), b.trim().to_string()))
        })
        .collect()
}

/// fstab with `subvol=` tokens mapped through `renames` (both `@x` and `/@x` forms; an
/// unrelated subvolume such as a kept `@home` is untouched).
pub fn map_fstab(fstab: &str, renames: &[(String, String)]) -> String {
    let map = |opt: &str| -> String {
        for (key, slash) in [("subvol=/", true), ("subvol=", false)] {
            if let Some(name) = opt.strip_prefix(key) {
                if let Some((_, to)) = renames.iter().find(|(from, _)| from == name) {
                    return format!("{}{to}", if slash { "subvol=/" } else { "subvol=" });
                }
                return opt.to_string();
            }
        }
        opt.to_string()
    };
    let mut out = String::new();
    for line in fstab.lines() {
        let fields: Vec<&str> = line.split_whitespace().collect();
        if line.trim_start().starts_with('#') || fields.len() < 4 {
            out.push_str(line);
        } else {
            let opts: Vec<String> = fields[3].split(',').map(map).collect();
            let mut f: Vec<String> = fields.iter().map(|s| s.to_string()).collect();
            f[3] = opts.join(",");
            out.push_str(&f.join(" "));
        }
        out.push('\n');
    }
    out
}

/// Comment out fstab entries whose device is gone (the swap partition that became the new
/// ESP): the old system would otherwise wait 90 s for it and come up degraded.
pub fn drop_missing(fstab: &str, present: &dyn Fn(&str) -> bool) -> String {
    let mut out = String::new();
    for line in fstab.lines() {
        let spec = line.split_whitespace().next().unwrap_or("");
        let device =
            spec.starts_with("UUID=") || spec.starts_with("PARTUUID=") || spec.starts_with("/dev/");
        if !line.trim_start().starts_with('#') && device && !present(spec) {
            out.push_str("# removed by the Samurai OS migration (device gone): ");
        }
        out.push_str(line);
        out.push('\n');
    }
    out
}

fn spec_present(spec: &str) -> bool {
    let by = |kind: &str, v: &str| {
        Path::new(&format!("/dev/disk/by-{kind}/{}", v.trim_matches('"'))).exists()
    };
    if let Some(v) = spec.strip_prefix("UUID=") {
        by("uuid", v)
    } else if let Some(v) = spec.strip_prefix("PARTUUID=") {
        by("partuuid", v)
    } else {
        Path::new(spec).exists()
    }
}

/// The old system's kernel command line without root/rootflags (taken from its GRUB setup).
pub fn old_cmdline(default_grub: &str) -> String {
    let line = default_grub
        .lines()
        .find_map(|l| l.trim().strip_prefix("GRUB_CMDLINE_LINUX_DEFAULT="))
        .unwrap_or("")
        .trim_matches(|c| c == '"' || c == '\'');
    line.split_whitespace()
        .filter(|w| {
            !w.starts_with("root=") && !w.starts_with("rootflags=") && !w.starts_with("BOOT_IMAGE=")
        })
        .collect::<Vec<_>>()
        .join(" ")
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct OldKernel {
    pub name: String,
    pub initramfs: String,
}

/// Kernels in the old `/boot` that have an initramfs (`vmlinuz-X` + `initramfs-X.img`).
pub fn old_kernels(names: &[String]) -> Vec<OldKernel> {
    let mut out: Vec<OldKernel> = names
        .iter()
        .filter_map(|n| n.strip_prefix("vmlinuz-"))
        .filter_map(|k| {
            let i = format!("initramfs-{k}.img");
            names.contains(&i).then(|| OldKernel {
                name: k.to_string(),
                initramfs: i,
            })
        })
        .collect();
    out.sort_by(|a, b| a.name.cmp(&b.name));
    out
}

pub const MICROCODE: &[&str] = &["intel-ucode.img", "amd-ucode.img"];

/// limine.conf with the old system's entries replaced by `blocks` (appended last).
pub fn with_old_entries(conf: &str, blocks: &[String]) -> String {
    let mut out = Vec::new();
    let mut skipping = false;
    for line in conf.lines() {
        if line.starts_with('/') {
            skipping = line.starts_with(TITLE_PREFIX);
        }
        if !skipping {
            out.push(line);
        }
    }
    let mut text = out.join("\n");
    text.truncate(text.trim_end().len());
    for b in blocks {
        text.push_str("\n\n");
        text.push_str(b.trim_end());
    }
    text.push('\n');
    text
}

#[allow(clippy::too_many_arguments)]
pub fn entry_block(
    distro: &str,
    k: &OldKernel,
    dir: &str,
    micro: &[String],
    uuid: &str,
    subvol: &str,
    cmdline: &str,
) -> String {
    let mut b = format!(
        "{TITLE_PREFIX}{distro} ({})\n    protocol: linux\n    path: boot():/{dir}/vmlinuz-{}\n    cmdline: root=UUID={uuid} rw rootflags=subvol={subvol}{}{cmdline}\n",
        k.name,
        k.name,
        if cmdline.is_empty() { "" } else { " " }
    );
    for m in micro {
        b.push_str(&format!("    module_path: boot():/{dir}/{m}\n"));
    }
    b.push_str(&format!("    module_path: boot():/{dir}/{}\n", k.initramfs));
    b
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct EntryOpts {
    /// the old root, mounted (read-write: its fstab is rewritten)
    pub old_root: PathBuf,
    /// the new system's root (renames file) and its ESP
    pub new_root: PathBuf,
    pub esp: PathBuf,
    pub conf: PathBuf,
    pub uuid: String,
    pub renames: Vec<(String, String)>,
}

/// Copy the old kernels to the ESP, add the menu entries, fix the old fstab, record renames.
pub fn install_entry(o: &EntryOpts) -> Result<String, String> {
    let os = super::parse::os_release(
        &fs::read_to_string(o.old_root.join("etc/os-release")).unwrap_or_default(),
    );
    let id = os.get("ID").cloned().unwrap_or_else(|| "system".into());
    let distro = os.get("NAME").cloned().unwrap_or_else(|| id.clone());
    let subvol = o
        .renames
        .iter()
        .find(|(f, _)| f == "@")
        .map(|(_, t)| t.clone())
        .ok_or("no rename of @ recorded")?;
    let boot = o.old_root.join("boot");
    let names: Vec<String> = fs::read_dir(&boot)
        .map_err(|e| format!("{}: {e}", boot.display()))?
        .flatten()
        .map(|e| e.file_name().to_string_lossy().into_owned())
        .collect();
    let kernels = old_kernels(&names);
    if kernels.is_empty() {
        return Err(format!("no kernel with an initramfs in {}", boot.display()));
    }
    let micro: Vec<String> = MICROCODE
        .iter()
        .filter(|m| names.iter().any(|n| n == *m))
        .map(|m| m.to_string())
        .collect();
    let dir = format!("old-{id}");
    let target = o.esp.join(&dir);
    fs::create_dir_all(&target).map_err(|e| e.to_string())?;
    let mut copied = Vec::new();
    for k in &kernels {
        copied.push(format!("vmlinuz-{}", k.name));
        copied.push(k.initramfs.clone());
    }
    copied.extend(micro.iter().cloned());
    copy_or_remove(&boot, &target, &copied)?;
    let cmdline =
        old_cmdline(&fs::read_to_string(o.old_root.join("etc/default/grub")).unwrap_or_default());
    let blocks: Vec<String> = kernels
        .iter()
        .map(|k| entry_block(&distro, k, &dir, &micro, &o.uuid, &subvol, &cmdline))
        .collect();
    let conf = fs::read_to_string(&o.conf).map_err(|e| format!("{}: {e}", o.conf.display()))?;
    write_atomic(&o.conf, &with_old_entries(&conf, &blocks))?;
    // the old fstab mounts the renamed subvolumes (original kept beside it)
    let fstab = o.old_root.join("etc/fstab");
    let text = fs::read_to_string(&fstab).unwrap_or_default();
    let orig = o.old_root.join("etc/fstab.pre-migrate");
    if !orig.exists() {
        fs::write(&orig, &text).map_err(|e| e.to_string())?;
    }
    let mapped = map_fstab(&fs::read_to_string(&orig).unwrap_or(text), &o.renames);
    write_atomic(&fstab, &drop_missing(&mapped, &spec_present))?;
    let rec = o.new_root.join(RENAMES_FILE);
    if let Some(p) = rec.parent() {
        fs::create_dir_all(p).map_err(|e| e.to_string())?;
    }
    let lines: String = o
        .renames
        .iter()
        .map(|(a, b)| format!("{a} {b}\n"))
        .collect();
    write_atomic(&rec, &lines)?;
    Ok(format!(
        "{} old-system entr(ies) in {} ({} files in {})",
        blocks.len(),
        o.conf.display(),
        copied.len(),
        target.display()
    ))
}

/// A boot partition filled by half an old kernel would break the new system's next kernel
/// update: all the files or none.
fn copy_or_remove(from: &Path, to: &Path, files: &[String]) -> Result<(), String> {
    for f in files {
        if let Err(e) = fs::copy(from.join(f), to.join(f)) {
            let _ = fs::remove_dir_all(to);
            return Err(format!("{f}: {e}"));
        }
    }
    Ok(())
}

/// Firmware entries of the old system that can only end in a rescue prompt now that its root
/// is renamed: those starting `\EFI\<old id>\`, and the fallback loader on that same partition
/// when the new system has its own. Input is `efibootmgr -v`; returns (number, label).
pub fn dead_entries(listing: &str, old_id: &str, new_esp: &str) -> Vec<(String, String)> {
    let entries: Vec<(String, String, String, String)> = listing
        .lines()
        .filter_map(|l| {
            let rest = l.strip_prefix("Boot")?;
            let num = rest.get(..4)?;
            let (star, rest) = rest.get(4..)?.split_at_checked(1)?;
            if !num.chars().all(|c| c.is_ascii_hexdigit()) || star != "*" {
                return None;
            }
            let (label, path) = rest.trim_start().split_once('\t')?;
            let path = path.to_ascii_lowercase();
            let part = path
                .split_once(",gpt,")
                .and_then(|(_, p)| p.split(',').next())
                .unwrap_or("")
                .to_string();
            Some((num.to_string(), label.trim().to_string(), part, path))
        })
        .filter(|e| !e.3.contains("microsoft") && !e.1.to_ascii_lowercase().contains("samurai"))
        .collect();
    let own = format!("\\efi\\{}\\", old_id.to_ascii_lowercase());
    let old_parts: Vec<&str> = entries
        .iter()
        .filter(|e| e.3.contains(&own))
        .map(|e| e.2.as_str())
        .collect();
    entries
        .iter()
        .filter(|e| {
            e.3.contains(&own)
                || (e.3.contains("\\efi\\boot\\bootx64.efi")
                    && old_parts.contains(&e.2.as_str())
                    && !e.2.eq_ignore_ascii_case(new_esp))
        })
        .map(|e| (e.0.clone(), e.1.clone()))
        .collect()
}

/// Switch those entries off (never delete: `efibootmgr -b N -a` brings one back). The old
/// system stays in Limine's menu.
pub fn retire_dead_entries(o: &EntryOpts) -> String {
    let run = super::scan::run;
    let esp = o.esp.display().to_string();
    let new_esp = run(&["findmnt", "-no", "PARTUUID", &esp]).unwrap_or_default();
    let id = super::parse::os_release(
        &fs::read_to_string(o.old_root.join("etc/os-release")).unwrap_or_default(),
    )
    .get("ID")
    .cloned()
    .unwrap_or_default();
    let listing = run(&["efibootmgr", "-v"]).unwrap_or_default();
    if new_esp.trim().is_empty() || id.is_empty() || id == "samurai" {
        return "firmware boot entries left as they are".into();
    }
    let off: Vec<String> = dead_entries(&listing, &id, new_esp.trim())
        .into_iter()
        .filter(|(n, _)| run(&["efibootmgr", "-b", n, "-A"]).is_some())
        .map(|(n, l)| format!("{l} (back with: sudo efibootmgr -b {n} -a)"))
        .collect();
    if off.is_empty() {
        "no dead firmware boot entry found".into()
    } else {
        format!(
            "switched off dead boot entries: {}. Boot \"SamuraiOS\"; the old system is in its menu",
            off.join(", ")
        )
    }
}

fn write_atomic(path: &Path, text: &str) -> Result<(), String> {
    let tmp = path.with_extension("migrate-tmp");
    fs::write(&tmp, text).map_err(|e| format!("{}: {e}", tmp.display()))?;
    if let Ok(m) = fs::metadata(path) {
        let _ = fs::set_permissions(&tmp, m.permissions());
    }
    fs::rename(&tmp, path).map_err(|e| format!("{}: {e}", path.display()))
}

/// The renames that undo a migration: Samurai's subvolumes aside, then the old names back.
/// `present` = top-level subvolume names now.
pub fn rollback_plan(
    renames: &[(String, String)],
    present: &[String],
) -> Result<Vec<(String, String)>, String> {
    let mut steps = Vec::new();
    for (orig, renamed) in renames {
        if !present.contains(renamed) {
            return Err(format!(
                "{renamed} is gone: the old system cannot be restored"
            ));
        }
        if present.contains(orig) {
            let aside = format!(
                "@samurai-rolled-back{}",
                if orig == "@" {
                    String::new()
                } else {
                    format!("_{}", &orig[1..])
                }
            );
            if present.contains(&aside) {
                return Err(format!(
                    "{aside} already exists: an earlier rollback left it"
                ));
            }
            steps.push((orig.clone(), aside));
        }
    }
    for (orig, renamed) in renames {
        steps.push((renamed.clone(), orig.clone()));
    }
    Ok(steps)
}

/// limine.conf after a rollback: the old system first and on the original names.
pub fn rollback_conf(conf: &str, old_subvol: &str) -> String {
    let mut blocks: Vec<(bool, Vec<String>)> = Vec::new();
    let mut preamble = Vec::new();
    for line in conf.lines() {
        if line.starts_with('/') {
            blocks.push((line.starts_with(TITLE_PREFIX), vec![line.to_string()]));
        } else if let Some((_, b)) = blocks.last_mut() {
            b.push(line.to_string());
        } else {
            preamble.push(line.to_string());
        }
    }
    let fix = |l: &String| {
        l.replace(
            &format!("rootflags=subvol={old_subvol}"),
            "rootflags=subvol=@",
        )
    };
    let mut out = preamble;
    for (is_old, b) in blocks
        .iter()
        .filter(|(o, _)| *o)
        .chain(blocks.iter().filter(|(o, _)| !*o))
    {
        if out.last().is_some_and(|l| !l.trim().is_empty()) {
            out.push(String::new());
        }
        out.extend(b.iter().map(|l| if *is_old { fix(l) } else { l.clone() }));
    }
    let mut t = out.join("\n");
    t.truncate(t.trim_end().len());
    t.push('\n');
    t
}

/// `samurai migrate rollback`: undo the subvolume renames on the running system's btrfs.
pub fn rollback(yes: bool) -> Result<String, String> {
    use super::scan::run;
    let renames = parse_renames(
        &fs::read_to_string(Path::new("/").join(RENAMES_FILE))
            .map_err(|e| format!("/{RENAMES_FILE}: {e} (not a migrated system?)"))?,
    );
    let old_subvol = renames
        .iter()
        .find(|(f, _)| f == "@")
        .map(|(_, t)| t.clone())
        .ok_or("no rename of @ recorded")?;
    let src = run(&["findmnt", "-no", "SOURCE,FSTYPE", "/"]).ok_or("findmnt / failed")?;
    let mut w = src.split_whitespace();
    let (dev, fstype) = (w.next().unwrap_or(""), w.next().unwrap_or(""));
    if fstype != "btrfs" {
        return Err("the root file system is not btrfs".into());
    }
    let dev = dev.split('[').next().unwrap_or(dev);
    let top = PathBuf::from("/run/samurai-migrate-rollback");
    fs::create_dir_all(&top).map_err(|e| e.to_string())?;
    run(&["mount", "-o", "subvolid=5", dev, &top.display().to_string()])
        .ok_or("cannot mount the btrfs top level")?;
    let result = (|| {
        let present: Vec<String> = fs::read_dir(&top)
            .map_err(|e| e.to_string())?
            .flatten()
            .map(|e| e.file_name().to_string_lossy().into_owned())
            .collect();
        let steps = rollback_plan(&renames, &present)?;
        let mut text: String = steps
            .iter()
            .map(|(a, b)| format!("  rename {a} -> {b}\n"))
            .collect();
        if !yes {
            return Ok(format!("rollback would do:\n{text}  then: old fstab restored, the old system first in the boot menu\nrun again with --yes, then reboot"));
        }
        for (a, b) in &steps {
            fs::rename(top.join(a), top.join(b)).map_err(|e| format!("rename {a} -> {b}: {e}"))?;
        }
        let old_etc = top.join("@/etc");
        let orig = old_etc.join("fstab.pre-migrate");
        if orig.is_file() {
            // the original names are back, but a device the migration consumed (the swap
            // partition that became the ESP) stays gone: keep it commented out
            let text = fs::read_to_string(&orig).map_err(|e| e.to_string())?;
            write_atomic(&old_etc.join("fstab"), &drop_missing(&text, &spec_present))?;
        }
        let conf = Path::new(super::super::boot::LIMINE_CONF);
        let c = fs::read_to_string(conf).map_err(|e| format!("{}: {e}", conf.display()))?;
        write_atomic(conf, &rollback_conf(&c, &old_subvol))?;
        let _ = run(&["sync"]);
        text.push_str(
            "done: reboot to start the old system (Samurai stays as @samurai-rolled-back*)\n",
        );
        Ok(text)
    })();
    let _ = run(&["umount", &top.display().to_string()]);
    result
}

#[cfg(test)]
mod copy_tests {
    use super::*;

    #[test]
    fn only_the_dead_entries_of_the_old_system_are_switched_off() {
        let l = "BootOrder: 0000\n\
Boot0000* SamuraiOS\tHD(3,GPT,new-esp,0x1,0x2)/File(\\EFI\\BOOT\\BOOTX64.EFI)\n\
Boot0001* Garuda\tHD(1,GPT,old-esp,0x1,0x2)/File(\\EFI\\Garuda\\grubx64.efi)\n\
Boot0002* UEFI OS\tHD(1,GPT,old-esp,0x1,0x2)/File(\\EFI\\BOOT\\BOOTX64.EFI)\n\
Boot0003* Windows Boot Manager\tHD(1,GPT,old-esp,0x1,0x2)/File(\\EFI\\Microsoft\\Boot\\bootmgfw.efi)\n\
Boot0004* USB\tHD(1,GPT,stick,0x1,0x2)/File(\\EFI\\BOOT\\BOOTX64.EFI)\n";
        let dead: Vec<String> = dead_entries(l, "garuda", "new-esp")
            .into_iter()
            .map(|e| e.0)
            .collect();
        assert_eq!(dead, vec!["0001", "0002"]);
        // a shared boot partition: its fallback loader is now ours
        assert_eq!(dead_entries(l, "garuda", "old-esp").len(), 1);
    }

    #[test]
    fn a_failed_copy_leaves_nothing_on_the_esp() {
        let d = std::env::temp_dir().join(format!("mig-espcopy-{}", std::process::id()));
        let (from, to) = (d.join("boot"), d.join("esp/old-x"));
        fs::create_dir_all(&from).unwrap();
        fs::create_dir_all(&to).unwrap();
        fs::write(from.join("vmlinuz-linux"), "k").unwrap();
        let files = vec![
            "vmlinuz-linux".to_string(),
            "initramfs-linux.img".to_string(),
        ];
        assert!(copy_or_remove(&from, &to, &files).is_err());
        assert!(!to.exists());
        fs::remove_dir_all(&d).unwrap();
    }
}
