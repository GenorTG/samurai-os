//! `samurai migrate`: move an Arch-based system to Samurai OS without copying bulk data
//! (docs/MIGRATION.md). `scan` is read-only; `export` writes an encrypted bundle of small state;
//! `import` applies a bundle on the new system, idempotently and item by item.

pub mod answers;
pub mod apps;
pub mod bundle;
pub mod checklist;
pub mod conflicts;
pub mod fwcarry;
pub mod homefix;
pub mod import;
pub mod leftover;
pub mod model;
pub mod offline;
pub mod oldsys;
pub mod parse;
pub mod parts;
pub mod pkgmap;
pub mod pkgsafe;
pub mod prep;
pub mod scan;
#[cfg(test)]
mod tests;
pub mod unitcheck;

pub const USAGE: &str = "usage: samurai migrate <command> [options]

commands
  scan [--json] [--no-sizes] [--out FILE]
                               read-only inventory of this system: disks, packages, services,
                               identity (Tailscale, ssh), browsers, Steam, ComfyUI
  export --out FILE [--recipient KEY|--passphrase] [--keep PATH]... [--only IDS] [--skip IDS]
         [--omit KEY]... [--dry-run]
                               write the encrypted bundle of small state (root). Paths below a
                               --keep tree (a drive or subvolume the reinstall keeps) are not
                               copied, only recorded
  import BUNDLE [--identity FILE] [--root DIR] [--only IDS] [--skip IDS] [--omit KEY]... [--aur] [--dry-run]
  import --from-root OLD [--keep-machine-id] [--root DIR] [--only IDS] [--skip IDS] [--omit KEY]... [--dry-run]
                               installer, same-disk btrfs: read the old root (mounted read-only)
                               instead of a bundle
                               apply a bundle item by item (root); --root applies to an
                               installed target before its first boot
  prep fetch --dir DIR [--offline]
                               download the latest ISO; SHA256SUMS signature (build key) and
                               checksums are checked before anything is kept
  prep disks [--json]          removable/USB disks a stick can be written to (JSON), with the
                               reason one is refused (mounted, too small)
  prep usb --iso F --target DEV|IMG --answers F [--bundle F] [--yes] [--force-fixed-disk]
                               write the migration stick: the ISO + a SAMURAI-MIG partition
                               with the answers (and the bundle for another disk/machine)
  rollback [--yes]             undo a same-disk migration: the old system's subvolumes get their
                               names back, it becomes the default boot entry (preview first)
  old-system --old-root D --esp D --conf F --uuid U --renames R [--new-root D]
                               installer: keep the renamed old system bootable from Limine
  answers [--out FILE] [--desktop samurai|your-kde] [--encryption none|reencrypt-in-place
          --backup-confirmed] [--skip IDS] [--add IDS] [--drop-pkg P,..] [--keep-pkg P,..]
          [--chaotic|--no-chaotic] [--exclude NAMES] [--omit KEY]... [--keep-entry KEY]...
                               the wizard's answers.toml for this machine (no secrets): the
                               defaults plus the given choices
  help                         this text

IDS: comma separated item ids or prefixes (identity, apps.steam, ...), as shown by scan.
KEY: one entry of an item, <item-id>:<path or unit> (config.etc-modified:/etc/pipewire/x.conf),
     one per flag (paths may hold commas). answers omits the conflict check's base and
     conflict entries by default; --keep-entry takes one back.

Run scan with sudo to see root-only state (Tailscale encryption, Docker, NM secrets);
secrets are listed by path, size and public fingerprint only.
";

#[derive(Debug, PartialEq, Eq)]
pub enum Cmd {
    Scan {
        json: bool,
        sizes: bool,
        out: Option<String>,
    },
    Export(bundle::ExportOpts),
    Import(import::ImportOpts),
    OldSystem(oldsys::EntryOpts),
    Rollback {
        yes: bool,
    },
    Answers {
        out: Option<String>,
        choices: answers::Choices,
    },
    /// `answers --show FILE`: a saved answers file as JSON (for the app's "load")
    AnswersShow(String),
    PrepFetch {
        dir: std::path::PathBuf,
        offline: bool,
    },
    PrepUsb(prep::UsbOpts),
    PrepDisks,
    Help,
}

fn ids(v: &str) -> Vec<String> {
    v.split(',')
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(str::to_string)
        .collect()
}

fn value<'a>(it: &mut std::slice::Iter<'a, String>, flag: &str) -> Result<&'a String, String> {
    it.next().ok_or_else(|| format!("{flag} needs a value"))
}

fn parse_export(args: &[String]) -> Result<Cmd, String> {
    let mut o = bundle::ExportOpts {
        out: std::path::PathBuf::new(),
        only: vec![],
        skip: vec![],
        keep: vec![],
        encrypt: bundle::Encrypt::Passphrase,
        dry_run: false,
        omit: vec![],
    };
    let mut it = args.iter();
    while let Some(a) = it.next() {
        match a.as_str() {
            "--out" => o.out = value(&mut it, a)?.into(),
            "--recipient" => o.encrypt = bundle::Encrypt::Recipient(value(&mut it, a)?.clone()),
            "--passphrase" => o.encrypt = bundle::Encrypt::Passphrase,
            "--keep" => {
                let k = value(&mut it, a)?;
                if !k.starts_with('/') {
                    return Err("--keep needs an absolute path".into());
                }
                o.keep.push(k.trim_end_matches('/').to_string());
            }
            "--only" => o.only = ids(value(&mut it, a)?),
            "--skip" => o.skip = ids(value(&mut it, a)?),
            "--omit" => o.omit.push(omit_key(&mut it, a)?),
            "--dry-run" => o.dry_run = true,
            x => return Err(format!("export: unknown option {x}")),
        }
    }
    if o.out.as_os_str().is_empty() && !o.dry_run {
        return Err("export needs --out FILE".into());
    }
    Ok(Cmd::Export(o))
}

/// one `<item-id>:<entry>` per flag: never comma-split, a path may hold commas
fn omit_key(it: &mut std::slice::Iter<'_, String>, flag: &str) -> Result<String, String> {
    let k = value(it, flag)?;
    answers::valid_omit_key(k).map_err(|e| format!("{flag}: {e}"))?;
    Ok(k.clone())
}

fn parse_import(args: &[String]) -> Result<Cmd, String> {
    let mut o = import::ImportOpts {
        bundle: std::path::PathBuf::new(),
        identity: None,
        root: "/".into(),
        only: vec![],
        skip: vec![],
        dry_run: false,
        aur: false,
        from_root: None,
        keep_machine_id: false,
        exclude: vec![],
        omit: vec![],
    };
    let mut it = args.iter();
    while let Some(a) = it.next() {
        match a.as_str() {
            "--identity" => o.identity = Some(value(&mut it, a)?.into()),
            "--root" => o.root = value(&mut it, a)?.into(),
            "--only" => o.only = ids(value(&mut it, a)?),
            "--skip" => o.skip = ids(value(&mut it, a)?),
            "--omit" => o.omit.push(omit_key(&mut it, a)?),
            "--dry-run" => o.dry_run = true,
            "--aur" => o.aur = true,
            "--from-root" => o.from_root = Some(value(&mut it, a)?.into()),
            "--keep-machine-id" => o.keep_machine_id = true,
            "--exclude" => {
                for id in ids(value(&mut it, a)?) {
                    if !import::EXCLUSIONS.iter().any(|(e, _, _)| *e == id) {
                        return Err(format!("--exclude: unknown {id} (known: openclaw-node)"));
                    }
                    o.exclude.push(id);
                }
            }
            x if x.starts_with('-') => return Err(format!("import: unknown option {x}")),
            x if o.bundle.as_os_str().is_empty() => o.bundle = x.into(),
            x => return Err(format!("import: unexpected {x}")),
        }
    }
    if o.bundle.as_os_str().is_empty() == o.from_root.is_none() {
        return Err("import needs the bundle file, or --from-root DIR (not both)".into());
    }
    if !o.root.is_absolute() {
        return Err("--root needs an absolute path".into());
    }
    Ok(Cmd::Import(o))
}

fn parse_prep(args: &[String]) -> Result<Cmd, String> {
    let Some(sub) = args.first() else {
        return Err("prep fetch|usb".into());
    };
    let mut it = args[1..].iter();
    match sub.as_str() {
        "fetch" => {
            let (mut dir, mut offline) = (None, false);
            while let Some(a) = it.next() {
                match a.as_str() {
                    "--dir" => dir = Some(value(&mut it, a)?.into()),
                    "--offline" => offline = true,
                    x => return Err(format!("prep fetch: unknown option {x}")),
                }
            }
            Ok(Cmd::PrepFetch {
                dir: dir.ok_or("prep fetch needs --dir")?,
                offline,
            })
        }
        "disks" => match it.as_slice() {
            [] => Ok(Cmd::PrepDisks),
            [j] if j == "--json" => Ok(Cmd::PrepDisks),
            _ => Err("prep disks [--json]".into()),
        },
        "usb" => {
            let mut o = prep::UsbOpts {
                iso: Default::default(),
                target: Default::default(),
                answers: Default::default(),
                bundle: None,
                yes: false,
                force_fixed: false,
            };
            while let Some(a) = it.next() {
                match a.as_str() {
                    "--iso" => o.iso = value(&mut it, a)?.into(),
                    "--target" => o.target = value(&mut it, a)?.into(),
                    "--answers" => o.answers = value(&mut it, a)?.into(),
                    "--bundle" => o.bundle = Some(value(&mut it, a)?.into()),
                    "--yes" => o.yes = true,
                    "--force-fixed-disk" => o.force_fixed = true,
                    x => return Err(format!("prep usb: unknown option {x}")),
                }
            }
            for (v, n) in [
                (&o.iso, "--iso"),
                (&o.target, "--target"),
                (&o.answers, "--answers"),
            ] {
                if v.as_os_str().is_empty() {
                    return Err(format!("prep usb needs {n}"));
                }
            }
            Ok(Cmd::PrepUsb(o))
        }
        x => Err(format!("prep: unknown command {x}")),
    }
}

/// The report holds no secret contents (paths, sizes, public fingerprints): 0644, owned by the
/// user who ran sudo so they can read, move or delete it.
fn write_report(path: &str, text: &str) -> std::io::Result<()> {
    use std::os::unix::fs::OpenOptionsExt;
    let mut f = std::fs::OpenOptions::new()
        .write(true)
        .create(true)
        .truncate(true)
        .mode(0o644)
        .open(path)?;
    std::io::Write::write_all(&mut f, text.as_bytes())?;
    let id = |k: &str| std::env::var(k).ok().and_then(|v| v.parse::<u32>().ok());
    if let (Some(u), Some(g)) = (id("SUDO_UID"), id("SUDO_GID")) {
        let _ = std::os::unix::fs::lchown(path, Some(u), Some(g));
    }
    Ok(())
}

fn is_root() -> bool {
    std::fs::read_to_string("/proc/self/status")
        .ok()
        .and_then(|s| {
            s.lines()
                .find(|l| l.starts_with("Uid:"))
                .map(|l| l.split_whitespace().nth(2) == Some("0"))
        })
        .unwrap_or(false)
}

pub fn parse_args(args: &[String]) -> Result<Cmd, String> {
    let Some(first) = args.first() else {
        return Ok(Cmd::Help);
    };
    match first.as_str() {
        "scan" => {
            let (mut json, mut sizes, mut out) = (false, true, None);
            let mut it = args[1..].iter();
            while let Some(a) = it.next() {
                match a.as_str() {
                    "--json" => json = true,
                    "--no-sizes" => sizes = false,
                    "--out" => out = Some(value(&mut it, a)?.clone()),
                    o => return Err(format!("scan: unknown option {o}")),
                }
            }
            // a report file is always JSON: the wizard reads it
            Ok(Cmd::Scan {
                json: json || out.is_some(),
                sizes,
                out,
            })
        }
        "export" => parse_export(&args[1..]),
        "import" => parse_import(&args[1..]),
        "prep" => parse_prep(&args[1..]),
        "rollback" => match &args[1..] {
            [] => Ok(Cmd::Rollback { yes: false }),
            [y] if y == "--yes" => Ok(Cmd::Rollback { yes: true }),
            _ => Err("rollback [--yes]".into()),
        },
        "old-system" => {
            let mut o = oldsys::EntryOpts {
                old_root: Default::default(),
                new_root: "/".into(),
                esp: Default::default(),
                conf: Default::default(),
                uuid: String::new(),
                renames: vec![],
            };
            let mut it = args[1..].iter();
            while let Some(a) = it.next() {
                match a.as_str() {
                    "--old-root" => o.old_root = value(&mut it, a)?.into(),
                    "--new-root" => o.new_root = value(&mut it, a)?.into(),
                    "--esp" => o.esp = value(&mut it, a)?.into(),
                    "--conf" => o.conf = value(&mut it, a)?.into(),
                    "--uuid" => o.uuid = value(&mut it, a)?.clone(),
                    "--renames" => o.renames = oldsys::parse_renames(value(&mut it, a)?),
                    x => return Err(format!("old-system: unknown option {x}")),
                }
            }
            if o.old_root.as_os_str().is_empty()
                || o.esp.as_os_str().is_empty()
                || o.conf.as_os_str().is_empty()
                || o.uuid.is_empty()
                || o.renames.is_empty()
            {
                return Err("old-system needs --old-root --esp --conf --uuid --renames".into());
            }
            Ok(Cmd::OldSystem(o))
        }
        "answers" if args.get(1).map(String::as_str) == Some("--show") => match args.get(2) {
            Some(f) => Ok(Cmd::AnswersShow(f.clone())),
            None => Err("answers --show needs a file".into()),
        },
        "answers" => {
            let mut out = None;
            let mut c = answers::Choices::default();
            let mut it = args[1..].iter();
            while let Some(a) = it.next() {
                match a.as_str() {
                    "--out" => out = Some(value(&mut it, a)?.clone()),
                    "--desktop" => c.desktop = Some(value(&mut it, a)?.clone()),
                    "--encryption" => {
                        c.encryption = Some(answers::parse_encryption(value(&mut it, a)?)?)
                    }
                    "--backup-confirmed" => c.backup_confirmed = true,
                    "--skip" => c.skip.extend(ids(value(&mut it, a)?)),
                    "--add" => c.add.extend(ids(value(&mut it, a)?)),
                    "--drop-pkg" => c.drop_pkgs.extend(ids(value(&mut it, a)?)),
                    "--keep-pkg" => c.keep_pkgs.extend(ids(value(&mut it, a)?)),
                    "--chaotic" => c.chaotic = Some(true),
                    "--no-chaotic" => c.chaotic = Some(false),
                    "--exclude" => c.exclude.extend(ids(value(&mut it, a)?)),
                    "--omit" => c.omit.push(omit_key(&mut it, a)?),
                    "--keep-entry" => c.keep_entry.push(omit_key(&mut it, a)?),
                    x => return Err(format!("answers: unknown option {x}")),
                }
            }
            Ok(Cmd::Answers { out, choices: c })
        }
        "help" | "--help" | "-h" => Ok(Cmd::Help),
        o => Err(format!("unknown command: {o}")),
    }
}

pub fn main(args: &[String]) -> i32 {
    match parse_args(args) {
        Err(e) => {
            eprintln!("samurai migrate: {e}\n");
            eprint!("{USAGE}");
            2
        }
        Ok(Cmd::Help) => {
            print!("{USAGE}");
            0
        }
        Ok(Cmd::Scan { json, sizes, out }) => {
            let mut ctx = scan::Ctx::from_env();
            ctx.sizes = sizes;
            let inv = scan::scan(&ctx);
            let text = if json {
                model::inventory_json(&inv)
            } else {
                model::inventory_text(&inv)
            };
            match out {
                None => {
                    print!("{text}");
                    0
                }
                Some(f) => match write_report(&f, &text) {
                    Ok(()) => {
                        println!("report written: {f}");
                        0
                    }
                    Err(e) => {
                        eprintln!("samurai migrate scan: {f}: {e}");
                        1
                    }
                },
            }
        }
        Ok(Cmd::OldSystem(o)) => match oldsys::install_entry(&o) {
            Ok(t) => {
                println!("{t}");
                // only now that the old system has a way in through Limine
                println!("{}", oldsys::retire_dead_entries(&o));
                0
            }
            Err(e) => {
                eprintln!("samurai migrate old-system: {e}");
                1
            }
        },
        Ok(Cmd::Rollback { yes }) => {
            if !is_root() {
                eprintln!("samurai migrate rollback: run it with sudo");
                return 3;
            }
            match oldsys::rollback(yes) {
                Ok(t) => {
                    print!("{t}");
                    0
                }
                Err(e) => {
                    eprintln!("samurai migrate rollback: {e}");
                    1
                }
            }
        }
        Ok(Cmd::PrepFetch { dir, offline }) => match prep::fetch_iso(&dir, offline) {
            Ok(p) => {
                println!("verified: {}", p.display());
                0
            }
            Err(e) => {
                eprintln!("samurai migrate prep fetch: {e}");
                1
            }
        },
        // a 4 GiB stick holds the online ISO (~2 GiB) and the answers partition
        Ok(Cmd::PrepDisks) => match prep::disks_json(4_000_000_000) {
            Ok(j) => {
                print!("{j}");
                0
            }
            Err(e) => {
                eprintln!("samurai migrate prep disks: {e}");
                1
            }
        },
        Ok(Cmd::PrepUsb(o)) => match prep::write_usb(&o) {
            Ok(s) => {
                println!("{s}");
                0
            }
            Err(e) => {
                eprintln!("samurai migrate prep usb: {e}");
                1
            }
        },
        Ok(Cmd::AnswersShow(f)) => match std::fs::read_to_string(&f)
            .map_err(|e| format!("{f}: {e}"))
            .and_then(|t| answers::show_json(&t))
        {
            Ok(j) => {
                println!("{j}");
                0
            }
            Err(e) => {
                eprintln!("samurai migrate answers --show: {e}");
                1
            }
        },
        Ok(Cmd::Answers { out, choices }) => {
            let mut ctx = scan::Ctx::from_env();
            ctx.sizes = false;
            let mut a = answers::defaults(&scan::scan(&ctx));
            if let Err(e) = answers::apply(&mut a, &choices) {
                eprintln!("samurai migrate answers: {e}");
                return 2;
            }
            if let Err(e) = answers::check_partitions(&a) {
                eprintln!("samurai migrate answers: {e}");
                return 2;
            }
            let text = answers::to_toml(&a);
            match out {
                None => {
                    print!("{text}");
                    0
                }
                Some(f) => match std::path::Path::new(&f)
                    .parent()
                    .filter(|p| !p.as_os_str().is_empty())
                    .map_or(Ok(()), std::fs::create_dir_all)
                    .and_then(|()| std::fs::write(&f, text))
                {
                    Ok(()) => 0,
                    Err(e) => {
                        eprintln!("samurai migrate answers: {f}: {e}");
                        1
                    }
                },
            }
        }
        Ok(Cmd::Export(o)) => {
            if !is_root() {
                eprintln!("samurai migrate export: run it with sudo (it reads /etc/shadow, host keys, Tailscale)");
                return 3;
            }
            let mut ctx = scan::Ctx::from_env();
            ctx.sizes = false;
            let inv = scan::scan(&ctx);
            let plan = bundle::plan(&inv, &o, &ctx.home);
            println!("export from {} ({}):", inv.host, inv.distro);
            print!("{}", bundle::render_plan(&plan, &inv));
            if o.dry_run {
                println!("dry run: nothing written");
                return 0;
            }
            match bundle::write(&inv, &plan, &o) {
                Ok(n) => {
                    print!("{}", bundle::summary_line(n, &o.out));
                    0
                }
                Err(e) => {
                    eprintln!("samurai migrate export: {e}");
                    1
                }
            }
        }
        Ok(Cmd::Import(o)) => {
            if !is_root() {
                eprintln!("samurai migrate import: run it with sudo");
                return 3;
            }
            match import::run(&o) {
                Ok(r) => {
                    let failed = r
                        .iter()
                        .filter(|(_, x)| matches!(x, import::Outcome::Failed(_)))
                        .count();
                    println!(
                        "{} item(s), {failed} failed{}",
                        r.len(),
                        if o.dry_run {
                            " (dry run: nothing changed)"
                        } else {
                            ""
                        }
                    );
                    i32::from(failed > 0)
                }
                Err(e) => {
                    eprintln!("samurai migrate import: {e}");
                    1
                }
            }
        }
    }
}
