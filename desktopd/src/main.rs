// SPDX-FileCopyrightText: 2026 Samurai OS contributors
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
//! samurai-desktopd: the desktop's one sampler.
//!
//! Every widget used to spawn its own shell script on a timer (status.sh every 3 s,
//! monitor.sh every 2 s, gaming stats, ...), each forking awk and sleeping for a CPU
//! delta. This daemon samples once a second in-process and publishes:
//!
//! * `$XDG_RUNTIME_DIR/samurai-desktop/state.json` (atomic rename): the widgets read it
//!   with XMLHttpRequest, so a refresh costs no process at all;
//! * D-Bus `org.samurai.Desktop1` on the session bus: `Snapshot()`, `Activate(id)`,
//!   `SetDnd(on)`, and a `Changed(topic)` signal when messenger state moves.
//!
//!   samurai-desktopd                 run the daemon (systemd user unit)
//!   samurai-desktopd ctl snapshot    print the current state
//!   samurai-desktopd ctl activate ID raise or start a messenger
//!   samurai-desktopd ctl dnd on|off  global Do Not Disturb
//!   samurai-desktopd ctl refresh services   re-read the systemd unit lists now

mod aisessions;
mod apps;
mod controllers;
mod messaging;
mod metrics;
mod services;
mod rec;
mod session;
mod terminals;

use messaging::Messaging;
use metrics::Metrics;
use serde::Serialize;
use std::process::{Command, Stdio};
use std::sync::mpsc::{channel, RecvTimeoutError, Sender};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};
use zbus::blocking::{connection, Connection, Proxy};
use zbus::interface;
use zbus::object_server::SignalEmitter;
use zbus::zvariant::Value;

const BUS: &str = "org.samurai.Desktop1";
const PATH: &str = "/org/samurai/Desktop";

#[derive(Serialize, Default, Clone)]
struct State {
    at: u64,
    version: &'static str,
    metrics: Metrics,
    messaging: Messaging,
    gaming: session::Gaming,
    media: session::Media,
    /// last 120 one-second samples, percent: what a full-screen Monitor draws at once
    history: History,
    controllers: controllers::Controllers,
    /// bumped whenever ai_sessions.json is rewritten
    ai_rev: u64,
    /// bumped whenever apps.json is rewritten: the Search widget re-reads it then
    apps_rev: u64,
}

#[derive(Serialize, Default, Clone)]
struct History {
    cpu: std::collections::VecDeque<u8>,
    mem: std::collections::VecDeque<u8>,
    gpu: std::collections::VecDeque<u8>,
}

impl History {
    fn push(&mut self, m: &Metrics) {
        fn add(q: &mut std::collections::VecDeque<u8>, v: u64) {
            if q.len() >= 120 {
                q.pop_front();
            }
            q.push_back(v.min(100) as u8);
        }
        add(&mut self.cpu, m.cpu as u64);
        add(&mut self.mem, (100 * m.mem_used_mib).checked_div(m.mem_total_mib).unwrap_or(0));
        if let Some(u) = m.gpu.util {
            add(&mut self.gpu, u as u64);
        }
    }
}

#[derive(Default)]
struct Shared {
    state: State,
    dnd_cookie: Option<u32>,
    session: Option<Connection>,
}

/// Work the D-Bus handlers hand to the main thread. A handler must never make a
/// blocking call on its own connection: the reply would be dispatched by the executor
/// the handler is occupying (2026-12-06: SetDnd froze the daemon this way).
enum Cmd {
    Dnd(bool),
    Activate { desktop: String, id: String, running: bool },
    RefreshServices,
}

/// Input test for one pad: read its event device for `secs` seconds and keep
/// pad_test.json current (pressed buttons, axis values). Joysticks carry the uaccess tag,
/// so the seat user can read them.
fn pad_test(dir: std::path::PathBuf, event: String, secs: u64) {
    use std::io::Read;
    if !event.starts_with("event") || !event[5..].chars().all(|c| c.is_ascii_digit()) {
        return;
    }
    std::thread::spawn(move || {
        let Ok(mut f) = std::fs::File::open(format!("/dev/input/{event}")) else {
            let _ = std::fs::write(dir.join("pad_test.json"), r#"{"error":"cannot read the device"}"#);
            return;
        };
        let end = Instant::now() + Duration::from_secs(secs);
        let mut buttons: std::collections::BTreeSet<u16> = Default::default();
        let mut axes: std::collections::BTreeMap<u16, i32> = Default::default();
        let mut buf = [0u8; 24];
        let mut last = Instant::now();
        // non-blocking read so the deadline is kept with an idle pad
        unsafe_nonblock(&f);
        while Instant::now() < end {
            match f.read(&mut buf) {
                Ok(24) => {
                    let ty = u16::from_ne_bytes([buf[16], buf[17]]);
                    let code = u16::from_ne_bytes([buf[18], buf[19]]);
                    let val = i32::from_ne_bytes([buf[20], buf[21], buf[22], buf[23]]);
                    match ty {
                        1 => { if val != 0 { buttons.insert(code); } else { buttons.remove(&code); } }
                        3 => { axes.insert(code, val); }
                        _ => {}
                    }
                }
                _ => std::thread::sleep(Duration::from_millis(15)),
            }
            if last.elapsed() >= Duration::from_millis(50) {
                last = Instant::now();
                let left = end.saturating_duration_since(Instant::now()).as_secs();
                let j = serde_json::json!({ "event": event, "buttons": buttons, "axes": axes, "left": left });
                let tmp = dir.join(".pad_test.tmp");
                if std::fs::write(&tmp, j.to_string()).is_ok() {
                    let _ = std::fs::rename(&tmp, dir.join("pad_test.json"));
                }
            }
        }
        let _ = std::fs::write(dir.join("pad_test.json"), format!(r#"{{"event":"{event}","done":true}}"#));
    });
}

fn unsafe_nonblock(f: &std::fs::File) {
    use std::os::fd::AsRawFd;
    // O_NONBLOCK through fcntl (libc constants for Linux x86_64/aarch64)
    extern "C" { fn fcntl(fd: i32, cmd: i32, ...) -> i32; }
    unsafe {
        let fd = f.as_raw_fd();
        let fl = fcntl(fd, 3 /* F_GETFL */);
        if fl >= 0 {
            fcntl(fd, 4 /* F_SETFL */, fl | 0o4000 /* O_NONBLOCK */);
        }
    }
}

/// Bring a running app's window forward through a KWin script. On Wayland a window may
/// not take focus on its own without an activation token, so the single-instance
/// "raise" an app performs when started again is refused by focus-stealing prevention.
fn kwin_raise(conn: &Connection, terms: &[String]) -> Result<(), String> {
    let list = terms.iter().map(|t| format!("{:?}", t.to_lowercase())).collect::<Vec<_>>().join(",");
    let js = format!(
        "const want=[{list}];\nfor (const w of workspace.windowList()) {{\n  const c=((w.resourceClass||\"\")+\" \"+(w.resourceName||\"\")+\" \"+(w.desktopFileName||\"\")).toLowerCase();\n  if (w.normalWindow && want.some(x => c.indexOf(x) >= 0)) {{ w.minimized=false; workspace.activeWindow=w; break; }}\n}}\n"
    );
    let path = state_dir().join("raise.js");
    std::fs::write(&path, js).map_err(|e| e.to_string())?;
    let s = Proxy::new(conn, "org.kde.KWin", "/Scripting", "org.kde.kwin.Scripting").map_err(|e| e.to_string())?;
    let name = "samurai-raise";
    let _: Result<bool, _> = s.call("unloadScript", &(name,));
    let id: i32 = s.call("loadScript", &(path.to_string_lossy().as_ref(), name)).map_err(|e| e.to_string())?;
    let script = Proxy::new(conn, "org.kde.KWin", format!("/Scripting/Script{id}"), "org.kde.kwin.Script").map_err(|e| e.to_string())?;
    let _: () = script.call("run", &()).map_err(|e| e.to_string())?;
    std::thread::sleep(Duration::from_millis(200));
    let _: Result<bool, _> = s.call("unloadScript", &(name,));
    Ok(())
}

struct Desktop {
    shared: Arc<Mutex<Shared>>,
    cmds: Mutex<Sender<Cmd>>,
}

fn launch(desktop: &str, tag: &str) -> Result<(), String> {
    // A transient service started by the user manager, not a --scope: a scope keeps the
    // app as this daemon's child, inheriting its sandbox (read-only filesystem,
    // MemoryDenyWriteExecute breaks every Electron JIT). ExitType=cgroup keeps the unit
    // alive after gtk-launch exits, for as long as the app runs.
    let unit = format!("app-samurai-{tag}-{}", std::process::id() ^ now_ms() as u32);
    let child = Command::new("systemd-run")
        .args(["--user", "--collect", "--quiet", "-p", "ExitType=cgroup", "--unit", &unit, "gtk-launch", &format!("{desktop}.desktop")])
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .spawn()
        .map_err(|e| e.to_string())?;
    std::thread::spawn(move || {
        let mut c = child;
        let _ = c.wait();
    });
    Ok(())
}

fn now_ms() -> u64 {
    SystemTime::now().duration_since(UNIX_EPOCH).map(|d| d.as_millis() as u64).unwrap_or(0)
}

fn set_dnd(shared: &Arc<Mutex<Shared>>, on: bool) -> Result<bool, String> {
    let (conn, cookie) = {
        let g = shared.lock().unwrap();
        (g.session.clone().ok_or("no session bus")?, g.dnd_cookie)
    };
    let p = Proxy::new(&conn, "org.freedesktop.Notifications", "/org/freedesktop/Notifications", "org.freedesktop.Notifications")
        .map_err(|e| e.to_string())?;
    let mut cookie = cookie;
    if on && cookie.is_none() {
        // Plasma's notification server keeps the inhibition while this connection lives.
        let hints: std::collections::HashMap<&str, Value> = std::collections::HashMap::new();
        let c: u32 = p
            .call("Inhibit", &("org.samurai.desktop", "Do not disturb (Samurai desktop)", hints))
            .map_err(|e| e.to_string())?;
        cookie = Some(c);
    } else if !on {
        if let Some(c) = cookie.take() {
            let _: () = p.call("UnInhibit", &(c,)).map_err(|e| e.to_string())?;
        }
    }
    let state = messaging::dnd_state(&conn);
    let mut g = shared.lock().unwrap();
    g.dnd_cookie = cookie;
    g.state.messaging.dnd = state;
    Ok(state)
}

#[interface(name = "org.samurai.Desktop1")]
impl Desktop {
    fn snapshot(&self) -> String {
        serde_json::to_string(&self.shared.lock().unwrap().state).unwrap_or_default()
    }

    /// Raise a running messenger or start it. The known apps are single-instance, so
    /// starting the desktop entry again hands the window to the running copy.
    fn activate(&self, id: &str) -> zbus::fdo::Result<String> {
        let app = {
            let g = self.shared.lock().unwrap();
            g.state.messaging.apps.iter().find(|a| a.id == id).map(|a| (a.desktop.clone(), a.running))
        };
        let (desktop, running) = app.ok_or_else(|| zbus::fdo::Error::InvalidArgs(format!("not installed: {id}")))?;
        self.cmds
            .lock()
            .unwrap()
            .send(Cmd::Activate { desktop: desktop.clone(), id: id.to_string(), running })
            .map_err(|e| zbus::fdo::Error::Failed(e.to_string()))?;
        Ok(desktop)
    }

    /// Snapshot every console tab now (the unit's ExecStop: logout, shutdown).
    fn save_terminals(&self) -> bool {
        let home = std::env::var("HOME").unwrap_or_default();
        terminals::update(&home, true, now_ms());
        true
    }

    /// Show a pad's live input for 20 s in pad_test.json (event = "eventN").
    fn pad_test(&self, event: &str) -> zbus::fdo::Result<()> {
        pad_test(state_dir(), event.to_string(), 20);
        Ok(())
    }

    /// Re-read something now instead of at its next interval ("services").
    fn refresh(&self, topic: &str) -> zbus::fdo::Result<()> {
        match topic {
            "services" => self.cmds.lock().unwrap().send(Cmd::RefreshServices).map_err(|e| zbus::fdo::Error::Failed(e.to_string())),
            _ => Err(zbus::fdo::Error::InvalidArgs(format!("unknown topic {topic}"))),
        }
    }

    /// Queued for the main thread; returns the requested state.
    fn set_dnd(&self, on: bool) -> zbus::fdo::Result<bool> {
        self.cmds.lock().unwrap().send(Cmd::Dnd(on)).map_err(|e| zbus::fdo::Error::Failed(e.to_string()))?;
        Ok(on)
    }

    #[zbus(signal)]
    async fn changed(emitter: &SignalEmitter<'_>, topic: &str) -> zbus::Result<()>;
}

fn state_dir() -> std::path::PathBuf {
    let rt = std::env::var("XDG_RUNTIME_DIR").unwrap_or_else(|_| format!("/run/user/{}", unsafe_uid()));
    std::path::Path::new(&rt).join("samurai-desktop")
}

fn unsafe_uid() -> u32 {
    std::fs::read_to_string("/proc/self/status")
        .ok()
        .and_then(|s| s.lines().find_map(|l| l.strip_prefix("Uid:").and_then(|v| v.split_whitespace().next()?.parse().ok())))
        .unwrap_or(1000)
}

fn write_state(dir: &std::path::Path, s: &State) {
    let tmp = dir.join(".state.json.tmp");
    if let Ok(json) = serde_json::to_vec(s) {
        if std::fs::write(&tmp, json).is_ok() {
            let _ = std::fs::rename(&tmp, dir.join("state.json"));
        }
    }
}

fn run() -> zbus::Result<()> {
    let shared = Arc::new(Mutex::new(Shared::default()));
    let (tx, rx) = channel::<Cmd>();
    let conn = connection::Builder::session()?
        .name(BUS)?
        .serve_at(PATH, Desktop { shared: shared.clone(), cmds: Mutex::new(tx) })?
        .build()?;
    shared.lock().unwrap().session = Some(conn.clone());
    let dir = state_dir();
    std::fs::create_dir_all(&dir).ok();

    let iface = conn.object_server().interface::<_, Desktop>(PATH)?;
    let mut sampler = metrics::Sampler::new();
    let mut installed = messaging::installed();
    let badges = messaging::watch_badges(conn.clone());
    let mut installed_at = Instant::now();
    let mut last_msg: Option<Messaging> = None;
    let system_bus = Connection::system().ok();
    let mut services_due = true;
    let app_dirs = apps::dirs();
    let mut app_stamp = Vec::new();
    let mut apps_rev: u64 = 0;
    let home = std::env::var("HOME").unwrap_or_default();
    let (mut ai_stamp, mut ai_rev) = (u128::MAX, 0u64);
    let mut ai_cache = aisessions::Cache::default();
    let mut tick: u64 = 0;
    // measurement aid: SAMURAI_DESKTOPD_SKIP=media,gaming,messaging
    let skip = std::env::var("SAMURAI_DESKTOPD_SKIP").unwrap_or_default();
    loop {
        // the app index: rebuilt only when a directory changed (checked every 5 s)
        if tick % 5 == 0 {
            let st = apps::stamp(&app_dirs);
            if st != app_stamp {
                let list = apps::scan(&app_dirs);
                if let Ok(json) = serde_json::to_vec(&list) {
                    let tmp = dir.join(".apps.json.tmp");
                    if std::fs::write(&tmp, json).is_ok() && std::fs::rename(&tmp, dir.join("apps.json")).is_ok() {
                        apps_rev += 1;
                        app_stamp = st;
                    }
                }
            }
        }
        // systemd unit lists for the Services widget: every 15 s, or right after an action
        if services_due || tick % 15 == 0 {
            services_due = false;
            let lists = services::Lists {
                user: services::list(&conn),
                system: system_bus.as_ref().map(services::list).unwrap_or_default(),
                at: now_ms(),
            };
            if let Ok(json) = serde_json::to_vec(&lists) {
                let tmp = dir.join(".services.json.tmp");
                if std::fs::write(&tmp, json).is_ok() {
                    let _ = std::fs::rename(&tmp, dir.join("services.json"));
                }
            }
        }
        // AI CLI sessions: rebuilt only when a store file changed (mtime, every 5 s)
        if tick % 5 == 2 {
            let st = aisessions::stamp(&home);
            if st != ai_stamp {
                let list = aisessions::scan_cached(&home, &mut ai_cache);
                if let Ok(json) = serde_json::to_vec(&list) {
                    let tmp = dir.join(".ai_sessions.json.tmp");
                    if std::fs::write(&tmp, json).is_ok() && std::fs::rename(&tmp, dir.join("ai_sessions.json")).is_ok() {
                        ai_rev += 1;
                        ai_stamp = st;
                    }
                }
            }
        }
        // console tabs: cwd every 15 s, scrollback + history scrub every minute
        if tick % 15 == 7 {
            terminals::update(&home, tick % 60 == 7, now_ms());
        }
        let m = sampler.sample();
        // messengers every 3 s; the installed list every minute (a new app shows up
        // without restarting anything)
        let msg = if !skip.contains("messaging") && (tick % 3 == 0 || last_msg.is_none()) {
            if installed_at.elapsed() >= Duration::from_secs(60) {
                installed = messaging::installed();
                installed_at = Instant::now();
            }
            let tray = messaging::tray_items(&conn);
            let mut apps = messaging::merge(installed.clone(), &tray);
            messaging::apply_title_counts(&mut apps, &messaging::title_counts(&state_dir()));
            messaging::apply_title_counts(&mut apps, &badges.lock().unwrap());
            Some(Messaging { apps, dnd: messaging::dnd_state(&conn) })
        } else {
            None
        };
        // media every second (a progress bar), gaming every 3 s; the bus calls happen
        // here, never with the state mutex held
        let pads = (tick % 2 == 0).then(controllers::scan);
        let media = if skip.contains("media") { session::Media::default() } else { session::media(&conn) };
        let gaming = (tick % 3 == 0 && !skip.contains("gaming")).then(|| session::gaming(&conn));
        let snapshot = {
            let mut g = shared.lock().unwrap();
            g.state.media = media;
            if let Some(c) = pads {
                g.state.controllers = c;
            }
            if let Some(gm) = gaming {
                g.state.gaming = gm;
            }
            g.state.at = now_ms();
            g.state.version = env!("CARGO_PKG_VERSION");
            g.state.apps_rev = apps_rev;
            g.state.ai_rev = ai_rev;
            g.state.history.push(&m);
            g.state.metrics = m;
            if let Some(msg) = &msg {
                g.state.messaging = msg.clone();
            }
            g.state.clone()
        };
        write_state(&dir, &snapshot);
        if let Some(msg) = msg {
            if last_msg.as_ref() != Some(&msg) {
                let _ = zbus::block_on(Desktop::changed(iface.signal_emitter(), "messaging"));
                last_msg = Some(msg);
            }
        }
        tick += 1;
        // the one-second pause doubles as the command queue: a click is served at once
        let until = Instant::now() + Duration::from_millis(1000);
        loop {
            let left = until.saturating_duration_since(Instant::now());
            match rx.recv_timeout(left) {
                Ok(Cmd::Dnd(on)) => {
                    if let Err(e) = set_dnd(&shared, on) {
                        eprintln!("dnd: {e}");
                    }
                    last_msg = None; // republish with the new state
                }
                Ok(Cmd::RefreshServices) => {
                    services_due = true;
                    break;
                }
                Ok(Cmd::Activate { desktop, id, running }) => {
                    // started again, a single-instance app shows its window (also from
                    // the tray); then KWin hands it the focus
                    if let Err(e) = launch(&desktop, &id) {
                        eprintln!("launch {desktop}: {e}");
                    }
                    if running {
                        std::thread::sleep(Duration::from_millis(700));
                        let mut terms = vec![id.clone(), desktop.clone()];
                        if let Some(k) = messaging::KNOWN.iter().find(|k| k.id == id) {
                            terms.extend(k.sni.iter().map(|s| s.to_string()));
                        }
                        if let Err(e) = kwin_raise(&conn, &terms) {
                            eprintln!("raise {id}: {e}");
                        }
                    }
                }
                Err(RecvTimeoutError::Timeout) => break,
                Err(RecvTimeoutError::Disconnected) => return Ok(()),
            }
        }
    }
}

fn ctl(args: &[String]) -> i32 {
    let conn = match Connection::session() {
        Ok(c) => c,
        Err(e) => {
            eprintln!("session bus: {e}");
            return 1;
        }
    };
    let p = match Proxy::new(&conn, BUS, PATH, BUS) {
        Ok(p) => p,
        Err(e) => {
            eprintln!("{e}");
            return 1;
        }
    };
    let r: Result<String, zbus::Error> = match args.first().map(String::as_str) {
        Some("snapshot") => p.call("Snapshot", &()),
        Some("activate") if args.len() > 1 => p.call("Activate", &(args[1].as_str(),)),
        Some("padtest") if args.len() > 1 => p.call::<_, _, ()>("PadTest", &(args[1].as_str(),)).map(|_| "ok".to_string()),
        Some("save-terminals") => p.call::<_, _, bool>("SaveTerminals", &()).map(|_| "saved".to_string()),
        Some("refresh") if args.len() > 1 => p.call::<_, _, ()>("Refresh", &(args[1].as_str(),)).map(|_| "ok".to_string()),
        Some("dnd") if args.len() > 1 => p.call::<_, _, bool>("SetDnd", &(args[1] == "on",)).map(|b| format!("dnd {}", if b { "on" } else { "off" })),
        _ => {
            eprintln!("usage: samurai-desktopd ctl snapshot | activate ID | dnd on|off");
            return 2;
        }
    };
    match r {
        Ok(s) => {
            println!("{s}");
            0
        }
        Err(e) => {
            eprintln!("{e}");
            1
        }
    }
}

fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    // close a console tab's pop-out window: KDE moves Konsole into its own
    // app-org.kde.konsole-<pid>.scope, so it is found by its command line
    if args.first().map(String::as_str) == Some("popin") {
        let id = args.get(1).cloned().unwrap_or_default();
        if id.is_empty() || !id.chars().all(|c| c.is_ascii_alphanumeric()) {
            std::process::exit(2);
        }
        let me = std::process::id();
        let mut n = 0;
        for e in std::fs::read_dir("/proc").into_iter().flatten().flatten() {
            let Ok(pid) = e.file_name().to_string_lossy().parse::<u32>() else { continue };
            if pid == me {
                continue;
            }
            let Ok(cmd) = std::fs::read(format!("/proc/{pid}/cmdline")) else { continue };
            let argv: Vec<String> = cmd.split(|b| *b == 0).map(|a| String::from_utf8_lossy(a).to_string()).collect();
            let is_konsole = argv.first().is_some_and(|a| a.ends_with("/konsole") || a == "konsole");
            let ours = argv.iter().any(|a| a.ends_with("/console.sh")) && argv.contains(&id);
            if is_konsole && ours {
                let _ = Command::new("kill").arg(pid.to_string()).status();
                n += 1;
            }
        }
        println!("closed {n}");
        std::process::exit(0);
    }
    if args.first().map(String::as_str) == Some("rec") {
        std::process::exit(rec::cli(&args[1..]));
    }
    if args.first().map(String::as_str) == Some("ctl") {
        std::process::exit(ctl(&args[1..]));
    }
    if let Err(e) = run() {
        eprintln!("samurai-desktopd: {e}");
        std::process::exit(1);
    }
}
