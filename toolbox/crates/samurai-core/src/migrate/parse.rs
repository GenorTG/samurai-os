//! Pure parsers for the migration scanner: every input is the text a tool or file gave us.

use std::collections::BTreeMap;

/// One line of `lsblk -P -b -o ...`: `KEY="value"` pairs. lsblk escapes with `\xNN`.
pub fn lsblk_pairs(line: &str) -> BTreeMap<String, String> {
    let mut out = BTreeMap::new();
    let mut rest = line.trim();
    while let Some(eq) = rest.find("=\"") {
        let key = rest[..eq].trim().to_string();
        let after = &rest[eq + 2..];
        let Some(end) = after.find('"') else { break };
        out.insert(key, unescape_hex(&after[..end]));
        rest = &after[end + 1..];
    }
    out
}

fn unescape_hex(s: &str) -> String {
    let b = s.as_bytes();
    let mut out = Vec::with_capacity(b.len());
    let mut i = 0;
    while i < b.len() {
        if b[i] == b'\\' && i + 3 < b.len() && b[i + 1] == b'x' {
            if let Ok(v) = u8::from_str_radix(&s[i + 2..i + 4], 16) {
                out.push(v);
                i += 4;
                continue;
            }
        }
        out.push(b[i]);
        i += 1;
    }
    String::from_utf8_lossy(&out).into_owned()
}

/// `Backup Files` entries pacman marks `[modified]` in `pacman -Qii` output: (package, path).
pub fn modified_backup_files(qii: &str) -> Vec<(String, String)> {
    let mut out = Vec::new();
    let mut pkg = String::new();
    let mut in_backup = false;
    for line in qii.lines() {
        if let Some(v) = line.strip_prefix("Name") {
            if let Some(v) = v.trim_start().strip_prefix(':') {
                pkg = v.trim().to_string();
                in_backup = false;
                continue;
            }
        }
        if line.starts_with("Backup Files") {
            in_backup = true;
            let first = line.split_once(':').map(|x| x.1).unwrap_or("");
            push_modified(&mut out, &pkg, first);
            continue;
        }
        if in_backup {
            if line.starts_with(' ') || line.starts_with('\t') {
                push_modified(&mut out, &pkg, line);
            } else {
                in_backup = false;
            }
        }
    }
    out
}

fn push_modified(out: &mut Vec<(String, String)>, pkg: &str, entry: &str) {
    let entry = entry.trim();
    if let Some(path) = entry.strip_suffix("[modified]") {
        out.push((pkg.to_string(), path.trim().to_string()));
    }
}

/// Library paths from Steam's `libraryfolders.vdf` (`"path"  "/mnt/games/SteamLibrary"`).
pub fn steam_library_paths(vdf: &str) -> Vec<String> {
    vdf.lines()
        .filter_map(|l| {
            let mut q = quoted(l);
            (q.next()?.eq_ignore_ascii_case("path"))
                .then(|| q.next())
                .flatten()
                .map(|p| p.replace("\\\\", "\\"))
        })
        .collect()
}

/// A field of an `appmanifest_*.acf` (`"SizeOnDisk"  "123"`).
pub fn acf_field<'a>(acf: &'a str, key: &str) -> Option<&'a str> {
    acf.lines().find_map(|l| {
        let mut q = quoted(l);
        (q.next()? == key).then(|| q.next()).flatten()
    })
}

fn quoted(line: &str) -> impl Iterator<Item = &str> {
    line.split('"').skip(1).step_by(2)
}

/// `[Section]` -> `Path=` from Firefox's profiles.ini; relative paths are kept as written.
pub fn firefox_profiles(ini: &str) -> Vec<(String, bool)> {
    let mut out = Vec::new();
    let mut path: Option<String> = None;
    let mut relative = true;
    let mut in_profile = false;
    let flush = |out: &mut Vec<(String, bool)>, path: &mut Option<String>, rel: bool| {
        if let Some(p) = path.take() {
            out.push((p, rel));
        }
    };
    for line in ini.lines().map(str::trim) {
        if line.starts_with('[') {
            flush(&mut out, &mut path, relative);
            in_profile = line.starts_with("[Profile");
            relative = true;
        } else if in_profile {
            if let Some(v) = line.strip_prefix("Path=") {
                path = Some(v.to_string());
            } else if let Some(v) = line.strip_prefix("IsRelative=") {
                relative = v != "0";
            }
        }
    }
    flush(&mut out, &mut path, relative);
    out
}

/// `--port 8188` / `--port=8188` in a command line.
pub fn port_flag(cmd: &str) -> Option<u16> {
    let mut words = cmd.split_whitespace();
    while let Some(w) = words.next() {
        if w == "--port" {
            return words
                .next()?
                .trim_matches(|c| c == '"' || c == '\'')
                .parse()
                .ok();
        }
        if let Some(v) = w.strip_prefix("--port=") {
            return v.parse().ok();
        }
    }
    None
}

/// `Host` patterns of an ssh_config (names only; wildcards dropped).
pub fn ssh_hosts(cfg: &str) -> Vec<String> {
    let mut out = Vec::new();
    for line in cfg.lines().map(str::trim) {
        let mut w = line.split_whitespace();
        if w.next().is_some_and(|k| k.eq_ignore_ascii_case("host")) {
            out.extend(
                w.filter(|h| !h.contains('*') && !h.contains('?'))
                    .map(str::to_string),
            );
        }
    }
    out
}

/// Lines of `systemctl list-unit-files --no-legend`: names whose state is `enabled`.
pub fn enabled_units(listing: &str) -> Vec<String> {
    listing
        .lines()
        .filter_map(|l| {
            let mut w = l.split_whitespace();
            let name = w.next()?;
            (w.next()? == "enabled").then(|| name.to_string())
        })
        .collect()
}

/// `KEY=value` of an os-release file, quotes removed.
pub fn os_release(text: &str) -> BTreeMap<String, String> {
    text.lines()
        .filter_map(|l| l.split_once('='))
        .map(|(k, v)| (k.trim().to_string(), v.trim().trim_matches('"').to_string()))
        .collect()
}

/// tailscaled state is plain JSON unless `--encrypt-state` sealed it to this TPM.
pub fn tailscale_state_plain(first_bytes: &[u8]) -> bool {
    first_bytes
        .iter()
        .find(|b| !b.is_ascii_whitespace())
        .is_some_and(|b| *b == b'{')
}

pub fn human(bytes: u64) -> String {
    const U: [&str; 5] = ["B", "KiB", "MiB", "GiB", "TiB"];
    let mut v = bytes as f64;
    let mut i = 0;
    while v >= 1024.0 && i < U.len() - 1 {
        v /= 1024.0;
        i += 1;
    }
    if i == 0 {
        format!("{bytes} B")
    } else {
        format!("{v:.1} {}", U[i])
    }
}

/// The default web browser's desktop file: mimeapps.list `[Default Applications]`
/// x-scheme-handler/https (or http), else KDE's `BrowserApplication` in kdeglobals.
pub fn default_browser(mimeapps: &str, kdeglobals: &str) -> Option<String> {
    let mut in_defaults = false;
    for key in ["x-scheme-handler/https", "x-scheme-handler/http"] {
        for line in mimeapps.lines().map(str::trim) {
            if line.starts_with('[') {
                in_defaults = line == "[Default Applications]";
            } else if in_defaults {
                if let Some(v) = line.strip_prefix(key).and_then(|r| r.strip_prefix('=')) {
                    if let Some(first) = v.split(';').find(|x| !x.is_empty()) {
                        return Some(first.to_string());
                    }
                }
            }
        }
    }
    kdeglobals
        .lines()
        .find_map(|l| l.trim().strip_prefix("BrowserApplication="))
        .map(|v| v.trim_start_matches('!').to_string())
        .filter(|v| !v.is_empty())
}

/// Catalog id (category "browsers") for a browser's desktop file.
pub fn browser_catalog_id(desktop: &str) -> Option<&'static str> {
    let d = desktop.trim_end_matches(".desktop");
    Some(match d {
        "firefox" => "firefox",
        "firefox-esr" => "firefoxEsr",
        "librewolf" => "librewolf",
        "firedragon" => "firedragon",
        "chromium" => "chromium",
        "brave-browser" | "brave" => "brave",
        "vivaldi-stable" | "vivaldi" => "vivaldi",
        "org.kde.falkon" | "falkon" => "falkon",
        "org.qutebrowser.qutebrowser" => "qutebrowser",
        "torbrowser" | "torbrowser-launcher" => "torBrowser",
        _ => return None,
    })
}

/// `path` values of Samba shares (smb.conf sections other than [global]/[homes]/[printers]).
pub fn samba_shares(conf: &str) -> Vec<(String, String)> {
    let mut out = Vec::new();
    let mut section = String::new();
    for line in conf.lines().map(str::trim) {
        if line.starts_with('#') || line.starts_with(';') {
            continue;
        }
        if line.starts_with('[') && line.ends_with(']') {
            section = line[1..line.len() - 1].to_string();
        } else if let Some((k, v)) = line.split_once('=') {
            if k.trim().eq_ignore_ascii_case("path")
                && !["global", "homes", "printers", "print$"]
                    .contains(&section.to_lowercase().as_str())
            {
                out.push((section.clone(), v.trim().to_string()));
            }
        }
    }
    out
}

/// Syncthing folder paths from its config.xml (`<folder ... path="...">`).
pub fn syncthing_folders(xml: &str) -> Vec<String> {
    xml.split("<folder ")
        .skip(1)
        .filter_map(|f| {
            let tag = f.split('>').next()?;
            let i = tag
                .find(" path=\"")
                .map(|i| i + 7)
                .or_else(|| tag.strip_prefix("path=\"").map(|_| 6))?;
            Some(tag[i..].split('"').next()?.replace("&amp;", "&"))
        })
        .collect()
}
