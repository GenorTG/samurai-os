// SPDX-FileCopyrightText: 2026 Samurai OS contributors
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
//! The Services widget's unit lists, read from systemd over D-Bus.
//!
//! services.sh ran `systemctl show '*.service'` + awk every 15 s: 91 ms (user) and
//! 129 ms (system) on the laptop. Here: ListUnits plus one property read per service.

use crate::messaging::proxy;
use serde::Serialize;
use zbus::blocking::Connection;
use zbus::zvariant::OwnedObjectPath;

#[derive(Serialize, Clone, PartialEq, Debug)]
pub struct Unit {
    pub name: String,
    pub active: String,
    pub enabled: String,
    pub desc: String,
}

type Listed = (String, String, String, String, String, String, OwnedObjectPath, u32, String, OwnedObjectPath);

pub fn list(conn: &Connection) -> Vec<Unit> {
    let Some(m) = proxy(conn, "org.freedesktop.systemd1".into(), "/org/freedesktop/systemd1".into(), "org.freedesktop.systemd1.Manager") else {
        return vec![];
    };
    let units: Vec<Listed> = m.call("ListUnits", &()).unwrap_or_default();
    let mut out: Vec<Unit> = units
        .into_iter()
        .filter(|u| u.0.ends_with(".service") && u.2 != "not-found")
        .map(|u| {
            let enabled = proxy(conn, "org.freedesktop.systemd1".into(), u.6.to_string(), "org.freedesktop.systemd1.Unit")
                .and_then(|p| p.get_property::<String>("UnitFileState").ok())
                .filter(|s| !s.is_empty())
                .unwrap_or_else(|| "static".into());
            Unit { name: u.0, active: u.3, enabled, desc: u.1.replace('|', " ") }
        })
        .collect();
    // running first, then failed, then the rest; alphabetical inside a group (services.sh)
    let rank = |a: &str| match a {
        "active" => 0,
        "failed" => 1,
        _ => 2,
    };
    out.sort_by(|a, b| rank(&a.active).cmp(&rank(&b.active)).then_with(|| a.name.cmp(&b.name)));
    out
}

#[derive(Serialize, Default)]
pub struct Lists {
    pub user: Vec<Unit>,
    pub system: Vec<Unit>,
    pub at: u64,
}
