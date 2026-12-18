//! `samurai perf` (Toolbox "Performance & power"): read and set the handful of kernel and
//! service knobs that matter on a desktop, plus startup apps and GPU status.
//!
//! Every setting is a value from a closed set (the kernel's own list of choices, or a numeric
//! range) written to one fixed file; nothing the caller types becomes a path or an option. Changes
//! apply now and are made persistent in a file this tool owns (`/etc/sysctl.d/99-samurai-*.conf`,
//! `/etc/tmpfiles.d/samurai-thp.conf`, `/etc/udev/rules.d/60-samurai-ioscheduler.rules`,
//! `/etc/systemd/zram-generator.conf`), so removing that file undoes the setting.

use crate::health::json_escape;
use crate::health::system::System;
use crate::security::is_root;

pub const USAGE: &str = "usage: samurai perf <command>

  status [--json]                      governor, power profile, zram, swappiness, THP, disks, GPUs
  governor <name>                      CPU frequency governor for every core (root)
  profile <power-saver|balanced|performance>   power-profiles-daemon profile (your account)
  zram <on|off> [--size MiB]           compressed swap in RAM; applies at once when possible (root)
  swappiness <0-200>                   how eagerly the kernel swaps; persistent (root)
  scheduler <disk> <name>              I/O scheduler of one disk, e.g. sda bfq; persistent (root)
  thp <always|madvise|never>           transparent hugepages; persistent (root)
  autostart list [--json]              programs started at login
  autostart <disable|enable> <file.desktop>   turn one off or on for your account
  gpu [--json]                         graphics cards, driver, load, memory and temperature

Persistent settings live in files named samurai-*/99-samurai-* under /etc: delete the file to undo.
";

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Cmd {
    Help,
    Status { json: bool },
    Governor(String),
    Profile(String),
    Zram { on: bool, size_mib: Option<u32> },
    Swappiness(u32),
    Scheduler { disk: String, name: String },
    Thp(String),
    AutostartList { json: bool },
    Autostart { enable: bool, file: String },
    Gpu { json: bool },
}

fn word(s: &str, max: usize) -> bool {
    !s.is_empty()
        && s.len() <= max
        && s.chars()
            .all(|c| c.is_ascii_alphanumeric() || c == '-' || c == '_')
        && !s.starts_with('-')
}

/// `sda`, `nvme0n1`, `vdb`, `mmcblk0`: whole disks only, no partitions, no paths.
pub fn valid_disk(s: &str) -> bool {
    let rest = |prefix: &str| s.strip_prefix(prefix);
    let letters =
        |t: &str| !t.is_empty() && t.len() <= 3 && t.chars().all(|c| c.is_ascii_lowercase());
    let digits = |t: &str| !t.is_empty() && t.len() <= 3 && t.chars().all(|c| c.is_ascii_digit());
    for p in ["sd", "vd", "xvd", "hd"] {
        if let Some(r) = rest(p) {
            return letters(r);
        }
    }
    if let Some(r) = rest("nvme") {
        return r
            .split_once('n')
            .is_some_and(|(a, b)| digits(a) && digits(b));
    }
    rest("mmcblk").is_some_and(digits)
}

/// A `.desktop` file name, no path.
pub fn valid_desktop_file(s: &str) -> bool {
    s.len() > ".desktop".len()
        && s.len() <= 120
        && s.ends_with(".desktop")
        && !s.starts_with(['-', '.'])
        && s.chars()
            .all(|c| c.is_ascii_alphanumeric() || "-_.@+".contains(c))
        && !s.contains("..")
}

pub fn parse_args(args: &[String]) -> Result<Cmd, String> {
    let (mut json, mut size, mut help) = (false, None, false);
    let mut words: Vec<&str> = Vec::new();
    let mut it = args.iter().map(String::as_str);
    while let Some(a) = it.next() {
        match a {
            "-h" | "--help" => help = true,
            "--json" => json = true,
            "--size" => {
                size = Some(
                    it.next()
                        .and_then(|n| n.parse::<u32>().ok())
                        .filter(|n| (256..=131072).contains(n))
                        .ok_or("--size needs MiB from 256 to 131072")?,
                );
            }
            s if s.starts_with('-') => return Err(format!("unknown option: {s}")),
            s => words.push(s),
        }
    }
    if help {
        return Ok(Cmd::Help);
    }
    let plain = !json && size.is_none();
    match words.as_slice() {
        [] | ["help"] => Ok(Cmd::Help),
        ["status"] if size.is_none() => Ok(Cmd::Status { json }),
        ["gpu"] if size.is_none() => Ok(Cmd::Gpu { json }),
        ["autostart", "list"] if size.is_none() => Ok(Cmd::AutostartList { json }),
        ["zram", state @ ("on" | "off")] if !json => Ok(Cmd::Zram {
            on: *state == "on",
            size_mib: size,
        }),
        ["governor", g] if plain && word(g, 30) => Ok(Cmd::Governor((*g).to_string())),
        ["profile", p] if plain && matches!(*p, "power-saver" | "balanced" | "performance") => {
            Ok(Cmd::Profile((*p).to_string()))
        }
        ["swappiness", n] if plain => n
            .parse::<u32>()
            .ok()
            .filter(|v| *v <= 200)
            .map(Cmd::Swappiness)
            .ok_or_else(|| "swappiness is a number from 0 to 200".to_string()),
        ["scheduler", d, s] if plain && valid_disk(d) && word(s, 30) => Ok(Cmd::Scheduler {
            disk: (*d).to_string(),
            name: (*s).to_string(),
        }),
        ["scheduler", d, _] if plain && !valid_disk(d) => {
            Err(format!("{d:?} is not a whole disk name such as sda or nvme0n1"))
        }
        ["thp", m] if plain && matches!(*m, "always" | "madvise" | "never") => {
            Ok(Cmd::Thp((*m).to_string()))
        }
        ["autostart", v @ ("enable" | "disable"), f] if plain && valid_desktop_file(f) => {
            Ok(Cmd::Autostart {
                enable: *v == "enable",
                file: (*f).to_string(),
            })
        }
        _ => Err("expected: status | governor | profile | zram | swappiness | scheduler | thp | autostart | gpu (see --help)".into()),
    }
}

// ------------------------------------------------------------------------------------ parsers

/// Choices of a sysfs "pick one" file: `mq-deadline kyber [bfq] none` -> (all, active).
pub fn parse_choices(text: &str) -> (Vec<String>, Option<String>) {
    let mut all = Vec::new();
    let mut active = None;
    for w in text.split_whitespace() {
        if let Some(name) = w.strip_prefix('[').and_then(|x| x.strip_suffix(']')) {
            active = Some(name.to_string());
            all.push(name.to_string());
        } else {
            all.push(w.to_string());
        }
    }
    (all, active)
}

fn read_trim(sys: &dyn System, path: &str) -> Option<String> {
    sys.read(path)
        .map(|s| s.trim().to_string())
        .filter(|s| !s.is_empty())
}

const GOV_DIR: &str = "/sys/devices/system/cpu";
const THP: &str = "/sys/kernel/mm/transparent_hugepage/enabled";
pub const SYSCTL_CONF: &str = "/etc/sysctl.d/99-samurai-swappiness.conf";
pub const THP_CONF: &str = "/etc/tmpfiles.d/samurai-thp.conf";
pub const IOSCHED_RULES: &str = "/etc/udev/rules.d/60-samurai-ioscheduler.rules";
pub const ZRAM_CONF: &str = "/etc/systemd/zram-generator.conf";
const ZRAM_MARK: &str = "# samurai-managed: samurai perf zram";

fn cpus(sys: &dyn System) -> Vec<String> {
    sys.list_dir(GOV_DIR)
        .into_iter()
        .filter(|d| {
            d.strip_prefix("cpu")
                .is_some_and(|n| !n.is_empty() && n.chars().all(|c| c.is_ascii_digit()))
        })
        .collect()
}

/// The persistent I/O scheduler choices recorded in our udev rules: `KERNEL=="sda" ... ="bfq"`.
pub fn parse_scheduler_rules(text: &str) -> Vec<(String, String)> {
    text.lines()
        .filter_map(|l| {
            let disk = l.split("KERNEL==\"").nth(1)?.split('"').next()?;
            let name = l.split("queue/scheduler}=\"").nth(1)?.split('"').next()?;
            (valid_disk(disk) && word(name, 30)).then(|| (disk.to_string(), name.to_string()))
        })
        .collect()
}

fn render_scheduler_rules(entries: &[(String, String)]) -> String {
    let mut s = String::from("# written by samurai perf scheduler; delete a line to undo it\n");
    for (d, n) in entries {
        s.push_str(&format!(
            "ACTION==\"add|change\", SUBSYSTEM==\"block\", KERNEL==\"{d}\", ATTR{{queue/scheduler}}=\"{n}\"\n"
        ));
    }
    s
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Disk {
    pub name: String,
    pub rotational: bool,
    pub scheduler: Option<String>,
    pub choices: Vec<String>,
}

pub fn disks(sys: &dyn System) -> Vec<Disk> {
    sys.list_dir("/sys/block")
        .into_iter()
        .filter(|d| valid_disk(d))
        .filter_map(|name| {
            let (choices, scheduler) = parse_choices(&read_trim(
                sys,
                &format!("/sys/block/{name}/queue/scheduler"),
            )?);
            let rotational = read_trim(sys, &format!("/sys/block/{name}/queue/rotational"))
                .as_deref()
                == Some("1");
            Some(Disk {
                name,
                rotational,
                scheduler,
                choices,
            })
        })
        .collect()
}

#[derive(Debug, Clone, PartialEq)]
pub struct Gpu {
    pub card: String,
    pub vendor: &'static str,
    pub driver: String,
    pub busy_percent: Option<u32>,
    pub vram_used_mib: Option<u64>,
    pub vram_total_mib: Option<u64>,
    pub temp_c: Option<f64>,
}

fn vendor(id: &str) -> &'static str {
    match id {
        "0x10de" => "nvidia",
        "0x1002" => "amd",
        "0x8086" => "intel",
        _ => "other",
    }
}

pub fn gpus(sys: &dyn System) -> Vec<Gpu> {
    let mut out: Vec<Gpu> = sys
        .list_dir("/sys/class/drm")
        .into_iter()
        .filter(|c| {
            c.strip_prefix("card")
                .is_some_and(|n| !n.is_empty() && n.chars().all(|x| x.is_ascii_digit()))
        })
        .filter_map(|card| {
            let dev = format!("/sys/class/drm/{card}/device");
            let vendor = vendor(&read_trim(sys, &format!("{dev}/vendor"))?);
            let driver = sys
                .read(&format!("{dev}/uevent"))
                .and_then(|u| {
                    u.lines()
                        .find_map(|l| l.strip_prefix("DRIVER=").map(str::to_string))
                })
                .unwrap_or_else(|| "none".into());
            let num =
                |f: &str| read_trim(sys, &format!("{dev}/{f}")).and_then(|v| v.parse::<u64>().ok());
            let temp_c = sys
                .list_dir(&format!("{dev}/hwmon"))
                .first()
                .and_then(|h| read_trim(sys, &format!("{dev}/hwmon/{h}/temp1_input")))
                .and_then(|t| t.parse::<f64>().ok())
                .map(|m| m / 1000.0);
            Some(Gpu {
                card,
                vendor,
                driver,
                busy_percent: num("gpu_busy_percent").and_then(|v| u32::try_from(v).ok()),
                vram_used_mib: num("mem_info_vram_used").map(|b| b / 1048576),
                vram_total_mib: num("mem_info_vram_total").map(|b| b / 1048576),
                temp_c,
            })
        })
        .collect();
    // NVIDIA's proprietary driver exposes no load files: ask nvidia-smi for the first card
    if let Some(g) = out
        .iter_mut()
        .find(|g| g.vendor == "nvidia" && g.driver == "nvidia")
    {
        if let Some(o) = sys.run(
            "nvidia-smi",
            &[
                "--query-gpu=utilization.gpu,memory.used,memory.total,temperature.gpu",
                "--format=csv,noheader,nounits",
            ],
        ) {
            if o.code == 0 {
                let f: Vec<&str> = o
                    .stdout
                    .lines()
                    .next()
                    .unwrap_or("")
                    .split(',')
                    .map(str::trim)
                    .collect();
                if f.len() == 4 {
                    g.busy_percent = f[0].parse().ok();
                    g.vram_used_mib = f[1].parse().ok();
                    g.vram_total_mib = f[2].parse().ok();
                    g.temp_c = f[3].parse().ok();
                }
            }
        }
    }
    out
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Startup {
    pub file: String,
    pub name: String,
    pub system: bool,
    pub enabled: bool,
}

/// Value of `Key=` in the `[Desktop Entry]` group (first match, no locale variants).
pub fn desktop_key(text: &str, key: &str) -> Option<String> {
    let mut in_entry = false;
    for l in text.lines().map(str::trim) {
        if l.starts_with('[') {
            in_entry = l == "[Desktop Entry]";
        } else if in_entry {
            if let Some(v) = l.strip_prefix(key).and_then(|r| r.strip_prefix('=')) {
                return Some(v.trim().to_string());
            }
        }
    }
    None
}

fn truthy(v: Option<String>) -> bool {
    matches!(v.as_deref(), Some("true" | "1"))
}

/// Login programs: `/etc/xdg/autostart` entries, overridden by the account's own copies.
pub fn startup_apps(sys: &dyn System, home: &str) -> Vec<Startup> {
    let user_dir = format!("{home}/.config/autostart");
    let mut seen: Vec<Startup> = Vec::new();
    let mut add = |dir: &str, system: bool| {
        for f in sys
            .list_dir(dir)
            .into_iter()
            .filter(|f| valid_desktop_file(f))
        {
            let Some(text) = sys.read(&format!("{dir}/{f}")) else {
                continue;
            };
            let enabled = !truthy(desktop_key(&text, "Hidden"))
                && desktop_key(&text, "X-GNOME-Autostart-enabled").as_deref() != Some("false");
            let name = desktop_key(&text, "Name").unwrap_or_else(|| f.clone());
            let item = Startup {
                file: f.clone(),
                name,
                system: system && !seen.iter().any(|s| s.file == f),
                enabled,
            };
            match seen.iter_mut().find(|s| s.file == f) {
                Some(old) => {
                    // the account's copy decides whether it runs; the system copy names it
                    old.enabled = item.enabled;
                    if item.name != item.file {
                        old.name = item.name;
                    }
                }
                None => seen.push(item),
            }
        }
    };
    add("/etc/xdg/autostart", true);
    add(&user_dir, false);
    seen.sort_by_key(|a| a.name.to_lowercase());
    seen
}

fn status(sys: &dyn System, json: bool, home: &str) -> String {
    let (govs, gov) = {
        let (all, _) = parse_choices(
            &read_trim(
                sys,
                &format!("{GOV_DIR}/cpu0/cpufreq/scaling_available_governors"),
            )
            .unwrap_or_default(),
        );
        (
            all,
            read_trim(sys, &format!("{GOV_DIR}/cpu0/cpufreq/scaling_governor")),
        )
    };
    let profile = sys
        .run("powerprofilesctl", &["get"])
        .filter(|o| o.code == 0)
        .map(|o| o.stdout.trim().to_string());
    let profiles: Vec<String> = sys
        .run("powerprofilesctl", &["list"])
        .map(|o| {
            o.stdout
                .lines()
                .filter_map(|l| {
                    l.trim()
                        .trim_start_matches('*')
                        .trim()
                        .strip_suffix(':')
                        .map(str::to_string)
                })
                .collect()
        })
        .unwrap_or_default();
    let zram_active = sys.exists("/sys/block/zram0");
    let zram_size_mib = read_trim(sys, "/sys/block/zram0/disksize")
        .and_then(|v| v.parse::<u64>().ok())
        .map(|b| b / 1048576);
    let zram_conf = sys.read(ZRAM_CONF);
    let swappiness = read_trim(sys, "/proc/sys/vm/swappiness").and_then(|v| v.parse::<u32>().ok());
    let (thp_all, thp) = parse_choices(&read_trim(sys, THP).unwrap_or_default());
    let disks = disks(sys);
    let gpus = gpus(sys);
    let startup = startup_apps(sys, home);
    if json {
        let list = |v: &[String]| {
            v.iter()
                .map(|x| format!("\"{}\"", json_escape(x)))
                .collect::<Vec<_>>()
                .join(",")
        };
        let opt = |v: &Option<String>| {
            v.as_ref()
                .map_or("null".to_string(), |x| format!("\"{}\"", json_escape(x)))
        };
        let disk_rows: Vec<String> = disks
            .iter()
            .map(|d| {
                format!(
                    "{{\"name\":\"{}\",\"rotational\":{},\"scheduler\":{},\"choices\":[{}]}}",
                    d.name,
                    d.rotational,
                    opt(&d.scheduler),
                    list(&d.choices)
                )
            })
            .collect();
        return format!(
            "{{\"governor\":{},\"governors\":[{}],\"profile\":{},\"profiles\":[{}],\"zram\":{{\"active\":{zram_active},\"size_mib\":{},\"managed\":{}}},\"swappiness\":{},\"thp\":{},\"thp_choices\":[{}],\"disks\":[{}],\"gpus\":{},\"startup_apps\":{}}}\n",
            opt(&gov),
            list(&govs),
            opt(&profile),
            list(&profiles),
            zram_size_mib.map_or("null".to_string(), |v| v.to_string()),
            zram_conf.as_deref().is_some_and(|c| c.contains(ZRAM_MARK)),
            swappiness.map_or("null".to_string(), |v| v.to_string()),
            opt(&thp),
            list(&thp_all),
            disk_rows.join(","),
            gpus_json(&gpus),
            startup.len()
        );
    }
    let mut t = String::new();
    t.push_str(&format!(
        "CPU governor     {} (choices: {})\n",
        gov.as_deref().unwrap_or("unknown"),
        govs.join(", ")
    ));
    t.push_str(&format!(
        "power profile    {}\n",
        profile
            .as_deref()
            .unwrap_or("power-profiles-daemon not running")
    ));
    t.push_str(&format!(
        "zram             {}\n",
        match (zram_active, zram_size_mib) {
            (true, Some(s)) => format!("on, {s} MiB"),
            (true, None) => "on".to_string(),
            _ => "off".to_string(),
        }
    ));
    t.push_str(&format!(
        "swappiness       {}\n",
        swappiness.map_or("unknown".to_string(), |v| v.to_string())
    ));
    t.push_str(&format!(
        "hugepages        {}\n",
        thp.as_deref().unwrap_or("unknown")
    ));
    for d in &disks {
        t.push_str(&format!(
            "disk {:<10}  {} ({}; choices: {})\n",
            d.name,
            d.scheduler.as_deref().unwrap_or("?"),
            if d.rotational {
                "hard disk"
            } else {
                "SSD/NVMe"
            },
            d.choices.join(", ")
        ));
    }
    t.push_str(&format!("startup apps     {}\n", startup.len()));
    t
}

fn gpus_json(g: &[Gpu]) -> String {
    let n = |v: Option<u64>| v.map_or("null".to_string(), |x| x.to_string());
    let rows: Vec<String> = g
        .iter()
        .map(|x| {
            format!(
                "{{\"card\":\"{}\",\"vendor\":\"{}\",\"driver\":\"{}\",\"busy_percent\":{},\"vram_used_mib\":{},\"vram_total_mib\":{},\"temp_c\":{}}}",
                json_escape(&x.card),
                x.vendor,
                json_escape(&x.driver),
                n(x.busy_percent.map(u64::from)),
                n(x.vram_used_mib),
                n(x.vram_total_mib),
                x.temp_c.map_or("null".to_string(), |t| format!("{t:.1}"))
            )
        })
        .collect();
    format!("[{}]", rows.join(","))
}

// -------------------------------------------------------------------------------------- run

fn need_root(sys: &dyn System, what: &str) -> Result<(), String> {
    if is_root(sys) {
        Ok(())
    } else {
        Err(format!("{what} needs root (try: sudo samurai perf ...)"))
    }
}

fn run_ok(sys: &dyn System, prog: &str, args: &[&str]) -> Result<(), String> {
    match sys.run(prog, args) {
        Some(o) if o.code == 0 => Ok(()),
        Some(o) => Err(format!("{prog} {} exited {}", args.join(" "), o.code)),
        None => Err(format!("{prog} is not installed")),
    }
}

pub fn run(sys: &dyn System, cmd: &Cmd, home: &str) -> Result<String, String> {
    match cmd {
        Cmd::Help => Ok(USAGE.to_string()),
        Cmd::Status { json } => Ok(status(sys, *json, home)),
        Cmd::Gpu { json } => {
            let g = gpus(sys);
            if *json {
                return Ok(format!("{}\n", gpus_json(&g)));
            }
            if g.is_empty() {
                return Ok("no graphics card found\n".into());
            }
            Ok(g.iter()
                .map(|x| {
                    format!(
                        "{} {} driver {}{}{}{}\n",
                        x.card,
                        x.vendor,
                        x.driver,
                        x.busy_percent
                            .map_or(String::new(), |v| format!(", {v}% busy")),
                        x.vram_used_mib
                            .zip(x.vram_total_mib)
                            .map_or(String::new(), |(u, t)| format!(", {u}/{t} MiB")),
                        x.temp_c.map_or(String::new(), |t| format!(", {t:.0} C"))
                    )
                })
                .collect())
        }
        Cmd::AutostartList { json } => {
            let apps = startup_apps(sys, home);
            if *json {
                let rows: Vec<String> = apps
                    .iter()
                    .map(|a| {
                        format!(
                            "{{\"file\":\"{}\",\"name\":\"{}\",\"system\":{},\"enabled\":{}}}",
                            json_escape(&a.file),
                            json_escape(&a.name),
                            a.system,
                            a.enabled
                        )
                    })
                    .collect();
                return Ok(format!("{{\"apps\":[{}]}}\n", rows.join(",")));
            }
            Ok(apps
                .iter()
                .map(|a| {
                    format!(
                        "{} {:<40} {}\n",
                        if a.enabled { "on " } else { "off" },
                        a.name,
                        a.file
                    )
                })
                .collect())
        }
        Cmd::Autostart { enable, file } => set_autostart(sys, home, *enable, file),
        Cmd::Profile(p) => {
            run_ok(sys, "powerprofilesctl", &["set", p])?;
            Ok(format!("done: power profile {p}\n"))
        }
        Cmd::Governor(g) => {
            need_root(sys, "governor")?;
            let avail = parse_choices(
                &read_trim(
                    sys,
                    &format!("{GOV_DIR}/cpu0/cpufreq/scaling_available_governors"),
                )
                .ok_or("this CPU has no frequency scaling")?,
            )
            .0;
            if !avail.contains(g) {
                return Err(format!(
                    "governor {g:?} is not one of: {}",
                    avail.join(", ")
                ));
            }
            let mut n = 0;
            for c in cpus(sys) {
                let f = format!("{GOV_DIR}/{c}/cpufreq/scaling_governor");
                if sys.exists(&f) {
                    sys.write_raw(&f, &format!("{g}\n"))?;
                    n += 1;
                }
            }
            Ok(format!(
                "done: governor {g} on {n} core(s); it resets at reboot\n"
            ))
        }
        Cmd::Swappiness(v) => {
            need_root(sys, "swappiness")?;
            sys.write(
                SYSCTL_CONF,
                &format!("# written by samurai perf swappiness\nvm.swappiness = {v}\n"),
            )?;
            run_ok(sys, "sysctl", &["-w", &format!("vm.swappiness={v}")])?;
            Ok(format!(
                "done: swappiness {v}, kept after reboot ({SYSCTL_CONF})\n"
            ))
        }
        Cmd::Thp(mode) => {
            need_root(sys, "hugepages")?;
            let (all, _) = parse_choices(
                &read_trim(sys, THP).ok_or("this kernel has no transparent hugepages")?,
            );
            if !all.contains(mode) {
                return Err(format!(
                    "hugepages {mode:?} is not one of: {}",
                    all.join(", ")
                ));
            }
            sys.write_raw(THP, &format!("{mode}\n"))?;
            sys.write(
                THP_CONF,
                &format!("# written by samurai perf thp\nw {THP} - - - - {mode}\n"),
            )?;
            Ok(format!(
                "done: hugepages {mode}, kept after reboot ({THP_CONF})\n"
            ))
        }
        Cmd::Scheduler { disk, name } => {
            need_root(sys, "scheduler")?;
            let file = format!("/sys/block/{disk}/queue/scheduler");
            let (all, _) =
                parse_choices(&read_trim(sys, &file).ok_or_else(|| format!("no disk {disk}"))?);
            if !all.contains(name) {
                return Err(format!("{disk} offers: {}", all.join(", ")));
            }
            sys.write_raw(&file, &format!("{name}\n"))?;
            let mut rules = parse_scheduler_rules(&sys.read(IOSCHED_RULES).unwrap_or_default());
            rules.retain(|(d, _)| d != disk);
            rules.push((disk.clone(), name.clone()));
            rules.sort();
            sys.write(IOSCHED_RULES, &render_scheduler_rules(&rules))?;
            Ok(format!(
                "done: {disk} uses {name}, kept after reboot ({IOSCHED_RULES})\n"
            ))
        }
        Cmd::Zram { on, size_mib } => zram(sys, *on, *size_mib),
    }
}

fn zram(sys: &dyn System, on: bool, size_mib: Option<u32>) -> Result<String, String> {
    need_root(sys, "zram")?;
    if let Some(existing) = sys.read(ZRAM_CONF) {
        if !existing.contains(ZRAM_MARK) {
            return Err(format!(
                "{ZRAM_CONF} was written by hand or another tool; edit it yourself (not touching it)"
            ));
        }
    }
    if !on {
        sys.write(
            ZRAM_CONF,
            &format!("{ZRAM_MARK}\n# no [zram0] section: zram is off\n"),
        )?;
        if sys.exists("/dev/zram0") {
            // best effort: the device may be busy; it is gone after the next boot anyway
            let _ = sys.run("swapoff", &["/dev/zram0"]);
        }
        return Ok(
            "done: zram is off from the next boot (and swap on /dev/zram0 is released)\n".into(),
        );
    }
    if !sys.exists("/usr/lib/systemd/system-generators/zram-generator") {
        return Err("zram-generator is not installed (pacman -S zram-generator)".into());
    }
    let size = size_mib.map_or("min(ram / 2, 8192)".to_string(), |m| m.to_string());
    sys.write(
        ZRAM_CONF,
        &format!("{ZRAM_MARK}\n[zram0]\nzram-size = {size}\ncompression-algorithm = zstd\n"),
    )?;
    run_ok(sys, "systemctl", &["daemon-reload"])?;
    // starts the device now; a failure only means it will start at the next boot
    let started = sys
        .run("systemctl", &["start", "systemd-zram-setup@zram0.service"])
        .is_some_and(|o| o.code == 0);
    Ok(format!(
        "done: zram size {size} {}\n",
        if started {
            "active now"
        } else {
            "starts at the next boot"
        }
    ))
}

fn set_autostart(sys: &dyn System, home: &str, enable: bool, file: &str) -> Result<String, String> {
    if !home.starts_with('/') || home.contains("..") || home == "/" {
        return Err("no home directory".into());
    }
    let user = format!("{home}/.config/autostart/{file}");
    let system = format!("/etc/xdg/autostart/{file}");
    let base = sys
        .read(&user)
        .or_else(|| sys.read(&system))
        .ok_or_else(|| format!("{file} is not a login program of this account"))?;
    if enable {
        // only an account copy can switch it off; clearing the switch there is all it takes
        if sys.exists(&user) {
            sys.write(&user, &set_hidden(&base, false))?;
        }
        return Ok(format!("done: {file} starts at login\n"));
    }
    run_ok(sys, "mkdir", &["-p", &format!("{home}/.config/autostart")])?;
    sys.write(&user, &set_hidden(&base, true))?;
    Ok(format!(
        "done: {file} no longer starts at login (this account only)\n"
    ))
}

/// The entry with `Hidden=` set inside `[Desktop Entry]`; other lines untouched.
pub fn set_hidden(text: &str, hidden: bool) -> String {
    let value = if hidden { "true" } else { "false" };
    let mut out = String::new();
    let (mut in_entry, mut done) = (false, false);
    for l in text.lines() {
        let t = l.trim();
        if t.starts_with('[') {
            if in_entry && !done {
                out.push_str(&format!("Hidden={value}\n"));
                done = true;
            }
            in_entry = t == "[Desktop Entry]";
        }
        if in_entry && t.starts_with("Hidden=") {
            if !done {
                out.push_str(&format!("Hidden={value}\n"));
                done = true;
            }
            continue;
        }
        out.push_str(l);
        out.push('\n');
    }
    if in_entry && !done {
        out.push_str(&format!("Hidden={value}\n"));
    }
    out
}

/// Entry point for the `samurai` binary: exit code 0 ok, 1 failed, 2 usage.
pub fn main(args: &[String]) -> i32 {
    use crate::health::system::RealSystem;
    let cmd = match parse_args(args) {
        Ok(c) => c,
        Err(e) => {
            eprintln!("samurai perf: {e}\n");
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
            eprintln!("samurai perf: {e}");
            1
        }
    }
}

#[cfg(test)]
mod tests;
