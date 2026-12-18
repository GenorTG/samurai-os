//! `samurai services` (Toolbox "Services & startup"): list and control systemd units, and show
//! what slows the boot down.
//!
//! System units need root and refuse the few units whose loss ends the session or the machine;
//! user units (`--user`) run as the caller and need no protection. Unit names are validated
//! (`name.service|timer|socket`, plain characters) before a command is built, and every command is
//! a fixed argv, so a name can never become an option.

use crate::health::json_escape;
use crate::health::system::System;
use crate::security::is_root;

pub const USAGE: &str = "usage: samurai services <command> [--user]

  list [--failed] [--search TEXT] [--json]   services, timers and sockets with state and enablement
  start|stop|restart <unit>                  control a unit now
  enable|disable <unit>                      start it at boot (and now) / stop starting it (and stop it)
  reset-failed [<unit>]                      clear the failed state
  blame [--top N] [--json]                   what the last boot spent its time on

--user works on your own units (no root). System units need root; the units the session depends
on (dbus, logind, journald, udev, polkit, the display manager, getty, user@) are never stopped or
disabled from here. <unit> is name.service, name.timer or name.socket.
";

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Verb {
    Start,
    Stop,
    Restart,
    Enable,
    Disable,
}

impl Verb {
    fn word(self) -> &'static str {
        match self {
            Verb::Start => "start",
            Verb::Stop => "stop",
            Verb::Restart => "restart",
            Verb::Enable => "enable",
            Verb::Disable => "disable",
        }
    }
    fn takes_service_away(self) -> bool {
        matches!(self, Verb::Stop | Verb::Restart | Verb::Disable)
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Cmd {
    Help,
    List {
        user: bool,
        failed: bool,
        search: Option<String>,
        json: bool,
    },
    Act {
        user: bool,
        verb: Verb,
        unit: String,
    },
    ResetFailed {
        user: bool,
        unit: Option<String>,
    },
    Blame {
        user: bool,
        top: usize,
        json: bool,
    },
}

/// `name.service|.timer|.socket`: letters, digits and `- _ . @ : \`, not starting with `-`.
pub fn valid_unit(s: &str) -> bool {
    const SUFFIXES: [&str; 3] = [".service", ".timer", ".socket"];
    s.len() <= 120
        && !s.starts_with(['-', '.'])
        && SUFFIXES.iter().any(|e| s.len() > e.len() && s.ends_with(e))
        && s.chars()
            .all(|c| c.is_ascii_alphanumeric() || "-_.@:\\".contains(c))
}

/// System units that must stay: stopping them ends the session, the bus or the machine.
pub fn protected(unit: &str) -> bool {
    const FIXED: [&str; 14] = [
        "dbus.service",
        "dbus.socket",
        "dbus-broker.service",
        "systemd-logind.service",
        "systemd-journald.service",
        "systemd-journald.socket",
        "systemd-udevd.service",
        "systemd-udevd-control.socket",
        "polkit.service",
        "sddm.service",
        "gdm.service",
        "lightdm.service",
        "plasmalogin.service",
        "samurai-desktopd.service",
    ];
    FIXED.contains(&unit)
        || [
            "user@",
            "user-runtime-dir@",
            "getty@",
            "autovt@",
            "serial-getty@",
        ]
        .iter()
        .any(|p| unit.starts_with(p))
}

pub fn parse_args(args: &[String]) -> Result<Cmd, String> {
    let (mut user, mut failed, mut json) = (false, false, false);
    let (mut search, mut top) = (None, 25usize);
    let mut words: Vec<&str> = Vec::new();
    let mut it = args.iter().map(String::as_str);
    while let Some(a) = it.next() {
        match a {
            "-h" | "--help" => return Ok(Cmd::Help),
            "--user" => user = true,
            "--failed" => failed = true,
            "--json" => json = true,
            "--search" => {
                let t = it.next().ok_or("--search needs a text")?;
                if t.len() > 60 || t.chars().any(char::is_control) {
                    return Err("invalid search text".into());
                }
                search = Some(t.to_string());
            }
            "--top" => {
                top = it
                    .next()
                    .and_then(|n| n.parse().ok())
                    .filter(|n| (1..=200).contains(n))
                    .ok_or("--top needs a number from 1 to 200")?;
            }
            s if s.starts_with('-') => return Err(format!("unknown option: {s}")),
            s => words.push(s),
        }
    }
    let unit = |u: &str| {
        if valid_unit(u) {
            Ok(u.to_string())
        } else {
            Err(format!(
                "invalid unit name {u:?}: expected name.service, name.timer or name.socket"
            ))
        }
    };
    let verb = |w: &str| match w {
        "start" => Some(Verb::Start),
        "stop" => Some(Verb::Stop),
        "restart" => Some(Verb::Restart),
        "enable" => Some(Verb::Enable),
        "disable" => Some(Verb::Disable),
        _ => None,
    };
    match words.as_slice() {
        [] | ["help"] => Ok(Cmd::Help),
        ["list"] => Ok(Cmd::List {
            user,
            failed,
            search,
            json,
        }),
        ["blame"] => Ok(Cmd::Blame { user, top, json }),
        _ if failed || search.is_some() => Err("--failed and --search only apply to list".into()),
        [v, u] if verb(v).is_some() && !json => Ok(Cmd::Act {
            user,
            verb: verb(v).unwrap_or(Verb::Start),
            unit: unit(u)?,
        }),
        ["reset-failed"] if !json => Ok(Cmd::ResetFailed { user, unit: None }),
        ["reset-failed", u] if !json => Ok(Cmd::ResetFailed {
            user,
            unit: Some(unit(u)?),
        }),
        _ => Err("expected: list | start|stop|restart|enable|disable <unit> | reset-failed [unit] | blame".into()),
    }
}

// ------------------------------------------------------------------------------------ parsers

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Unit {
    pub name: String,
    pub active: String,
    pub sub: String,
    pub enabled: String,
    pub description: String,
}

fn strip_marker(line: &str) -> &str {
    line.trim_start()
        .trim_start_matches(['●', '○', '*', '×'])
        .trim_start()
}

/// Merge `list-units --all` rows (`UNIT LOAD ACTIVE SUB DESCRIPTION`) with `list-unit-files` rows
/// (`UNIT STATE [PRESET]`). Template files (`foo@.service`) are left out.
pub fn parse_units(units: &str, files: &str) -> Vec<Unit> {
    let mut out: Vec<Unit> = Vec::new();
    for line in files.lines() {
        let mut w = strip_marker(line).split_whitespace();
        if let (Some(name), Some(state)) = (w.next(), w.next()) {
            if valid_unit(name) && !name.contains("@.") {
                out.push(Unit {
                    name: name.to_string(),
                    active: "inactive".into(),
                    sub: "dead".into(),
                    enabled: state.to_string(),
                    description: String::new(),
                });
            }
        }
    }
    for line in units.lines() {
        let mut w = strip_marker(line).split_whitespace();
        let (Some(name), Some(load), Some(active), Some(sub)) =
            (w.next(), w.next(), w.next(), w.next())
        else {
            continue;
        };
        if !valid_unit(name) || name.contains("@.") || load == "not-found" {
            continue;
        }
        let description = w.collect::<Vec<_>>().join(" ");
        match out.iter_mut().find(|u| u.name == name) {
            Some(u) => {
                u.active = active.to_string();
                u.sub = sub.to_string();
                u.description = description;
            }
            None => out.push(Unit {
                name: name.to_string(),
                active: active.to_string(),
                sub: sub.to_string(),
                enabled: "transient".into(),
                description,
            }),
        }
    }
    out.sort_by(|a, b| a.name.cmp(&b.name));
    out
}

/// Seconds from a systemd duration such as `1min 2.345s`, `340ms`, `12us`.
pub fn parse_duration(text: &str) -> Option<f64> {
    let mut total = 0.0;
    let mut seen = false;
    for token in text.split_whitespace() {
        let split = token.find(|c: char| !(c.is_ascii_digit() || c == '.'))?;
        let (num, unit) = token.split_at(split);
        let n: f64 = num.parse().ok()?;
        total += n * match unit {
            "us" => 1e-6,
            "ms" => 1e-3,
            "s" => 1.0,
            "min" => 60.0,
            "h" => 3600.0,
            "d" => 86400.0,
            _ => return None,
        };
        seen = true;
    }
    seen.then_some(total)
}

/// `systemd-analyze blame` rows as (seconds, unit), slowest first as printed.
pub fn parse_blame(out: &str) -> Vec<(f64, String)> {
    out.lines()
        .filter_map(|line| {
            let line = line.trim();
            let at = line.rfind(' ')?;
            let (time, name) = line.split_at(at);
            let name = name.trim();
            valid_unit(name).then(|| Some((parse_duration(time)?, name.to_string())))?
        })
        .collect()
}

// -------------------------------------------------------------------------------------- run

fn ctl<'a>(user: bool, rest: &[&'a str]) -> Vec<&'a str> {
    let mut v: Vec<&str> = Vec::new();
    if user {
        v.push("--user");
    }
    v.extend_from_slice(rest);
    v
}

fn list(
    sys: &dyn System,
    user: bool,
    failed: bool,
    search: Option<&str>,
    json: bool,
) -> Result<String, String> {
    let kinds = "service,timer,socket";
    let units = sys
        .run(
            "systemctl",
            &ctl(
                user,
                &[
                    "list-units",
                    "--all",
                    "--type",
                    kinds,
                    "--plain",
                    "--no-legend",
                    "--no-pager",
                ],
            ),
        )
        .ok_or("systemctl is not installed")?;
    let files = sys
        .run(
            "systemctl",
            &ctl(
                user,
                &[
                    "list-unit-files",
                    "--type",
                    kinds,
                    "--no-legend",
                    "--no-pager",
                ],
            ),
        )
        .map_or(String::new(), |o| o.stdout);
    let needle = search.map(str::to_lowercase);
    let rows: Vec<Unit> = parse_units(&units.stdout, &files)
        .into_iter()
        .filter(|u| !failed || u.active == "failed")
        .filter(|u| {
            needle.as_ref().is_none_or(|n| {
                u.name.to_lowercase().contains(n) || u.description.to_lowercase().contains(n)
            })
        })
        .collect();
    if json {
        let items: Vec<String> = rows
            .iter()
            .map(|u| {
                format!(
                    "{{\"unit\":\"{}\",\"active\":\"{}\",\"sub\":\"{}\",\"enabled\":\"{}\",\"description\":\"{}\",\"protected\":{}}}",
                    json_escape(&u.name),
                    json_escape(&u.active),
                    json_escape(&u.sub),
                    json_escape(&u.enabled),
                    json_escape(&u.description),
                    !user && protected(&u.name)
                )
            })
            .collect();
        return Ok(format!(
            "{{\"scope\":\"{}\",\"units\":[{}]}}\n",
            if user { "user" } else { "system" },
            items.join(",")
        ));
    }
    let mut text = String::new();
    for u in &rows {
        text.push_str(&format!(
            "{:<44} {:<9} {:<9} {:<9} {}\n",
            u.name, u.active, u.sub, u.enabled, u.description
        ));
    }
    text.push_str(&format!("{} unit(s)\n", rows.len()));
    Ok(text)
}

fn check_scope(sys: &dyn System, user: bool, what: &str) -> Result<(), String> {
    match (user, is_root(sys)) {
        (true, true) => Err("--user units belong to your own account: run without sudo".into()),
        (false, false) => Err(format!(
            "{what} of system units needs root (try: sudo samurai services ...)"
        )),
        _ => Ok(()),
    }
}

fn blame(sys: &dyn System, user: bool, top: usize, json: bool) -> Result<String, String> {
    let out = sys
        .run("systemd-analyze", &ctl(user, &["blame", "--no-pager"]))
        .filter(|o| o.code == 0)
        .ok_or("systemd-analyze blame is not available")?;
    let summary = sys
        .run("systemd-analyze", &ctl(user, &["time", "--no-pager"]))
        .map(|o| o.stdout.lines().next().unwrap_or("").trim().to_string())
        .unwrap_or_default();
    let rows: Vec<(f64, String)> = parse_blame(&out.stdout).into_iter().take(top).collect();
    if json {
        let items: Vec<String> = rows
            .iter()
            .map(|(s, n)| {
                format!(
                    "{{\"unit\":\"{}\",\"seconds\":{s:.3},\"protected\":{}}}",
                    json_escape(n),
                    !user && protected(n)
                )
            })
            .collect();
        return Ok(format!(
            "{{\"summary\":\"{}\",\"units\":[{}]}}\n",
            json_escape(&summary),
            items.join(",")
        ));
    }
    let mut text = format!("{summary}\n");
    for (s, n) in rows {
        text.push_str(&format!("{s:>8.3}s  {n}\n"));
    }
    Ok(text)
}

pub fn run(sys: &dyn System, cmd: &Cmd) -> Result<String, String> {
    match cmd {
        Cmd::Help => Ok(USAGE.to_string()),
        Cmd::List {
            user,
            failed,
            search,
            json,
        } => list(sys, *user, *failed, search.as_deref(), *json),
        Cmd::Blame { user, top, json } => blame(sys, *user, *top, *json),
        Cmd::Act { user, verb, unit } => {
            check_scope(sys, *user, verb.word())?;
            if !user && verb.takes_service_away() && protected(unit) {
                return Err(format!(
                    "{unit} keeps the session or the machine running: not {} from here",
                    match verb {
                        Verb::Stop => "stopped",
                        Verb::Restart => "restarted",
                        _ => "disabled",
                    }
                ));
            }
            let args: Vec<&str> = match verb {
                Verb::Enable | Verb::Disable => vec![verb.word(), "--now", "--", unit],
                _ => vec![verb.word(), "--", unit],
            };
            match sys.run("systemctl", &ctl(*user, &args)) {
                Some(o) if o.code == 0 => Ok(format!("done: {} {unit}\n", verb.word())),
                Some(o) => Err(format!(
                    "systemctl {} {unit} exited {}",
                    verb.word(),
                    o.code
                )),
                None => Err("systemctl is not installed".into()),
            }
        }
        Cmd::ResetFailed { user, unit } => {
            check_scope(sys, *user, "reset-failed")?;
            let mut args = vec!["reset-failed"];
            if let Some(u) = unit {
                args.extend(["--", u.as_str()]);
            }
            match sys.run("systemctl", &ctl(*user, &args)) {
                Some(o) if o.code == 0 => Ok("done: failed state cleared\n".to_string()),
                Some(o) => Err(format!("systemctl reset-failed exited {}", o.code)),
                None => Err("systemctl is not installed".into()),
            }
        }
    }
}

/// Entry point for the `samurai` binary: exit code 0 ok, 1 failed, 2 usage.
pub fn main(args: &[String]) -> i32 {
    use crate::health::system::RealSystem;
    let cmd = match parse_args(args) {
        Ok(c) => c,
        Err(e) => {
            eprintln!("samurai services: {e}\n");
            eprint!("{USAGE}");
            return 2;
        }
    };
    match run(&RealSystem, &cmd) {
        Ok(text) => {
            print!("{text}");
            0
        }
        Err(e) => {
            eprintln!("samurai services: {e}");
            1
        }
    }
}

#[cfg(test)]
mod tests;
