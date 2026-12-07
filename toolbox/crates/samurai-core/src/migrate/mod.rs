//! `samurai migrate`: move an Arch-based system to Samurai OS without copying bulk data
//! (docs/MIGRATION.md). `scan` is read-only; `export` writes an encrypted bundle of small state;
//! `import` applies a bundle on the new system, idempotently and item by item.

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
  help                         this text

Run scan with sudo to see root-only state (Tailscale encryption, Docker, NM secrets);
secrets are listed by path, size and public fingerprint only.
";

#[derive(Debug, PartialEq, Eq)]
pub enum Cmd {
    Scan { json: bool, sizes: bool },
    Help,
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
    }
}
