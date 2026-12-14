//! The inventory a scan produces and the manifest an export writes: one model, rendered as text
//! (for people) and JSON (for the installer and `import`).

use super::pkgmap::Disposition;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum How {
    /// Small state copied into the bundle.
    Copy,
    /// Bulk data that stays where it is; import only registers it (fstab, Steam, units).
    Keep,
    /// Reported only (nothing to carry, or carried by another item).
    Info,
}

impl How {
    pub fn as_str(self) -> &'static str {
        match self {
            How::Copy => "copy",
            How::Keep => "keep-in-place",
            How::Info => "info",
        }
    }
}

/// One separately tickable piece of an item (a profile, a model folder, a unit, a key file).
/// `entry` is the omit key's second half: a path, or a name where there is no path.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Part {
    pub entry: String,
    pub label: String,
    /// the group the wizard files it under (with its own tick and "N of M kept")
    pub group: String,
    pub bytes: Option<u64>,
    pub note: String,
}

impl Part {
    pub fn new(entry: impl Into<String>, label: impl Into<String>, group: &str) -> Part {
        Part {
            entry: entry.into(),
            label: label.into(),
            group: group.to_string(),
            bytes: None,
            note: String::new(),
        }
    }
    pub fn sized(mut self, bytes: Option<u64>) -> Part {
        self.bytes = bytes;
        self
    }
    pub fn note(mut self, note: impl Into<String>) -> Part {
        self.note = note.into();
        self
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Item {
    /// Stable id, `<category>.<name>` (e.g. `identity.ssh-host-keys`).
    pub id: String,
    pub category: &'static str,
    pub label: String,
    pub how: How,
    pub paths: Vec<String>,
    pub bytes: Option<u64>,
    /// Holds keys, passwords, tokens or session cookies.
    pub secret: bool,
    /// Ticked in the checklist unless the user unticks it.
    pub default_on: bool,
    /// Extra lines (never secret values).
    pub detail: Vec<String>,
    /// Conflict check per entry (`conflicts::classify`), filled after the scan.
    pub flags: Vec<super::conflicts::Flag>,
    /// The item's separately tickable pieces; empty = the entries are the item's paths (or unit
    /// names). A part left out is named `<item-id>:<entry>` in the omit list.
    pub parts: Vec<Part>,
}

impl Item {
    /// Make `parts` the item's pieces. A Copy item then carries exactly their paths (an omitted
    /// piece is not copied); Keep and Info items keep their registered `paths`.
    pub fn set_parts(&mut self, parts: Vec<Part>) {
        if self.how == How::Copy {
            let paths: Vec<String> = parts
                .iter()
                .filter(|p| p.entry.starts_with('/'))
                .map(|p| p.entry.clone())
                .collect();
            if !paths.is_empty() {
                self.paths = paths;
            }
        }
        self.parts = parts;
    }
}

impl Item {
    pub fn new(id: &str, category: &'static str, label: impl Into<String>, how: How) -> Item {
        Item {
            id: id.to_string(),
            category,
            label: label.into(),
            how,
            paths: Vec::new(),
            bytes: None,
            secret: false,
            default_on: how != How::Info,
            detail: Vec::new(),
            flags: Vec::new(),
            parts: Vec::new(),
        }
    }
}

#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Volume {
    pub path: String,
    pub kind: String,
    pub fstype: String,
    pub size: u64,
    pub used: Option<u64>,
    pub mounts: Vec<String>,
    pub uuid: String,
    pub label: String,
    /// `system` (root, /boot, ESP, swap), `data` (to keep), `other`.
    pub role: &'static str,
    pub partuuid: String,
    /// the whole disk this partition is on (`/dev/nvme0n1`)
    pub disk: String,
    pub esp: bool,
}

#[derive(Debug, Clone, Default)]
pub struct Inventory {
    pub host: String,
    pub distro: String,
    pub distro_id: String,
    pub distro_like: String,
    pub kernel: String,
    pub bootloader: String,
    pub encryption: Vec<String>,
    pub root_fs: String,
    pub subvolumes: Vec<(String, String)>,
    pub volumes: Vec<Volume>,
    pub packages: Vec<(String, Disposition)>,
    pub items: Vec<Item>,
    /// Why in-place adoption is impossible; None when it is possible.
    pub adopt_blocker: Option<String>,
    /// desktop file of the user's default browser (mimeapps.list / kdeglobals)
    pub default_browser: Option<String>,
    pub warnings: Vec<String>,
}

// ---------------------------------------------------------------- JSON writing

pub fn jstr(s: &str) -> String {
    let mut o = String::with_capacity(s.len() + 2);
    o.push('"');
    for c in s.chars() {
        match c {
            '"' => o.push_str("\\\""),
            '\\' => o.push_str("\\\\"),
            '\n' => o.push_str("\\n"),
            '\r' => o.push_str("\\r"),
            '\t' => o.push_str("\\t"),
            c if (c as u32) < 0x20 => o.push_str(&format!("\\u{:04x}", c as u32)),
            c => o.push(c),
        }
    }
    o.push('"');
    o
}

fn jlist<T>(xs: &[T], f: impl Fn(&T) -> String) -> String {
    format!("[{}]", xs.iter().map(f).collect::<Vec<_>>().join(","))
}

fn jopt(v: Option<u64>) -> String {
    v.map_or("null".into(), |n| n.to_string())
}

pub fn item_json(i: &Item) -> String {
    format!(
        "{{\"id\":{},\"category\":{},\"label\":{},\"how\":{},\"paths\":{},\"bytes\":{},\"secret\":{},\"default_on\":{},\"detail\":{},\"flags\":{},\"parts\":{}}}",
        jstr(&i.id),
        jstr(i.category),
        jstr(&i.label),
        jstr(i.how.as_str()),
        jlist(&i.paths, |p| jstr(p)),
        jopt(i.bytes),
        i.secret,
        i.default_on,
        jlist(&i.detail, |d| jstr(d)),
        jlist(&i.flags, |f| format!(
            "{{\"entry\":{},\"key\":{},\"level\":{},\"area\":{},\"reason\":{}}}",
            jstr(&f.entry),
            jstr(&super::conflicts::omit_key(&i.id, &f.entry)),
            jstr(f.level.as_str()),
            jstr(f.area),
            jstr(f.reason)
        )),
        jlist(&i.parts, |p| format!(
            "{{\"entry\":{},\"key\":{},\"label\":{},\"group\":{},\"bytes\":{},\"note\":{}}}",
            jstr(&p.entry),
            jstr(&super::conflicts::omit_key(&i.id, &p.entry)),
            jstr(&p.label),
            jstr(&p.group),
            jopt(p.bytes),
            jstr(&p.note)
        )),
    )
}

pub fn inventory_json(inv: &Inventory) -> String {
    let vols = jlist(&inv.volumes, |v| {
        format!(
            "{{\"path\":{},\"kind\":{},\"fstype\":{},\"size\":{},\"used\":{},\"mounts\":{},\"uuid\":{},\"label\":{},\"role\":{},\"partuuid\":{},\"disk\":{},\"esp\":{}}}",
            jstr(&v.path), jstr(&v.kind), jstr(&v.fstype), v.size, jopt(v.used),
            jlist(&v.mounts, |m| jstr(m)), jstr(&v.uuid), jstr(&v.label), jstr(v.role),
            jstr(&v.partuuid), jstr(&v.disk), v.esp
        )
    });
    let pkgs = jlist(&inv.packages, |(n, d)| {
        let extra = match d {
            Disposition::Keep { repo } | Disposition::Unmapped { repo } => {
                format!(",\"repo\":{}", jstr(repo))
            }
            Disposition::Replace { with, why } => {
                format!(",\"with\":{},\"why\":{}", jstr(with), jstr(why))
            }
            Disposition::Drop { why } => format!(",\"why\":{}", jstr(why)),
            _ => String::new(),
        };
        // the answers' starting point for this package (answers::defaults), for the wizard
        let keep = !matches!(d, Disposition::Drop { .. } | Disposition::Unmapped { .. })
            && !super::answers::superseded_by_samurai(n);
        format!(
            "{{\"name\":{},\"map\":{}{extra},\"default_keep\":{keep},\"service\":{}}}",
            jstr(n),
            jstr(d.kind()),
            super::answers::service_of(n).map_or("null".to_string(), jstr)
        )
    });
    let subs = jlist(&inv.subvolumes, |(s, m)| {
        format!("{{\"subvol\":{},\"mount\":{}}}", jstr(s), jstr(m))
    });
    let adopt = match &inv.adopt_blocker {
        None => "{\"possible\":true}".to_string(),
        Some(e) => format!("{{\"possible\":false,\"why\":{}}}", jstr(e)),
    };
    format!(
        "{{\"format\":\"samurai-migrate-inventory/1\",\"host\":{},\"distro\":{},\"distro_id\":{},\"distro_like\":{},\"kernel\":{},\"bootloader\":{},\"encryption\":{},\"root_fs\":{},\"subvolumes\":{subs},\"volumes\":{vols},\"packages\":{pkgs},\"items\":{},\"adopt\":{adopt},\"default_browser\":{},\"warnings\":{}}}\n",
        jstr(&inv.host), jstr(&inv.distro), jstr(&inv.distro_id), jstr(&inv.distro_like),
        jstr(&inv.kernel), jstr(&inv.bootloader), jlist(&inv.encryption, |e| jstr(e)),
        jstr(&inv.root_fs), jlist(&inv.items, item_json),
        inv.default_browser.as_deref().map_or("null".into(), jstr), jlist(&inv.warnings, |w| jstr(w)),
    )
}

// ---------------------------------------------------------------- text

const PARTS_IN_TEXT: usize = 30;

pub fn inventory_text(inv: &Inventory) -> String {
    use super::parse::human;
    let mut o = String::new();
    o.push_str(&format!(
        "{} — {} ({}), kernel {}\nboot: {} · root: {} · encryption: {}\n",
        inv.host,
        inv.distro,
        inv.distro_id,
        inv.kernel,
        inv.bootloader,
        inv.root_fs,
        if inv.encryption.is_empty() {
            "none".to_string()
        } else {
            inv.encryption.join(", ")
        }
    ));
    o.push_str(&match &inv.adopt_blocker {
        None => "in-place adoption: possible\n".to_string(),
        Some(e) => format!("in-place adoption: no ({e})\n"),
    });
    o.push_str("\nvolumes\n");
    for v in &inv.volumes {
        o.push_str(&format!(
            "  {:<6} {:<18} {:<8} {:>10} used {:>10}  {}\n",
            v.role,
            v.path,
            v.fstype,
            human(v.size),
            v.used.map_or("-".into(), human),
            v.mounts.join(" ")
        ));
    }
    if !inv.subvolumes.is_empty() {
        o.push_str("btrfs subvolumes (mounted)\n");
        for (s, m) in &inv.subvolumes {
            o.push_str(&format!("  {s} -> {m}\n"));
        }
    }
    let mut counts = std::collections::BTreeMap::<&str, usize>::new();
    for (_, d) in &inv.packages {
        *counts.entry(d.kind()).or_default() += 1;
    }
    o.push_str(&format!(
        "\npackages (explicit): {} — {}\n",
        inv.packages.len(),
        counts
            .iter()
            .map(|(k, n)| format!("{k} {n}"))
            .collect::<Vec<_>>()
            .join(", ")
    ));
    for (n, d) in &inv.packages {
        match d {
            Disposition::Unmapped { repo } => o.push_str(&format!("  unmapped: {n} [{repo}]\n")),
            Disposition::Replace { with, .. } => o.push_str(&format!("  replace: {n} -> {with}\n")),
            _ => {}
        }
    }
    let mut cat = "";
    for i in &inv.items {
        if i.category != cat {
            cat = i.category;
            o.push_str(&format!("\n{cat}\n"));
        }
        o.push_str(&format!(
            "  [{}] {:<34} {:<13} {:>10}{}  {}\n",
            if i.default_on { "x" } else { " " },
            i.id,
            i.how.as_str(),
            i.bytes.map_or(String::new(), human),
            if i.secret { " 🔒" } else { "" },
            i.label
        ));
        for d in &i.detail {
            o.push_str(&format!("        {d}\n"));
        }
        for p in i.parts.iter().take(PARTS_IN_TEXT) {
            o.push_str(&format!(
                "        - [{}] {}{}\n",
                p.group,
                p.label,
                p.bytes.map_or(String::new(), |b| format!("  {}", human(b)))
            ));
        }
        if i.parts.len() > PARTS_IN_TEXT {
            o.push_str(&format!(
                "        … {} more parts (scan --json lists all)\n",
                i.parts.len() - PARTS_IN_TEXT
            ));
        }
    }
    let mut flagged: Vec<(&Item, &super::conflicts::Flag)> = inv
        .items
        .iter()
        .flat_map(|i| i.flags.iter().map(move |f| (i, f)))
        .collect();
    if !flagged.is_empty() {
        flagged.sort_by_key(|(i, f)| (f.level, f.area, i.id.clone(), f.entry.clone()));
        o.push_str("\nPossible conflicts with the new system\n");
        o.push_str("  (base/conflict entries are left out by default; review entries are kept)\n");
        for (i, f) in flagged {
            o.push_str(&format!(
                "  {:<8} {:<9} {}:{}\n           {}\n",
                f.level.as_str(),
                f.area,
                i.id,
                f.entry,
                f.reason
            ));
        }
    }
    if !inv.warnings.is_empty() {
        o.push_str("\nwarnings\n");
        for w in &inv.warnings {
            o.push_str(&format!("  ! {w}\n"));
        }
    }
    o
}
