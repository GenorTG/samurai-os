// SPDX-FileCopyrightText: 2026 Samurai OS contributors
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
//! Session state the widgets used to get from shell scripts: the gaming switches
//! (gaming.sh status, every 5 s) and the media player (media.sh status -> up to eight
//! playerctl processes every 3 s). Read here over the session bus and procfs.

use crate::messaging::proxy;
use serde::Serialize;
use std::collections::HashMap;
use std::path::Path;
use zbus::blocking::Connection;
use zbus::zvariant::OwnedValue;

#[derive(Serialize, Clone, PartialEq, Default, Debug)]
pub struct Gaming {
    /// tool -> installed (steam, gamemoderun, mangohud, gamescope, heroic, protonup-qt)
    pub tools: HashMap<String, bool>,
    pub mode: bool,
    pub overlay: bool,
    pub overlay_live: bool,
    pub steam_running: bool,
    pub power: String,
}

#[derive(Serialize, Clone, PartialEq, Default, Debug)]
pub struct Media {
    pub player: String,
    pub state: String,
    pub title: String,
    pub artist: String,
    pub album: String,
    pub art: String,
    pub pos: Option<u64>,
    pub len: Option<u64>,
}

const TOOLS: &[&str] = &["steam", "gamemoderun", "mangohud", "gamescope", "heroic", "protonup-qt"];

fn on_path(name: &str) -> bool {
    std::env::var("PATH")
        .unwrap_or_else(|_| "/usr/local/bin:/usr/bin".into())
        .split(':')
        .chain(["/usr/bin"])
        .any(|d| Path::new(d).join(name).is_file())
}

fn is_steam(pid: u32) -> bool {
    std::fs::read_to_string(format!("/proc/{pid}/comm")).is_ok_and(|c| c.trim() == "steam")
}

/// Steam's pid, cached: a full /proc walk only when the cached pid is gone, and at most
/// every 6 s while Steam is not running.
fn steam_pid() -> Option<u32> {
    use std::sync::Mutex;
    use std::time::{Duration, Instant};
    static CACHE: Mutex<(Option<u32>, Option<Instant>)> = Mutex::new((None, None));
    let mut c = CACHE.lock().unwrap();
    if let Some(pid) = c.0 {
        if is_steam(pid) {
            return Some(pid);
        }
    }
    if c.0.is_none() && c.1.is_some_and(|t| t.elapsed() < Duration::from_secs(6)) {
        return None;
    }
    let found = scan_steam();
    *c = (found, Some(Instant::now()));
    found
}

fn scan_steam() -> Option<u32> {
    std::fs::read_dir("/proc").ok()?.flatten().find_map(|e| {
        let pid: u32 = e.file_name().to_str()?.parse().ok()?;
        let comm = std::fs::read_to_string(format!("/proc/{pid}/comm")).ok()?;
        (comm.trim() == "steam").then_some(pid)
    })
}

fn overlay_conf() -> bool {
    let home = std::env::var("HOME").unwrap_or_default();
    std::fs::read_to_string(format!("{home}/.config/samurai/gaming.conf"))
        .map(|s| s.lines().any(|l| l.trim() == "overlay=1"))
        .unwrap_or(false)
}

fn unit_active(conn: &Connection, unit: &str) -> bool {
    let Some(m) = proxy(conn, "org.freedesktop.systemd1".into(), "/org/freedesktop/systemd1".into(), "org.freedesktop.systemd1.Manager") else {
        return false;
    };
    let Ok(path) = m.call::<_, _, zbus::zvariant::OwnedObjectPath>("GetUnit", &(unit,)) else {
        return false; // not loaded = not running
    };
    proxy(conn, "org.freedesktop.systemd1".into(), path.to_string(), "org.freedesktop.systemd1.Unit")
        .and_then(|u| u.get_property::<String>("ActiveState").ok())
        .is_some_and(|s| s == "active")
}

fn power_profile(conn: &Connection) -> String {
    proxy(
        conn,
        "org.kde.Solid.PowerManagement".into(),
        "/org/kde/Solid/PowerManagement/Actions/PowerProfile".into(),
        "org.kde.Solid.PowerManagement.Actions.PowerProfile",
    )
    .and_then(|p| p.call::<_, _, String>("currentProfile", &()).ok())
    .unwrap_or_default()
}

pub fn gaming(conn: &Connection) -> Gaming {
    let tools = TOOLS.iter().map(|t| (t.to_string(), on_path(t))).collect();
    let pid = steam_pid();
    let overlay_live = pid
        .and_then(|p| std::fs::read(format!("/proc/{p}/environ")).ok())
        .is_some_and(|env| env.split(|b| *b == 0).any(|v| v == b"MANGOHUD=1"));
    Gaming {
        tools,
        mode: unit_active(conn, "samurai-game-mode.service"),
        overlay: overlay_conf(),
        overlay_live,
        steam_running: pid.is_some(),
        power: power_profile(conn),
    }
}

fn s_of(v: &OwnedValue) -> Option<String> {
    String::try_from(v.try_clone().ok()?).ok()
}

pub fn media(conn: &Connection) -> Media {
    let Some(dbus) = proxy(conn, "org.freedesktop.DBus".into(), "/org/freedesktop/DBus".into(), "org.freedesktop.DBus") else {
        return Media { state: "Stopped".into(), ..Default::default() };
    };
    let names: Vec<String> = dbus.call("ListNames", &()).unwrap_or_default();
    let mut players: Vec<(String, String)> = names
        .into_iter()
        .filter_map(|n| n.strip_prefix("org.mpris.MediaPlayer2.").map(|p| (n.clone(), p.to_string())))
        .collect();
    players.sort();
    let mut best: Option<(String, String, zbus::blocking::Proxy)> = None;
    for (bus, short) in players {
        let Some(p) = proxy(conn, bus.clone(), "/org/mpris/MediaPlayer2".into(), "org.mpris.MediaPlayer2.Player") else { continue };
        let st = p.get_property::<String>("PlaybackStatus").unwrap_or_default();
        // a player that is playing beats one that is merely open (media.sh's rule)
        let playing = st == "Playing";
        if best.is_none() || playing {
            best = Some((short, st, p));
        }
        if playing {
            break;
        }
    }
    let Some((player, state, p)) = best else {
        return Media { state: "Stopped".into(), ..Default::default() };
    };
    let meta: HashMap<String, OwnedValue> = p.get_property("Metadata").unwrap_or_default();
    let text = |k: &str| -> String {
        meta.get(k)
            .and_then(|v| {
                s_of(v).or_else(|| Vec::<String>::try_from(v.try_clone().ok()?).ok().map(|a| a.join(", ")))
            })
            .unwrap_or_default()
    };
    let len = meta.get("mpris:length").and_then(|v| {
        let v = v.try_clone().ok()?;
        i64::try_from(v.try_clone().ok()?).ok().or_else(|| u64::try_from(v).ok().map(|x| x as i64))
    });
    let pos = p.get_property::<i64>("Position").ok();
    Media {
        player,
        state: if state.is_empty() { "Stopped".into() } else { state },
        title: text("xesam:title"),
        artist: text("xesam:artist"),
        album: text("xesam:album"),
        art: text("mpris:artUrl"),
        pos: pos.filter(|x| *x >= 0).map(|x| x as u64 / 1_000_000),
        len: len.filter(|x| *x > 0).map(|x| x as u64 / 1_000_000),
    }
}
