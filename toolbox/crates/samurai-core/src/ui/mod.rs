//! `samurai ui` (Toolbox "Desktop"): the Samurai desktop's look, kept in
//! `~/.config/samurai/ui.json` (`corners`, `barScale`, `widgetScale`; the desktop's Appearance
//! menu writes the same file). Thin on purpose: it validates the three values, keeps any other
//! simple key the file already holds and refuses to rewrite a file it cannot read back whole.
//! `restart-shell` and the layout listing hand over to `samurai desktop`.

use crate::health::json_escape;
use crate::health::system::System;

pub const USAGE: &str = "usage: samurai ui <command>

  show [--json]                  corners, bar scale and widget scale in effect
  set corners <sharp|rounded>    window and widget corners
  set bar-scale <0.7-2.0>        text size of the bars and the start menu
  set widget-scale <0.7-2.0>     text size inside the desktop widgets
  reset                          back to the defaults (sharp, 1.0, 1.0); the old file is kept as .bak
  restart-shell                  restart plasmashell so the desktop reloads (windows stay open)
  layout                         the widgets (panes) on the Samurai desktop

Works on your own account (~/.config/samurai/ui.json); no root.
";

pub const DEFAULT_CORNERS: &str = "sharp";

#[derive(Debug, Clone, PartialEq)]
pub enum Cmd {
    Help,
    Show { json: bool },
    Corners(String),
    BarScale(f64),
    WidgetScale(f64),
    Reset,
    RestartShell,
    Layout,
}

pub fn parse_scale(s: &str) -> Result<f64, String> {
    let v: f64 = s
        .parse()
        .ok()
        .filter(|v: &f64| v.is_finite())
        .ok_or_else(|| format!("{s:?} is not a number"))?;
    if !(0.7..=2.0).contains(&v) {
        return Err("a scale is a number from 0.7 to 2.0".into());
    }
    Ok((v * 100.0).round() / 100.0)
}

pub fn parse_args(args: &[String]) -> Result<Cmd, String> {
    let mut json = false;
    let mut words: Vec<&str> = Vec::new();
    for a in args {
        match a.as_str() {
            "-h" | "--help" => return Ok(Cmd::Help),
            "--json" => json = true,
            s if s.starts_with('-') && s.parse::<f64>().is_err() => {
                return Err(format!("unknown option: {s}"))
            }
            s => words.push(s),
        }
    }
    match words.as_slice() {
        [] | ["help"] => Ok(Cmd::Help),
        ["show"] => Ok(Cmd::Show { json }),
        _ if json => Err("--json only applies to show".into()),
        ["set", "corners", c @ ("sharp" | "rounded")] => Ok(Cmd::Corners((*c).to_string())),
        ["set", "corners", other] => Err(format!("corners are sharp or rounded, not {other:?}")),
        ["set", "bar-scale", v] => Ok(Cmd::BarScale(parse_scale(v)?)),
        ["set", "widget-scale", v] => Ok(Cmd::WidgetScale(parse_scale(v)?)),
        ["reset"] => Ok(Cmd::Reset),
        ["restart-shell"] => Ok(Cmd::RestartShell),
        ["layout"] => Ok(Cmd::Layout),
        _ => Err("expected: show | set corners|bar-scale|widget-scale <value> | reset | restart-shell | layout".into()),
    }
}

// ------------------------------------------------------------------------------- flat JSON

/// A value of the flat object `ui.json` holds.
#[derive(Debug, Clone, PartialEq)]
pub enum Val {
    Str(String),
    Num(String),
    Bool(bool),
}

/// Parse `{"a": "x", "b": 1.5, "c": true}`. Anything nested, null or escaped is an error: the
/// caller then refuses to rewrite the file rather than lose data.
pub fn parse_flat(text: &str) -> Result<Vec<(String, Val)>, String> {
    let bad = || "ui.json is not a flat JSON object this tool can rewrite safely".to_string();
    let t = text.trim();
    let body = t
        .strip_prefix('{')
        .and_then(|x| x.strip_suffix('}'))
        .ok_or_else(bad)?
        .trim();
    let mut out = Vec::new();
    let mut rest = body;
    while !rest.is_empty() {
        let r = rest.strip_prefix('"').ok_or_else(bad)?;
        let end = r.find('"').ok_or_else(bad)?;
        let key = &r[..end];
        if key.contains('\\') {
            return Err(bad());
        }
        let r = r[end + 1..]
            .trim_start()
            .strip_prefix(':')
            .ok_or_else(bad)?
            .trim_start();
        let (val, after) = if let Some(s) = r.strip_prefix('"') {
            let e = s.find('"').ok_or_else(bad)?;
            if s[..e].contains('\\') {
                return Err(bad());
            }
            (Val::Str(s[..e].to_string()), &s[e + 1..])
        } else {
            let e = r.find(',').unwrap_or(r.len());
            let raw = r[..e].trim();
            let v = match raw {
                "true" => Val::Bool(true),
                "false" => Val::Bool(false),
                n if n.parse::<f64>().is_ok() => Val::Num(n.to_string()),
                _ => return Err(bad()),
            };
            (v, &r[e..])
        };
        out.push((key.to_string(), val));
        let after = after.trim_start();
        rest = match after.strip_prefix(',') {
            Some(x) => x.trim_start(),
            None if after.is_empty() => "",
            None => return Err(bad()),
        };
    }
    Ok(out)
}

pub fn render_flat(items: &[(String, Val)]) -> String {
    let rows: Vec<String> = items
        .iter()
        .map(|(k, v)| {
            let v = match v {
                Val::Str(s) => format!("\"{}\"", json_escape(s)),
                Val::Num(n) => n.clone(),
                Val::Bool(b) => b.to_string(),
            };
            format!("  \"{}\": {v}", json_escape(k))
        })
        .collect();
    format!("{{\n{}\n}}\n", rows.join(",\n"))
}

/// The look in effect, with the defaults the desktop uses for a missing key.
#[derive(Debug, Clone, PartialEq)]
pub struct Look {
    pub corners: String,
    pub bar_scale: f64,
    pub widget_scale: f64,
}

pub fn look(items: &[(String, Val)]) -> Look {
    let get = |k: &str| items.iter().find(|(n, _)| n == k).map(|(_, v)| v);
    let num = |k: &str| match get(k) {
        Some(Val::Num(n)) => n.parse::<f64>().ok().map(|v| v.clamp(0.7, 2.0)),
        _ => None,
    };
    Look {
        corners: match get("corners") {
            Some(Val::Str(s)) if s == "rounded" => "rounded".into(),
            _ => DEFAULT_CORNERS.into(),
        },
        bar_scale: num("barScale").unwrap_or(1.0),
        widget_scale: num("widgetScale").unwrap_or(1.0),
    }
}

fn path(home: &str) -> Result<String, String> {
    if !home.starts_with('/') || home.contains("..") || home == "/" {
        return Err("no home directory".into());
    }
    Ok(format!("{home}/.config/samurai/ui.json"))
}

fn load(sys: &dyn System, file: &str) -> Result<Vec<(String, Val)>, String> {
    match sys.read(file) {
        None => Ok(Vec::new()),
        Some(t) if t.trim().is_empty() => Ok(Vec::new()),
        Some(t) => parse_flat(&t),
    }
}

fn put(items: &mut Vec<(String, Val)>, key: &str, v: Val) {
    match items.iter_mut().find(|(k, _)| k == key) {
        Some(slot) => slot.1 = v,
        None => items.push((key.to_string(), v)),
    }
}

fn num_text(v: f64) -> String {
    let s = format!("{v:.2}");
    s.trim_end_matches('0').trim_end_matches('.').to_string()
}

pub fn run(sys: &dyn System, cmd: &Cmd, home: &str) -> Result<String, String> {
    match cmd {
        Cmd::Help => Ok(USAGE.to_string()),
        Cmd::Show { json } => {
            let l = look(&load(sys, &path(home)?).unwrap_or_default());
            if *json {
                return Ok(format!(
                    "{{\"corners\":\"{}\",\"barScale\":{},\"widgetScale\":{}}}\n",
                    l.corners,
                    num_text(l.bar_scale),
                    num_text(l.widget_scale)
                ));
            }
            Ok(format!(
                "corners          {}\nbar scale        {}\nwidget scale     {}\n",
                l.corners,
                num_text(l.bar_scale),
                num_text(l.widget_scale)
            ))
        }
        Cmd::Corners(_) | Cmd::BarScale(_) | Cmd::WidgetScale(_) => {
            let file = path(home)?;
            let mut items = load(sys, &file)?;
            let what = match cmd {
                Cmd::Corners(c) => {
                    put(&mut items, "corners", Val::Str(c.clone()));
                    format!("corners {c}")
                }
                Cmd::BarScale(v) => {
                    put(&mut items, "barScale", Val::Num(num_text(*v)));
                    format!("bar scale {}", num_text(*v))
                }
                Cmd::WidgetScale(v) => {
                    put(&mut items, "widgetScale", Val::Num(num_text(*v)));
                    format!("widget scale {}", num_text(*v))
                }
                _ => String::new(),
            };
            // the desktop's own menu always writes all three; keep the file complete too
            let l = look(&items);
            put(&mut items, "corners", Val::Str(l.corners));
            put(&mut items, "barScale", Val::Num(num_text(l.bar_scale)));
            put(
                &mut items,
                "widgetScale",
                Val::Num(num_text(l.widget_scale)),
            );
            let dir = format!("{home}/.config/samurai");
            if !sys.exists(&dir) {
                sys.run("mkdir", &["-p", &dir])
                    .ok_or("mkdir is not available")?;
            }
            sys.write(&file, &render_flat(&items))?;
            Ok(format!(
                "done: {what}; the desktop picks it up within a few seconds\n"
            ))
        }
        Cmd::Reset => {
            let file = path(home)?;
            let Some(old) = sys.read(&file) else {
                return Ok("nothing to reset: the defaults are already in use\n".into());
            };
            sys.write(&format!("{file}.bak"), &old)?;
            sys.remove(&file)?;
            Ok("done: back to the defaults (the old file is ui.json.bak)\n".into())
        }
        Cmd::RestartShell => run_samurai(sys, &["desktop", "restart"]),
        Cmd::Layout => run_samurai(sys, &["desktop", "layout"]),
    }
}

fn run_samurai(sys: &dyn System, args: &[&str]) -> Result<String, String> {
    match sys.run("samurai", args) {
        Some(o) if o.code == 0 => Ok(if o.stdout.is_empty() {
            "done\n".to_string()
        } else {
            o.stdout
        }),
        Some(o) => Err(format!("samurai {} exited {}", args.join(" "), o.code)),
        None => Err("samurai is not installed".into()),
    }
}

/// Entry point for the `samurai` binary: exit code 0 ok, 1 failed, 2 usage.
pub fn main(args: &[String]) -> i32 {
    use crate::health::system::RealSystem;
    let cmd = match parse_args(args) {
        Ok(c) => c,
        Err(e) => {
            eprintln!("samurai ui: {e}\n");
            eprint!("{USAGE}");
            return 2;
        }
    };
    let home = std::env::var("HOME").unwrap_or_default();
    match run(&RealSystem, &cmd, &home) {
        Ok(text) => {
            print!("{text}");
            0
        }
        Err(e) => {
            eprintln!("samurai ui: {e}");
            1
        }
    }
}

#[cfg(test)]
mod tests;
