// SPDX-FileCopyrightText: 2026 Samurai OS contributors
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
//! Game controllers, read from sysfs: connected pads (name, connection, kind, battery),
//! whether an Xbox Wireless Adapter is plugged in, and which drivers are present.
//! The gaming widget's Controllers section and `samurai health` read this.

use serde::Serialize;
use std::fs;
use std::path::Path;

#[derive(Serialize, Clone, PartialEq, Debug, Default)]
pub struct Pad {
    pub name: String,
    /// "usb" | "bluetooth" | "wireless" (Xbox adapter) | "other"
    pub connection: String,
    /// "xbox" | "playstation" | "nintendo" | "steam" | "other"
    pub kind: String,
    pub battery: Option<u32>,
    pub charging: bool,
    pub event: String,
}

#[derive(Serialize, Clone, PartialEq, Debug, Default)]
pub struct Controllers {
    pub pads: Vec<Pad>,
    /// an Xbox Wireless Adapter is plugged in
    pub dongle: bool,
    /// xone (the adapter's driver) is installed for the running kernel
    pub xone: bool,
    /// xpadneo (Xbox pads over Bluetooth) is installed for the running kernel
    pub xpadneo: bool,
    pub bluetooth: bool,
}

/// USB product ids of the Xbox Wireless Adapter (xone's own list: 02e6, 02fe, 02f9, 091e)
const DONGLES: &[&str] = &["02e6", "02fe", "02f9", "091e"];

fn read(p: impl AsRef<Path>) -> String {
    fs::read_to_string(p).map(|s| s.trim().to_string()).unwrap_or_default()
}

/// Whether a key-capability bitmap (sysfs capabilities/key: hex words, most significant
/// first) has a joystick or gamepad button. The kernel gives any absolute-axis device a js
/// node, so a tablet (the QA pointer) looked like a pad without this.
pub fn has_pad_buttons(key_caps: &str) -> bool {
    let words: Vec<u64> = key_caps.split_whitespace().rev().filter_map(|w| u64::from_str_radix(w, 16).ok()).collect();
    let bit = |n: usize| words.get(n / 64).is_some_and(|w| w >> (n % 64) & 1 == 1);
    (0x120..0x130).any(bit) || (0x130..0x13f).any(bit)
}

pub fn kind_of(vendor: &str, name: &str) -> &'static str {
    let n = name.to_lowercase();
    match vendor {
        "045e" => "xbox",
        "054c" => "playstation",
        "057e" => "nintendo",
        "28de" => "steam",
        _ if n.contains("xbox") || n.contains("x-box") => "xbox",
        _ if n.contains("dualsense") || n.contains("dualshock") || n.contains("playstation") => "playstation",
        _ if n.contains("nintendo") || n.contains("joy-con") || n.contains("pro controller") => "nintendo",
        _ => "other",
    }
}

pub fn connection_of(bustype: &str, driver: &str) -> &'static str {
    if driver.contains("xone") {
        return "wireless";
    }
    match bustype {
        "0003" => "usb",
        "0005" => "bluetooth",
        _ => "other",
    }
}

fn module_installed(names: &[&str]) -> bool {
    let rel = read("/proc/sys/kernel/osrelease");
    if rel.is_empty() {
        return false;
    }
    names.iter().any(|n| Path::new(&format!("/sys/module/{}", n.replace('-', "_"))).exists())
        || walk_has(&Path::new("/usr/lib/modules").join(&rel), names, 0)
}

fn walk_has(dir: &Path, names: &[&str], depth: u32) -> bool {
    if depth > 6 {
        return false;
    }
    let Ok(rd) = fs::read_dir(dir) else { return false };
    for e in rd.flatten() {
        let p = e.path();
        let f = e.file_name().to_string_lossy().to_string();
        if p.is_dir() {
            if walk_has(&p, names, depth + 1) {
                return true;
            }
        } else if names.iter().any(|n| f.starts_with(&format!("{n}.ko"))) {
            return true;
        }
    }
    false
}

/// Battery of a pad: a power_supply with scope=Device below the same HID device.
fn battery_for(input_dev: &Path) -> (Option<u32>, bool) {
    let Ok(real) = fs::canonicalize(input_dev) else { return (None, false) };
    let Ok(rd) = fs::read_dir("/sys/class/power_supply") else { return (None, false) };
    for e in rd.flatten() {
        let p = e.path();
        if read(p.join("scope")) != "Device" {
            continue;
        }
        let Ok(ps) = fs::canonicalize(&p) else { continue };
        // the supply and the input node share the HID device as an ancestor
        let mut anc = real.clone();
        for _ in 0..4 {
            if !anc.pop() {
                break;
            }
            if ps.starts_with(&anc) && anc.components().count() > 4 {
                let cap = read(p.join("capacity")).parse().ok();
                let charging = read(p.join("status")) == "Charging";
                return (cap, charging);
            }
        }
    }
    (None, false)
}

pub fn scan() -> Controllers {
    let mut pads = Vec::new();
    if let Ok(rd) = fs::read_dir("/sys/class/input") {
        let mut names: Vec<_> = rd.flatten().map(|e| e.file_name().to_string_lossy().to_string()).collect();
        names.sort();
        for js in names.iter().filter(|n| n.starts_with("js")) {
            let dev = Path::new("/sys/class/input").join(js).join("device");
            if !has_pad_buttons(&read(dev.join("capabilities/key"))) {
                continue;
            }
            let name = read(dev.join("name"));
            let vendor = read(dev.join("id/vendor"));
            let bustype = read(dev.join("id/bustype"));
            let driver = fs::read_link(dev.join("device/driver"))
                .ok()
                .and_then(|p| p.file_name().map(|f| f.to_string_lossy().to_string()))
                .unwrap_or_default();
            let event = fs::read_dir(&dev)
                .ok()
                .and_then(|rd| rd.flatten().map(|e| e.file_name().to_string_lossy().to_string()).find(|n| n.starts_with("event")))
                .unwrap_or_default();
            let (battery, charging) = battery_for(&dev);
            pads.push(Pad {
                kind: kind_of(&vendor, &name).into(),
                connection: connection_of(&bustype, &driver).into(),
                name,
                battery,
                charging,
                event,
            });
        }
    }
    let dongle = fs::read_dir("/sys/bus/usb/devices")
        .map(|rd| {
            rd.flatten().any(|e| {
                let p = e.path();
                read(p.join("idVendor")) == "045e" && DONGLES.contains(&read(p.join("idProduct")).as_str())
            })
        })
        .unwrap_or(false);
    let bluetooth = fs::read_dir("/sys/class/bluetooth").map(|mut rd| rd.next().is_some()).unwrap_or(false);
    Controllers {
        pads,
        dongle,
        xone: module_installed(&["xone-dongle", "xone_dongle", "xone-wired", "xone_wired"]),
        xpadneo: module_installed(&["hid-xpadneo", "hid_xpadneo"]),
        bluetooth,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn kinds_and_connections() {
        assert_eq!(kind_of("045e", "Microsoft X-Box 360 pad"), "xbox");
        assert_eq!(kind_of("054c", "Sony Interactive Entertainment DualSense"), "playstation");
        assert_eq!(kind_of("0000", "Nintendo Switch Pro Controller"), "nintendo");
        assert_eq!(kind_of("2dc8", "8BitDo Pro 2"), "other");
        assert_eq!(connection_of("0005", "xpadneo"), "bluetooth");
        assert_eq!(connection_of("0003", "xpad"), "usb");
        assert_eq!(connection_of("0006", "xone-gip"), "wireless");
        // BTN_SOUTH (0x130) set in word 4 of a 64-bit bitmap
        assert!(has_pad_buttons("7fdb000000000000 0 0 0 0"));
        // only BTN_LEFT (0x110): a mouse/tablet
        assert!(!has_pad_buttons("10000 0 0 0 0"));
    }
}
