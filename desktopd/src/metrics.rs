// SPDX-FileCopyrightText: 2026 Samurai OS contributors
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
//! System metrics read straight from procfs/sysfs: no child process per sample.
//!
//! The shell samplers this replaces slept 150-200 ms per run to get a CPU delta and forked
//! awk five times. Here the previous /proc/stat reading is kept, so a sample is a handful
//! of small file reads.

use serde::Serialize;
use std::fs;
use std::path::Path;
use std::process::Command;
use std::time::{Duration, Instant};

#[derive(Serialize, Default, Clone, PartialEq)]
pub struct Gpu {
    pub name: String,
    /// "active" | "suspended" (a sleeping dGPU is not woken just to read it) | "none"
    pub state: String,
    pub util: Option<u32>,
    pub temp: Option<u32>,
    pub vram_used: Option<u64>,
    pub vram_total: Option<u64>,
}

#[derive(Serialize, Default, Clone, PartialEq)]
pub struct Metrics {
    pub cpu: u32,
    pub mem_used_mib: u64,
    pub mem_total_mib: u64,
    pub swap_used_mib: u64,
    pub swap_total_mib: u64,
    pub load: [f32; 3],
    pub uptime_min: u64,
    pub cpu_temp: Option<u32>,
    /// mean current core clock in MHz
    pub cpu_freq_mhz: Option<u32>,
    pub battery: Option<u32>,
    pub battery_status: Option<String>,
    pub net_rx: u64,
    pub net_tx: u64,
    /// percent; None when no mixer answered
    pub volume: Option<u32>,
    pub muted: bool,
    pub gpu: Gpu,
}

pub struct Sampler {
    prev_cpu: Option<(u64, u64)>,
    hwmon_cpu: Option<String>,
    gpu: Gpu,
    gpu_at: Option<Instant>,
    vol: (Option<u32>, bool),
    vol_at: Option<Instant>,
    nvml: NvmlHold,
}

fn read(p: impl AsRef<Path>) -> Option<String> {
    fs::read_to_string(p).ok()
}

/// Mean of every core's scaling_cur_freq (kHz) as MHz.
fn cpu_freq_mhz() -> Option<u32> {
    let mut sum = 0u64;
    let mut n = 0u64;
    for e in fs::read_dir("/sys/devices/system/cpu").ok()?.flatten() {
        let name = e.file_name();
        let name = name.to_string_lossy();
        if !name.starts_with("cpu") || !name[3..].chars().all(|c| c.is_ascii_digit()) {
            continue;
        }
        if let Some(k) = read(e.path().join("cpufreq/scaling_cur_freq")).and_then(|s| s.trim().parse::<u64>().ok()) {
            sum += k;
            n += 1;
        }
    }
    (n > 0).then(|| (sum / n / 1000) as u32)
}

fn cpu_times() -> Option<(u64, u64)> {
    let stat = read("/proc/stat")?;
    let line = stat.lines().next()?;
    let v: Vec<u64> = line.split_whitespace().skip(1).filter_map(|x| x.parse().ok()).collect();
    if v.len() < 5 {
        return None;
    }
    // user nice system idle iowait irq softirq steal
    let total: u64 = v.iter().take(8).sum();
    let idle = v[3] + v[4];
    Some((total, idle))
}

fn meminfo() -> (u64, u64, u64, u64) {
    let mut t = 0;
    let mut a = 0;
    let mut st = 0;
    let mut sf = 0;
    if let Some(s) = read("/proc/meminfo") {
        for l in s.lines() {
            let mut it = l.split_whitespace();
            let k = it.next().unwrap_or("");
            let v: u64 = it.next().and_then(|x| x.parse().ok()).unwrap_or(0);
            match k {
                "MemTotal:" => t = v,
                "MemAvailable:" => a = v,
                "SwapTotal:" => st = v,
                "SwapFree:" => sf = v,
                _ => {}
            }
        }
    }
    ((t - a.min(t)) / 1024, t / 1024, (st - sf.min(st)) / 1024, st / 1024)
}

fn find_cpu_hwmon() -> Option<String> {
    let dir = fs::read_dir("/sys/class/hwmon").ok()?;
    for e in dir.flatten() {
        let p = e.path();
        let name = read(p.join("name")).unwrap_or_default();
        if matches!(name.trim(), "coretemp" | "k10temp" | "zenpower") {
            return Some(p.join("temp1_input").to_string_lossy().into_owned());
        }
    }
    None
}

fn battery() -> (Option<u32>, Option<String>) {
    if let Ok(dir) = fs::read_dir("/sys/class/power_supply") {
        let mut names: Vec<_> = dir.flatten().map(|e| e.path()).collect();
        names.sort();
        for p in names {
            if !p.file_name().map(|n| n.to_string_lossy().starts_with("BAT")).unwrap_or(false) {
                continue;
            }
            if let Some(c) = read(p.join("capacity")).and_then(|s| s.trim().parse().ok()) {
                return (Some(c), read(p.join("status")).map(|s| s.trim().to_string()));
            }
        }
    }
    (None, None)
}

fn net() -> (u64, u64) {
    let mut rx = 0;
    let mut tx = 0;
    if let Some(s) = read("/proc/net/dev") {
        for l in s.lines().skip(2) {
            let Some((iface, rest)) = l.split_once(':') else { continue };
            if iface.trim() == "lo" {
                continue;
            }
            let v: Vec<u64> = rest.split_whitespace().filter_map(|x| x.parse().ok()).collect();
            if v.len() >= 9 {
                rx += v[0];
                tx += v[8];
            }
        }
    }
    (rx, tx)
}

/// PCI display controllers: (sysfs path, vendor id).
fn gpus() -> Vec<(std::path::PathBuf, String)> {
    let mut out = Vec::new();
    if let Ok(dir) = fs::read_dir("/sys/bus/pci/devices") {
        for e in dir.flatten() {
            let p = e.path();
            let class = read(p.join("class")).unwrap_or_default();
            if class.trim().starts_with("0x03") {
                out.push((p.clone(), read(p.join("vendor")).unwrap_or_default().trim().to_string()));
            }
        }
    }
    out
}

/// NVML, held while the GPU is busy. nvmlInit forks nvidia-modprobe up to five times, so
/// it is not re-initialised every sample; but an open handle keeps the card from runtime
/// suspend, so after a minute idle it is released and an idle card is looked at every 30 s.
#[derive(Default)]
pub struct NvmlHold {
    nvml: Option<nvml_wrapper::Nvml>,
    idle: u32,
    last_cold: Option<Instant>,
    /// NVML worked once: never fall back to forking nvidia-smi
    ever: bool,
}

impl NvmlHold {
    fn sample(&mut self) -> Option<Gpu> {
        if self.nvml.is_none() {
            if self.last_cold.is_some_and(|t| t.elapsed() < Duration::from_secs(30)) {
                return None;
            }
            self.last_cold = Some(Instant::now());
            self.nvml = nvml_wrapper::Nvml::init().ok();
        }
        let g = nvml_read(self.nvml.as_ref()?);
        self.ever |= g.is_some();
        let busy = g.as_ref().is_some_and(|g| g.util.unwrap_or(0) > 0);
        self.idle = if busy { 0 } else { self.idle + 1 };
        if g.is_none() || self.idle >= 20 {
            self.nvml = None; // nvmlShutdown: the card may sleep again
            self.idle = 0;
        }
        g
    }
}

fn sample_gpu(hold: &mut NvmlHold, last: &Gpu) -> Gpu {
    let list = gpus();
    // A discrete card first: amdgpu or NVIDIA; Intel iGPU exposes no busy counter.
    for (p, vendor) in &list {
        if vendor == "0x1002" {
            if let Some(u) = read(p.join("gpu_busy_percent")).and_then(|s| s.trim().parse().ok()) {
                let temp = fs::read_dir(p.join("hwmon")).ok().and_then(|mut d| d.next()).and_then(|e| {
                    read(e.ok()?.path().join("temp1_input"))?.trim().parse::<u32>().ok()
                });
                let used = read(p.join("mem_info_vram_used")).and_then(|s| s.trim().parse::<u64>().ok());
                let total = read(p.join("mem_info_vram_total")).and_then(|s| s.trim().parse::<u64>().ok());
                return Gpu {
                    name: "AMD GPU".into(),
                    state: "active".into(),
                    util: Some(u),
                    temp: temp.map(|t| t / 1000),
                    vram_used: used.map(|b| b >> 20),
                    vram_total: total.map(|b| b >> 20),
                };
            }
        }
    }
    for (p, vendor) in &list {
        if vendor != "0x10de" {
            continue;
        }
        let rt = read(p.join("power/runtime_status")).unwrap_or_default();
        if rt.trim() == "suspended" {
            // nvidia-smi would power the card up on every poll: on a laptop that is the
            // battery the dashboard exists to show.
            return Gpu { name: "NVIDIA GPU".into(), state: "suspended".into(), ..Default::default() };
        }
        // NVML in-process (libnvidia-ml, loaded at run time): no nvidia-smi and its five
        // nvidia-modprobe children every 3 s. Initialised per sample and shut down again,
        // so an open handle never keeps the card from runtime suspend.
        match hold.sample() {
            Some(g) => return g,
            // released and waiting out the idle interval: keep the last reading
            None if hold.ever => return Gpu { state: "active".into(), name: last.name.clone(), ..last.clone() },
            None => {}
        }
        let out = Command::new("nvidia-smi")
            .args([
                "--query-gpu=name,utilization.gpu,temperature.gpu,memory.used,memory.total",
                "--format=csv,noheader,nounits",
            ])
            .output();
        if let Ok(o) = out {
            let s = String::from_utf8_lossy(&o.stdout);
            let f: Vec<&str> = s.lines().next().unwrap_or("").split(',').map(str::trim).collect();
            if f.len() >= 5 {
                return Gpu {
                    name: f[0].to_string(),
                    state: "active".into(),
                    util: f[1].parse().ok(),
                    temp: f[2].parse().ok(),
                    vram_used: f[3].parse().ok(),
                    vram_total: f[4].parse().ok(),
                };
            }
        }
        return Gpu { name: "NVIDIA GPU".into(), state: "active".into(), ..Default::default() };
    }
    Gpu { state: "none".into(), ..Default::default() }
}

fn nvml_read(nvml: &nvml_wrapper::Nvml) -> Option<Gpu> {
    let d = nvml.device_by_index(0).ok()?;
    let mem = d.memory_info().ok();
    Some(Gpu {
        name: d.name().unwrap_or_else(|_| "NVIDIA GPU".into()),
        state: "active".into(),
        util: d.utilization_rates().ok().map(|u| u.gpu),
        temp: d.temperature(nvml_wrapper::enum_wrappers::device::TemperatureSensor::Gpu).ok(),
        vram_used: mem.as_ref().map(|m| m.used >> 20),
        vram_total: mem.as_ref().map(|m| m.total >> 20),
    })
}

fn sample_volume() -> (Option<u32>, bool) {
    let Ok(o) = Command::new("wpctl").args(["get-volume", "@DEFAULT_AUDIO_SINK@"]).output() else {
        return (None, false);
    };
    let s = String::from_utf8_lossy(&o.stdout);
    let v = s.split_whitespace().nth(1).and_then(|x| x.parse::<f32>().ok());
    (v.map(|x| (x * 100.0).round() as u32), s.contains("MUTED"))
}

impl Sampler {
    pub fn new() -> Self {
        Sampler { prev_cpu: cpu_times(), hwmon_cpu: find_cpu_hwmon(), gpu: Gpu::default(), gpu_at: None, vol: (None, false), vol_at: None, nvml: NvmlHold::default() }
    }

    pub fn sample(&mut self) -> Metrics {
        let now = cpu_times();
        let cpu = match (self.prev_cpu, now) {
            (Some((t1, i1)), Some((t2, i2))) if t2 > t1 => {
                let dt = t2 - t1;
                let di = (i2 - i1).min(dt);
                (100 * (dt - di) / dt) as u32
            }
            _ => 0,
        };
        self.prev_cpu = now;
        let (mu, mt, su, st) = meminfo();
        let load = read("/proc/loadavg")
            .map(|s| {
                let v: Vec<f32> = s.split_whitespace().take(3).filter_map(|x| x.parse().ok()).collect();
                [v.first().copied().unwrap_or(0.0), v.get(1).copied().unwrap_or(0.0), v.get(2).copied().unwrap_or(0.0)]
            })
            .unwrap_or_default();
        let uptime_min = read("/proc/uptime")
            .and_then(|s| s.split_whitespace().next()?.parse::<f64>().ok())
            .map(|x| (x / 60.0) as u64)
            .unwrap_or(0);
        let cpu_temp = self.hwmon_cpu.as_ref().and_then(read).and_then(|s| s.trim().parse::<u32>().ok()).map(|t| t / 1000);
        let (battery, battery_status) = battery();
        let (net_rx, net_tx) = net();
        if self.gpu_at.map(|t| t.elapsed() >= Duration::from_secs(3)).unwrap_or(true) {
            self.gpu = sample_gpu(&mut self.nvml, &self.gpu);
            self.gpu_at = Some(Instant::now());
        }
        if self.vol_at.map(|t| t.elapsed() >= Duration::from_secs(2)).unwrap_or(true) {
            self.vol = sample_volume();
            self.vol_at = Some(Instant::now());
        }
        Metrics {
            cpu,
            mem_used_mib: mu,
            mem_total_mib: mt,
            swap_used_mib: su,
            swap_total_mib: st,
            load,
            uptime_min,
            cpu_temp,
            cpu_freq_mhz: cpu_freq_mhz(),
            battery,
            battery_status,
            net_rx,
            net_tx,
            volume: self.vol.0,
            muted: self.vol.1,
            gpu: self.gpu.clone(),
        }
    }
}
