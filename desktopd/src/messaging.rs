// SPDX-FileCopyrightText: 2026 Samurai OS contributors
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
//! Messengers: which are installed, which run, and their unread counts.
//!
//! Counts come from each app's StatusNotifierItem (the tray icon) over the session bus:
//! the title and tooltip text an app publishes ("Whatsie — 3 unread") and its
//! NeedsAttention status. An app that only paints the number into its icon gets
//! `unread: null` and `attention`, never an invented 0.

use serde::Serialize;
use std::path::Path;
use zbus::blocking::{proxy::Builder, Connection, Proxy};
use zbus::proxy::CacheProperties;

pub struct Known {
    pub id: &'static str,
    pub name: &'static str,
    pub desktop: &'static [&'static str],
    /// lower-case substrings matched against the SNI Id / Title / bus path
    pub sni: &'static [&'static str],
}

pub const KNOWN: &[Known] = &[
    Known { id: "whatsie", name: "WhatsApp", desktop: &["com.ktechpit.whatsie.desktop", "whatsie.desktop"], sni: &["whatsie"] },
    Known { id: "signal", name: "Signal", desktop: &["signal-desktop.desktop", "org.signal.Signal.desktop", "signal.desktop"], sni: &["signal"] },
    Known { id: "telegram", name: "Telegram", desktop: &["org.telegram.desktop.desktop", "telegramdesktop.desktop", "telegram-desktop.desktop"], sni: &["telegram"] },
    Known { id: "discord", name: "Discord", desktop: &["discord.desktop", "com.discordapp.Discord.desktop"], sni: &["discord"] },
    Known { id: "vesktop", name: "Vesktop", desktop: &["vesktop.desktop", "dev.vencord.Vesktop.desktop"], sni: &["vesktop"] },
    Known { id: "element", name: "Element", desktop: &["element-desktop.desktop", "im.riot.Riot.desktop", "io.element.Element.desktop"], sni: &["element", "riot"] },
    Known { id: "caprine", name: "Messenger", desktop: &["caprine.desktop", "com.sindresorhus.Caprine.desktop"], sni: &["caprine"] },
    Known { id: "slack", name: "Slack", desktop: &["slack.desktop", "com.slack.Slack.desktop"], sni: &["slack"] },
    Known { id: "thunderbird", name: "Thunderbird", desktop: &["org.mozilla.Thunderbird.desktop", "thunderbird.desktop"], sni: &["thunderbird"] },
];

#[derive(Serialize, Clone, PartialEq, Debug)]
pub struct Messenger {
    pub id: String,
    pub name: String,
    pub desktop: String,
    pub icon: String,
    pub running: bool,
    pub unread: Option<u32>,
    pub attention: bool,
    #[serde(skip)]
    pub sni: Option<(String, String)>,
}

#[derive(Serialize, Clone, PartialEq, Default, Debug)]
pub struct Messaging {
    pub apps: Vec<Messenger>,
    pub dnd: bool,
}

fn app_dirs() -> Vec<String> {
    let home = std::env::var("HOME").unwrap_or_default();
    vec![
        format!("{home}/.local/share/applications"),
        format!("{home}/.local/share/flatpak/exports/share/applications"),
        "/var/lib/flatpak/exports/share/applications".into(),
        "/usr/share/applications".into(),
    ]
}

fn icon_of(path: &Path) -> String {
    std::fs::read_to_string(path)
        .ok()
        .and_then(|s| s.lines().find_map(|l| l.strip_prefix("Icon=").map(str::to_string)))
        .unwrap_or_default()
}

pub fn installed() -> Vec<Messenger> {
    let dirs = app_dirs();
    let mut out = Vec::new();
    for k in KNOWN {
        'found: for d in &dirs {
            for f in k.desktop {
                let p = Path::new(d).join(f);
                if p.is_file() {
                    out.push(Messenger {
                        id: k.id.into(),
                        name: k.name.into(),
                        // once: Telegram's id itself ends in ".desktop" (org.telegram.desktop.desktop)
                        desktop: f.strip_suffix(".desktop").unwrap_or(f).into(),
                        icon: icon_of(&p),
                        running: false,
                        unread: None,
                        attention: false,
                        sni: None,
                    });
                    break 'found;
                }
            }
        }
    }
    out
}

/// The unread number in a tray text, or None. Accepts "3 unread", "(3)", "3 new",
/// "3 nieprzeczytane", "Telegram (3)".
pub fn parse_count(text: &str) -> Option<u32> {
    let lower = text.to_lowercase();
    let b = lower.as_bytes();
    let mut i = 0;
    while i < b.len() {
        if b[i].is_ascii_digit() {
            let start = i;
            while i < b.len() && b[i].is_ascii_digit() {
                i += 1;
            }
            let n: u32 = lower[start..i].parse().ok()?;
            let before = lower[..start].trim_end();
            let after = lower[i..].trim_start();
            if before.ends_with('(') && after.starts_with(')') {
                return Some(n);
            }
            for w in ["unread", "new", "message", "nieprzeczyt", "nowe", "nowych", "wiadomo"] {
                if after.starts_with(w) {
                    return Some(n);
                }
            }
        } else {
            i += 1;
        }
    }
    None
}

#[derive(Debug)]
pub struct TrayItem {
    pub service: String,
    pub path: String,
    pub key: String,
    pub texts: Vec<String>,
    pub attention: bool,
}

/// An uncached proxy: the default caching proxy subscribes to PropertiesChanged and
/// serves stale values; this scan rebuilds its proxies every two seconds anyway.
pub fn proxy<'a>(conn: &Connection, dest: String, path: String, iface: &'a str) -> Option<Proxy<'a>> {
    Builder::<Proxy>::new(conn)
        .destination(dest)
        .ok()?
        .path(path)
        .ok()?
        .interface(iface)
        .ok()?
        .cache_properties(CacheProperties::No)
        .build()
        .ok()
}

/// Item identity (Id + first Title), cached per bus address: read once, not every scan.
static IDS: std::sync::Mutex<Option<std::collections::HashMap<String, String>>> = std::sync::Mutex::new(None);

fn known_key(key: &str) -> bool {
    KNOWN.iter().any(|k| k.sni.iter().any(|s| key.contains(s)))
}

pub fn tray_items(conn: &Connection) -> Vec<TrayItem> {
    let Some(w) = proxy(conn, "org.kde.StatusNotifierWatcher".into(), "/StatusNotifierWatcher".into(), "org.kde.StatusNotifierWatcher") else {
        return vec![];
    };
    let items: Vec<String> = w.get_property("RegisteredStatusNotifierItems").unwrap_or_default();
    let mut ids = IDS.lock().unwrap();
    let ids = ids.get_or_insert_with(Default::default);
    ids.retain(|k, _| items.contains(k));
    let mut out = Vec::new();
    for it in items {
        let (service, path) = match it.find('/') {
            Some(i) => (it[..i].to_string(), it[i..].to_string()),
            None => (it.clone(), "/StatusNotifierItem".to_string()),
        };
        let Some(p) = proxy(conn, service.clone(), path.clone(), "org.kde.StatusNotifierItem") else { continue };
        let id = ids
            .entry(it.clone())
            // Electron apps register as "chrome_status_icon_N": their name is the Title
            .or_insert_with(|| {
                let id = p.get_property::<String>("Id").unwrap_or_default();
                let title = p.get_property::<String>("Title").unwrap_or_default();
                format!("{id} {title}")
            })
            .clone();
        let key = format!("{} {}", id, path).to_lowercase();
        // only messengers are read further; never the icon pixmaps (generic Values cost
        // one allocation per byte: that was most of this daemon's CPU)
        if !known_key(&key) {
            continue;
        }
        let title = p.get_property::<String>("Title").unwrap_or_default();
        let status = p.get_property::<String>("Status").unwrap_or_default();
        let mut texts = vec![title.clone()];
        if let Ok((_icon, _px, t, d)) = p.get_property::<(String, Vec<(i32, i32, Vec<u8>)>, String, String)>("ToolTip") {
            texts.push(t);
            texts.push(d);
        }
        out.push(TrayItem {
            key: format!("{key} {}", title.to_lowercase()),
            service,
            path,
            texts,
            attention: status == "NeedsAttention",
        });
    }
    out
}

pub fn merge(mut apps: Vec<Messenger>, tray: &[TrayItem]) -> Vec<Messenger> {
    for a in apps.iter_mut() {
        let k = KNOWN.iter().find(|k| k.id == a.id);
        let Some(k) = k else { continue };
        if let Some(t) = tray.iter().find(|t| k.sni.iter().any(|s| t.key.contains(s))) {
            a.running = true;
            a.attention = t.attention;
            a.unread = t.texts.iter().find_map(|x| parse_count(x));
            // an app that says nothing about a count but is calm is at zero only if it
            // is one that does publish counts (Whatsie writes the number when there is one)
            if a.unread.is_none() && !t.attention && a.id == "whatsie" {
                a.unread = Some(0);
            }
            a.sni = Some((t.service.clone(), t.path.clone()));
        }
    }
    apps
}

/// Unread counts the desktop read off the embedded windows' titles ("(3) ..."): the widget
/// writes `{"counts":{"vesktop":3}}` to `$XDG_RUNTIME_DIR/samurai-desktop/stage-embedcounts.json`
/// (ui/AppCompositor.qml). Only numbers cross: never a title. A file older than 90 s is
/// ignored (the desktop that wrote it is gone).
pub fn title_counts(dir: &Path) -> std::collections::HashMap<String, u32> {
    let f = dir.join("stage-embedcounts.json");
    let fresh = std::fs::metadata(&f)
        .and_then(|m| m.modified())
        .ok()
        .and_then(|t| t.elapsed().ok())
        .map(|e| e.as_secs() < 90)
        .unwrap_or(false);
    if !fresh {
        return Default::default();
    }
    let v: serde_json::Value = std::fs::read_to_string(&f).ok().and_then(|t| serde_json::from_str(&t).ok()).unwrap_or_default();
    v["counts"]
        .as_object()
        .map(|o| o.iter().filter_map(|(k, n)| n.as_u64().map(|n| (k.clone(), n.min(9999) as u32))).collect())
        .unwrap_or_default()
}

/// A running app whose tray item publishes no count takes the one from its window title.
pub fn apply_title_counts(apps: &mut [Messenger], counts: &std::collections::HashMap<String, u32>) {
    for a in apps.iter_mut().filter(|a| a.running) {
        if let Some(n) = counts.get(&a.id) {
            a.unread = Some(a.unread.map_or(*n, |u| u.max(*n)));
        }
    }
}

/// Counts apps announce as a taskbar badge (`com.canonical.Unity.LauncherEntry`): Vesktop and
/// other Electron apps put them nowhere else. Keyed by our app id, so it cannot grow.
pub type Badges = std::sync::Arc<std::sync::Mutex<std::collections::HashMap<String, u32>>>;

/// The app an `application://vesktop.desktop` badge belongs to.
fn badge_app(uri: &str) -> Option<&'static str> {
    let file = uri.strip_prefix("application://").unwrap_or(uri);
    KNOWN.iter().find(|k| k.desktop.contains(&file)).map(|k| k.id)
}

fn note_badge(badges: &mut std::collections::HashMap<String, u32>, uri: &str, props: &std::collections::HashMap<String, zbus::zvariant::OwnedValue>) {
    let Some(id) = badge_app(uri) else { return };
    let visible = props.get("count-visible").and_then(|v| bool::try_from(v).ok());
    let count = props.get("count").and_then(|v| i64::try_from(v).ok());
    match (visible, count) {
        (Some(false), _) => badges.insert(id.into(), 0),
        (_, Some(n)) => badges.insert(id.into(), n.clamp(0, 9999) as u32),
        _ => None, // a progress-only update leaves the count alone
    };
}

/// Listen for badges for as long as the daemon lives. A badge is only sent when it changes.
pub fn watch_badges(conn: Connection) -> Badges {
    let badges = Badges::default();
    let seen = badges.clone();
    std::thread::spawn(move || {
        let rule = zbus::MatchRule::builder()
            .msg_type(zbus::message::Type::Signal)
            .interface("com.canonical.Unity.LauncherEntry")
            .and_then(|b| b.member("Update"))
            .map(|b| b.build());
        let Ok(rule) = rule else { return };
        let Ok(signals) = zbus::blocking::MessageIterator::for_match_rule(rule, &conn, None) else { return };
        for msg in signals.flatten() {
            let body = msg.body();
            if let Ok((uri, props)) = body.deserialize::<(String, std::collections::HashMap<String, zbus::zvariant::OwnedValue>)>() {
                note_badge(&mut seen.lock().unwrap(), &uri, &props);
            }
        }
    });
    badges
}

/// Plasma's notification server: Inhibited property.
pub fn dnd_state(conn: &Connection) -> bool {
    proxy(conn, "org.freedesktop.Notifications".into(), "/org/freedesktop/Notifications".into(), "org.freedesktop.Notifications")
        .and_then(|p| p.get_property::<bool>("Inhibited").ok())
        .unwrap_or(false)
}

#[cfg(test)]
mod tests {
    use super::{apply_title_counts, note_badge, parse_count, title_counts, Messenger};
    use std::collections::HashMap;

    fn app(id: &str, running: bool, unread: Option<u32>) -> Messenger {
        Messenger { id: id.into(), name: id.into(), desktop: String::new(), icon: String::new(), running, unread, attention: false, sni: None }
    }
    #[test]
    fn title_counts_fill_a_silent_tray() {
        let mut apps = vec![app("vesktop", true, None), app("whatsie", true, Some(0)), app("caprine", false, None)];
        let c: HashMap<String, u32> = [("vesktop".into(), 3), ("whatsie".into(), 2), ("caprine".into(), 5)].into();
        apply_title_counts(&mut apps, &c);
        assert_eq!([apps[0].unread, apps[1].unread, apps[2].unread], [Some(3), Some(2), None]);
    }
    #[test]
    fn stale_or_missing_file_is_ignored() {
        let d = std::env::temp_dir().join(format!("sqcount{}", std::process::id()));
        std::fs::create_dir_all(&d).unwrap();
        assert!(title_counts(&d).is_empty());
        std::fs::write(d.join("stage-embedcounts.json"), r#"{"counts":{"vesktop":4,"x":"no"}}"#).unwrap();
        assert_eq!(title_counts(&d).get("vesktop"), Some(&4));
        std::fs::remove_dir_all(&d).ok();
    }
    #[test]
    fn launcher_badges() {
        use zbus::zvariant::{OwnedValue, Value};
        let v = |x: Value| OwnedValue::try_from(x).unwrap();
        let mut b = HashMap::new();
        let props = HashMap::from([("count".to_string(), v(Value::I64(18))), ("count-visible".to_string(), v(Value::Bool(true)))]);
        note_badge(&mut b, "application://vesktop.desktop", &props);
        note_badge(&mut b, "application://unrelated.desktop", &props);
        assert_eq!(b, HashMap::from([("vesktop".to_string(), 18)]));
        note_badge(&mut b, "application://vesktop.desktop", &HashMap::from([("progress".to_string(), v(Value::F64(0.5)))]));
        assert_eq!(b["vesktop"], 18);
        note_badge(&mut b, "application://vesktop.desktop", &HashMap::from([("count-visible".to_string(), v(Value::Bool(false)))]));
        assert_eq!(b["vesktop"], 0);
    }
    #[test]
    fn counts() {
        assert_eq!(parse_count("Whatsie — 3 unread"), Some(3));
        assert_eq!(parse_count("Telegram (12)"), Some(12));
        assert_eq!(parse_count("Whatsie"), None);
        assert_eq!(parse_count("Whatsie — Do not disturb until 18:30"), None);
        assert_eq!(parse_count("5 nieprzeczytane"), Some(5));
    }
}
