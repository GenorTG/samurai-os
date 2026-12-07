//! `samurai openclaw node`: make this machine an OpenClaw node host.
//!
//! Only commands from the official OpenClaw docs are used (docs/cli/node.md,
//! docs/cli/connect.md, docs/install/index.md):
//! - runtime: Node.js + npm from Arch (pacman), the OpenClaw CLI with the documented
//!   `npm install -g openclaw@<version> --allow-scripts=openclaw`, into the user's own
//!   prefix `~/.npm-global` (nothing outside the home; like `samurai upstream`, ADR-0011)
//! - pairing: `openclaw connect <join-url> --service` (join URL from `openclaw devices
//!   join-code` on the Gateway), or `openclaw node install --host ...` followed by approval
//!   on the Gateway (`openclaw devices approve`, `openclaw nodes approve`)
//! - `openclaw node status|identity|uninstall`
//! - `loginctl enable-linger <user>`: the docs' required step for a systemd user service

use std::path::{Path, PathBuf};

pub const USAGE: &str = "usage: samurai openclaw node <command>

commands
  setup [--version V]          (sudo) Node.js + npm from Arch, the OpenClaw CLI for you in
                               ~/.npm-global (default: latest), lingering for the user service
  pair JOIN-URL [--display-name NAME] [--session-host]
                               connect to a Gateway with a join URL (`openclaw devices
                               join-code` on the Gateway) and install the node service
  install --host HOST [--port N] [--tls] [--display-name NAME]
                               install the node service; approve it on the Gateway with
                               `openclaw devices approve` and `openclaw nodes approve`
  status                       service state and this node's identity
  remove                       uninstall the node service (its state stays in ~/.openclaw)
";

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Cmd {
    Setup {
        version: String,
    },
    Pair {
        url: String,
        name: Option<String>,
        session_host: bool,
    },
    Install {
        host: String,
        port: u16,
        tls: bool,
        name: Option<String>,
    },
    Status,
    Remove,
    Help,
}

fn safe_word(s: &str) -> bool {
    !s.is_empty()
        && !s.starts_with('-')
        && s.chars()
            .all(|c| c.is_ascii_alphanumeric() || "._-:/@".contains(c))
}

fn display_name(s: &str) -> Result<String, String> {
    if s.is_empty() || s.len() > 64 || s.starts_with('-') || s.chars().any(|c| c.is_control()) {
        return Err("--display-name: 1-64 printable characters".into());
    }
    Ok(s.to_string())
}

pub fn parse_args(args: &[String]) -> Result<Cmd, String> {
    let rest: Vec<&str> = args.iter().map(String::as_str).collect();
    let rest = match rest.as_slice() {
        ["node", r @ ..] => r.to_vec(),
        [] | ["help" | "--help" | "-h"] => return Ok(Cmd::Help),
        _ => return Err("only `samurai openclaw node ...` exists".into()),
    };
    let Some((sub, opts)) = rest.split_first() else {
        return Ok(Cmd::Help);
    };
    let mut it = opts.iter();
    let mut next = |flag: &str| {
        it.next()
            .map(|s| s.to_string())
            .ok_or(format!("{flag} needs a value"))
    };
    match *sub {
        "setup" => {
            let mut version = "latest".to_string();
            let mut i = 0;
            while i < opts.len() {
                match opts[i] {
                    "--version" => {
                        version = opts
                            .get(i + 1)
                            .ok_or("--version needs a value")?
                            .to_string();
                        i += 1;
                    }
                    x => return Err(format!("setup: unknown option {x}")),
                }
                i += 1;
            }
            if !(version == "latest"
                || version
                    .chars()
                    .all(|c| c.is_ascii_alphanumeric() || ".-".contains(c)))
            {
                return Err("--version: a release such as 2026.12.1, or latest".into());
            }
            Ok(Cmd::Setup { version })
        }
        "pair" => {
            let url = next("pair")?;
            if !(url.starts_with("https://")
                || url.starts_with("http://")
                || url.starts_with("oc-pair://"))
                || !safe_word(&url)
            {
                return Err(
                    "pair needs the join URL from `openclaw devices join-code` (https://...)"
                        .into(),
                );
            }
            let (mut name, mut session_host) = (None, false);
            while let Some(a) = it.next() {
                match *a {
                    "--display-name" => {
                        name = Some(display_name(
                            it.next().ok_or("--display-name needs a value")?,
                        )?)
                    }
                    "--session-host" => session_host = true,
                    x => return Err(format!("pair: unknown option {x}")),
                }
            }
            Ok(Cmd::Pair {
                url,
                name,
                session_host,
            })
        }
        "install" => {
            let (mut host, mut port, mut tls, mut name) = (String::new(), 18789u16, false, None);
            while let Some(a) = it.next() {
                match *a {
                    "--host" => host = it.next().ok_or("--host needs a value")?.to_string(),
                    "--port" => {
                        port = it
                            .next()
                            .ok_or("--port needs a value")?
                            .parse()
                            .map_err(|_| "--port: a number")?
                    }
                    "--tls" => tls = true,
                    "--display-name" => {
                        name = Some(display_name(
                            it.next().ok_or("--display-name needs a value")?,
                        )?)
                    }
                    x => return Err(format!("install: unknown option {x}")),
                }
            }
            if !safe_word(&host) {
                return Err("install needs --host GATEWAY-HOST".into());
            }
            Ok(Cmd::Install {
                host,
                port,
                tls,
                name,
            })
        }
        "status" => Ok(Cmd::Status),
        "remove" => Ok(Cmd::Remove),
        "help" | "--help" | "-h" => Ok(Cmd::Help),
        x => Err(format!("unknown command: node {x}")),
    }
}

/// The user's OpenClaw CLI: on PATH, else the prefix `setup` uses.
pub fn cli(home: &Path, path_hit: Option<PathBuf>) -> PathBuf {
    path_hit.unwrap_or_else(|| home.join(".npm-global/bin/openclaw"))
}

/// argv of the documented commands (the first word is the openclaw CLI).
pub fn argv(cmd: &Cmd, openclaw: &str) -> Vec<Vec<String>> {
    let s = |v: &[&str]| v.iter().map(|x| x.to_string()).collect::<Vec<_>>();
    match cmd {
        Cmd::Pair {
            url,
            name,
            session_host,
        } => {
            let mut a = s(&[openclaw, "connect", url, "--service"]);
            if *session_host {
                a.push("--session-host".into());
            }
            if let Some(n) = name {
                a.extend(["--display-name".to_string(), n.clone()]);
            }
            vec![a]
        }
        Cmd::Install {
            host,
            port,
            tls,
            name,
        } => {
            let mut a = s(&[
                openclaw,
                "node",
                "install",
                "--host",
                host,
                "--port",
                &port.to_string(),
            ]);
            if *tls {
                a.push("--tls".into());
            }
            if let Some(n) = name {
                a.extend(["--display-name".to_string(), n.clone()]);
            }
            vec![a]
        }
        Cmd::Status => vec![
            s(&[openclaw, "node", "status", "--json"]),
            s(&[openclaw, "node", "identity", "--json"]),
        ],
        Cmd::Remove => vec![s(&[openclaw, "node", "uninstall"])],
        Cmd::Setup { .. } | Cmd::Help => vec![],
    }
}

/// The setup steps: (needs root, argv). `user`/`home` are the real user's.
pub fn setup_steps(version: &str, user: &str, home: &Path) -> Vec<(bool, Vec<String>)> {
    let prefix = home.join(".npm-global").display().to_string();
    vec![
        (
            true,
            ["pacman", "-S", "--needed", "--noconfirm", "nodejs", "npm"]
                .map(String::from)
                .to_vec(),
        ),
        (
            false,
            vec![
                "npm".into(),
                "install".into(),
                "-g".into(),
                "--prefix".into(),
                prefix,
                format!("openclaw@{version}"),
                "--allow-scripts=openclaw".into(),
            ],
        ),
        (
            true,
            ["loginctl", "enable-linger", user]
                .map(String::from)
                .to_vec(),
        ),
    ]
}

// ---------------------------------------------------------------- running

fn passwd_entry(user: &str) -> Option<(u32, u32, PathBuf)> {
    std::fs::read_to_string("/etc/passwd")
        .ok()?
        .lines()
        .find_map(|l| {
            let f: Vec<&str> = l.split(':').collect();
            (f.len() > 5 && f[0] == user)
                .then(|| Some((f[2].parse().ok()?, f[3].parse().ok()?, PathBuf::from(f[5]))))?
        })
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

fn which(name: &str) -> Option<PathBuf> {
    std::env::var_os("PATH")?
        .to_str()?
        .split(':')
        .map(|d| Path::new(d).join(name))
        .find(|p| crate::is_executable(p))
}

fn run_as(argv: &[String], user: Option<(u32, u32, &Path)>) -> i32 {
    use std::os::unix::process::CommandExt;
    let mut c = std::process::Command::new(&argv[0]);
    c.args(&argv[1..]);
    if let Some((uid, gid, home)) = user {
        c.uid(uid).gid(gid).env("HOME", home);
        // the user's systemd manager: `connect --service` installs a user unit
        c.env("XDG_RUNTIME_DIR", format!("/run/user/{uid}"));
    }
    match c.status() {
        Ok(s) => s.code().unwrap_or(1),
        Err(e) => {
            eprintln!("samurai openclaw: {}: {e}", argv[0]);
            127
        }
    }
}

pub fn main(args: &[String]) -> i32 {
    let cmd = match parse_args(args) {
        Ok(c) => c,
        Err(e) => {
            eprintln!("samurai openclaw: {e}\n");
            eprint!("{USAGE}");
            return 2;
        }
    };
    let root = is_root();
    // the user who owns the node: the sudo caller, or whoever runs this
    let user = std::env::var("SUDO_USER")
        .ok()
        .filter(|u| !u.is_empty() && root)
        .or_else(|| std::env::var("USER").ok());
    let Some(user) = user else {
        eprintln!("samurai openclaw: cannot tell which user the node belongs to");
        return 2;
    };
    let Some((uid, gid, home)) = passwd_entry(&user) else {
        eprintln!("samurai openclaw: {user} is not in /etc/passwd");
        return 2;
    };
    if uid == 0 {
        eprintln!(
            "samurai openclaw: run it as your user (or with sudo from your user), not as root"
        );
        return 2;
    }
    let as_user = root.then_some((uid, gid, home.as_path()));
    match &cmd {
        Cmd::Help => {
            print!("{USAGE}");
            0
        }
        Cmd::Setup { version } => {
            if !root {
                eprintln!("samurai openclaw node setup: run it with sudo (pacman, loginctl)");
                return 3;
            }
            for (needs_root, a) in setup_steps(version, &user, &home) {
                println!("==> {}", a.join(" "));
                let rc = run_as(&a, if needs_root { None } else { as_user });
                if rc != 0 {
                    eprintln!("samurai openclaw node setup: step failed ({rc})");
                    return 1;
                }
            }
            println!("OpenClaw CLI: {}/.npm-global/bin/openclaw\nnext: samurai openclaw node pair <join-url>", home.display());
            0
        }
        _ => {
            let oc = cli(&home, which("openclaw"));
            if !oc.exists() {
                eprintln!("samurai openclaw: no OpenClaw CLI: run `sudo samurai openclaw node setup` first");
                return 3;
            }
            let mut rc = 0;
            for a in argv(&cmd, &oc.display().to_string()) {
                rc = run_as(&a, as_user);
                if rc != 0 {
                    break;
                }
            }
            if rc == 0 {
                match cmd {
                    Cmd::Install { .. } => println!("approve it on the Gateway: openclaw devices list / devices approve <id>, then openclaw nodes pending / nodes approve <id>"),
                    Cmd::Remove => println!("the node service is gone; its identity and settings stay in ~/.openclaw"),
                    _ => {}
                }
            }
            rc
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn p(v: &[&str]) -> Result<Cmd, String> {
        parse_args(&v.iter().map(|s| s.to_string()).collect::<Vec<_>>())
    }

    #[test]
    fn parsing() {
        assert_eq!(
            p(&["node", "setup"]),
            Ok(Cmd::Setup {
                version: "latest".into()
            })
        );
        assert_eq!(
            p(&["node", "setup", "--version", "2026.12.1"]),
            Ok(Cmd::Setup {
                version: "2026.12.1".into()
            })
        );
        assert!(p(&["node", "setup", "--version", "1;rm"]).is_err());
        assert!(p(&["node", "pair", "javascript:x"]).is_err());
        assert!(p(&["node", "pair", "https://gw/j/abc; reboot"]).is_err());
        assert_eq!(
            p(&[
                "node",
                "pair",
                "https://gw.example/j/AbC",
                "--display-name",
                "stealth dragon"
            ]),
            Ok(Cmd::Pair {
                url: "https://gw.example/j/AbC".into(),
                name: Some("stealth dragon".into()),
                session_host: false
            })
        );
        assert!(p(&["node", "install"]).is_err());
        assert_eq!(
            p(&[
                "node",
                "install",
                "--host",
                "genorbox1.tail793f98.ts.net",
                "--port",
                "443",
                "--tls"
            ]),
            Ok(Cmd::Install {
                host: "genorbox1.tail793f98.ts.net".into(),
                port: 443,
                tls: true,
                name: None
            })
        );
        assert!(p(&["gateway"]).is_err());
    }

    #[test]
    fn documented_commands_only() {
        let pair = Cmd::Pair {
            url: "https://g/j/x".into(),
            name: Some("n".into()),
            session_host: true,
        };
        assert_eq!(
            argv(&pair, "oc"),
            vec![vec![
                "oc",
                "connect",
                "https://g/j/x",
                "--service",
                "--session-host",
                "--display-name",
                "n"
            ]]
        );
        let inst = Cmd::Install {
            host: "h".into(),
            port: 18789,
            tls: false,
            name: None,
        };
        assert_eq!(
            argv(&inst, "oc"),
            vec![vec![
                "oc", "node", "install", "--host", "h", "--port", "18789"
            ]]
        );
        assert_eq!(
            argv(&Cmd::Status, "oc")[1],
            vec!["oc", "node", "identity", "--json"]
        );
        assert_eq!(
            argv(&Cmd::Remove, "oc"),
            vec![vec!["oc", "node", "uninstall"]]
        );
        let steps = setup_steps("latest", "g", Path::new("/home/g"));
        assert_eq!(steps[0].1[..2], ["pacman".to_string(), "-S".to_string()]);
        assert!(
            steps[1].1.contains(&"--allow-scripts=openclaw".to_string())
                && steps[1].1.contains(&"/home/g/.npm-global".to_string())
        );
        assert!(!steps[1].0, "npm runs as the user, not root");
        assert_eq!(steps[2].1, vec!["loginctl", "enable-linger", "g"]);
    }
}
