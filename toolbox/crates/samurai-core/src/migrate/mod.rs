//! `samurai migrate`: move an Arch-based system to Samurai OS without copying bulk data
//! (docs/MIGRATION.md). `scan` is read-only; `export` writes an encrypted bundle of small state;
//! `import` applies a bundle on the new system, idempotently and item by item.

pub mod answers;
pub mod bundle;
pub mod import;
pub mod model;
pub mod parse;
pub mod pkgmap;
pub mod scan;
#[cfg(test)]
mod tests;

pub const USAGE: &str = "usage: samurai migrate <command> [options]

commands
  scan [--json] [--no-sizes]   read-only inventory of this system: disks, packages, services,
                               identity (Tailscale, ssh), browsers, Steam, ComfyUI
  export --out FILE [--recipient KEY|--passphrase] [--keep PATH]... [--only IDS] [--skip IDS]
         [--dry-run]           write the encrypted bundle of small state (root). Paths below a
                               --keep tree (a drive or subvolume the reinstall keeps) are not
                               copied, only recorded
  import BUNDLE [--identity FILE] [--root DIR] [--only IDS] [--skip IDS] [--aur] [--dry-run]
                               apply a bundle item by item (root); --root applies to an
                               installed target before its first boot
  answers [--out FILE]         the wizard's default answers.toml for this machine (no secrets)
  help                         this text

IDS: comma separated item ids or prefixes (identity, apps.steam, ...), as shown by scan.

Run scan with sudo to see root-only state (Tailscale encryption, Docker, NM secrets);
secrets are listed by path, size and public fingerprint only.
";

#[derive(Debug, PartialEq, Eq)]
pub enum Cmd {
    Scan { json: bool, sizes: bool },
    Export(bundle::ExportOpts),
    Import(import::ImportOpts),
    Answers { out: Option<String> },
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
            "--dry-run" => o.dry_run = true,
            x => return Err(format!("export: unknown option {x}")),
        }
    }
    if o.out.as_os_str().is_empty() && !o.dry_run {
        return Err("export needs --out FILE".into());
    }
    Ok(Cmd::Export(o))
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
    };
    let mut it = args.iter();
    while let Some(a) = it.next() {
        match a.as_str() {
            "--identity" => o.identity = Some(value(&mut it, a)?.into()),
            "--root" => o.root = value(&mut it, a)?.into(),
            "--only" => o.only = ids(value(&mut it, a)?),
            "--skip" => o.skip = ids(value(&mut it, a)?),
            "--dry-run" => o.dry_run = true,
            "--aur" => o.aur = true,
            x if x.starts_with('-') => return Err(format!("import: unknown option {x}")),
            x if o.bundle.as_os_str().is_empty() => o.bundle = x.into(),
            x => return Err(format!("import: unexpected {x}")),
        }
    }
    if o.bundle.as_os_str().is_empty() {
        return Err("import needs the bundle file".into());
    }
    if !o.root.is_absolute() {
        return Err("--root needs an absolute path".into());
    }
    Ok(Cmd::Import(o))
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
            let (mut json, mut sizes) = (false, true);
            for a in &args[1..] {
                match a.as_str() {
                    "--json" => json = true,
                    "--no-sizes" => sizes = false,
                    o => return Err(format!("scan: unknown option {o}")),
                }
            }
            Ok(Cmd::Scan { json, sizes })
        }
        "export" => parse_export(&args[1..]),
        "import" => parse_import(&args[1..]),
        "answers" => match &args[1..] {
            [] => Ok(Cmd::Answers { out: None }),
            [f, o] if f == "--out" => Ok(Cmd::Answers {
                out: Some(o.clone()),
            }),
            _ => Err("answers [--out FILE]".into()),
        },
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
        Ok(Cmd::Scan { json, sizes }) => {
            let mut ctx = scan::Ctx::from_env();
            ctx.sizes = sizes;
            let inv = scan::scan(&ctx);
            if json {
                print!("{}", model::inventory_json(&inv));
            } else {
                print!("{}", model::inventory_text(&inv));
            }
            0
        }
        Ok(Cmd::Answers { out }) => {
            let mut ctx = scan::Ctx::from_env();
            ctx.sizes = false;
            let text = answers::to_toml(&answers::defaults(&scan::scan(&ctx)));
            match out {
                None => {
                    print!("{text}");
                    0
                }
                Some(f) => match std::fs::write(&f, text) {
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
