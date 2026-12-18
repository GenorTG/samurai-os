use super::*;
use crate::health::system::fake::Fake;

fn a(s: &[&str]) -> Vec<String> {
    s.iter().map(|x| x.to_string()).collect()
}

fn root() -> Fake {
    Fake::default().cmd("id -u", 0, "0\n").lenient()
}

fn user() -> Fake {
    Fake::default().cmd("id -u", 0, "1000\n").lenient()
}

const HOME: &str = "/home/u";

#[test]
fn parses_the_commands() {
    assert_eq!(
        parse_args(&a(&["governor", "powersave"])),
        Ok(Cmd::Governor("powersave".into()))
    );
    assert_eq!(
        parse_args(&a(&["swappiness", "10"])),
        Ok(Cmd::Swappiness(10))
    );
    assert_eq!(
        parse_args(&a(&["zram", "on", "--size", "4096"])),
        Ok(Cmd::Zram {
            on: true,
            size_mib: Some(4096)
        })
    );
    assert_eq!(
        parse_args(&a(&["zram", "off"])),
        Ok(Cmd::Zram {
            on: false,
            size_mib: None
        })
    );
    assert_eq!(
        parse_args(&a(&["scheduler", "nvme0n1", "none"])),
        Ok(Cmd::Scheduler {
            disk: "nvme0n1".into(),
            name: "none".into()
        })
    );
    assert_eq!(
        parse_args(&a(&["thp", "madvise"])),
        Ok(Cmd::Thp("madvise".into()))
    );
    assert_eq!(
        parse_args(&a(&["autostart", "disable", "foo.desktop"])),
        Ok(Cmd::Autostart {
            enable: false,
            file: "foo.desktop".into()
        })
    );
    assert_eq!(
        parse_args(&a(&["gpu", "--json"])),
        Ok(Cmd::Gpu { json: true })
    );
    assert_eq!(parse_args(&a(&[])), Ok(Cmd::Help));
}

#[test]
fn refuses_what_is_not_a_known_value() {
    for bad in [
        &["governor"][..],
        &["governor", "-x"],
        &["governor", "a b"],
        &["governor", "../x"],
        &["profile", "turbo"],
        &["swappiness", "201"],
        &["swappiness", "-1"],
        &["swappiness", "ten"],
        &["zram", "on", "--size", "10"],
        &["zram", "on", "--size", "999999"],
        &["zram", "maybe"],
        &["scheduler", "sda1", "bfq"],
        &["scheduler", "../sda", "bfq"],
        &["scheduler", "sda", "../bfq"],
        &["scheduler", "sda"],
        &["thp", "sometimes"],
        &["autostart", "disable", "../x.desktop"],
        &["autostart", "disable", "x"],
        &["autostart", "disable", "-x.desktop"],
        &["governor", "powersave", "--json"],
        &["swappiness", "10", "--size", "512"],
    ] {
        assert!(parse_args(&a(bad)).is_err(), "{bad:?}");
    }
}

#[test]
fn disk_and_desktop_names() {
    for ok in [
        "sda", "sdab", "vdb", "nvme0n1", "nvme12n3", "mmcblk0", "xvda",
    ] {
        assert!(valid_disk(ok), "{ok}");
    }
    for bad in [
        "",
        "sda1",
        "nvme0n1p1",
        "nvme0",
        "mmcblk0p1",
        "loop0",
        "dm-0",
        "sd",
        "../sda",
        "sda;x",
    ] {
        assert!(!valid_disk(bad), "{bad}");
    }
    assert!(valid_desktop_file("org.kde.kdeconnect.daemon.desktop"));
    assert!(!valid_desktop_file(".desktop"));
    assert!(!valid_desktop_file("a/b.desktop"));
}

#[test]
fn choices_are_read() {
    let (all, active) = parse_choices("mq-deadline kyber [bfq] none\n");
    assert_eq!(all, ["mq-deadline", "kyber", "bfq", "none"]);
    assert_eq!(active.as_deref(), Some("bfq"));
    assert_eq!(parse_choices("").0.len(), 0);
}

#[test]
fn governor_is_written_to_every_core_but_only_known_values() {
    let sys = root()
        .file(
            "/sys/devices/system/cpu/cpu0/cpufreq/scaling_available_governors",
            "performance powersave\n",
        )
        .dir(
            "/sys/devices/system/cpu",
            &["cpu0", "cpu1", "cpufreq", "cpuidle", "cpu"],
        )
        .path("/sys/devices/system/cpu/cpu0/cpufreq/scaling_governor")
        .path("/sys/devices/system/cpu/cpu1/cpufreq/scaling_governor");
    let out = run(&sys, &Cmd::Governor("powersave".into()), HOME).unwrap();
    assert!(out.contains("2 core(s)"));
    let w = sys.writes();
    assert_eq!(w.len(), 2);
    assert!(w.iter().all(|(_, c)| c == "powersave\n"));
    let err = run(&sys, &Cmd::Governor("turbo".into()), HOME).unwrap_err();
    assert!(err.contains("performance, powersave"));
    assert_eq!(sys.writes().len(), 2);
}

#[test]
fn settings_need_root() {
    for cmd in [
        Cmd::Governor("performance".into()),
        Cmd::Swappiness(10),
        Cmd::Thp("never".into()),
        Cmd::Scheduler {
            disk: "sda".into(),
            name: "bfq".into(),
        },
        Cmd::Zram {
            on: true,
            size_mib: None,
        },
    ] {
        let sys = user();
        let err = run(&sys, &cmd, HOME).unwrap_err();
        assert!(err.contains("needs root"), "{cmd:?}: {err}");
        assert!(sys.writes().is_empty(), "{cmd:?} wrote");
    }
}

#[test]
fn swappiness_is_applied_and_kept() {
    let sys = root();
    run(&sys, &Cmd::Swappiness(10), HOME).unwrap();
    assert!(sys
        .calls()
        .contains(&"sysctl -w vm.swappiness=10".to_string()));
    let w = sys.writes();
    assert_eq!(w[0].0, SYSCTL_CONF);
    assert!(w[0].1.contains("vm.swappiness = 10"));
}

#[test]
fn thp_only_accepts_the_kernels_choices_and_persists() {
    let sys = root().file(THP, "always [madvise] never\n");
    run(&sys, &Cmd::Thp("never".into()), HOME).unwrap();
    let w = sys.writes();
    assert_eq!(w[0], (THP.to_string(), "never\n".to_string()));
    assert!(w[1].1.contains(&format!("w {THP} - - - - never")));
    let sys = root().file(THP, "[always] never\n");
    assert!(run(&sys, &Cmd::Thp("madvise".into()), HOME).is_err());
    assert!(sys.writes().is_empty());
}

#[test]
fn io_scheduler_keeps_one_rule_per_disk() {
    let existing =
        render_scheduler_rules(&[("sda".into(), "bfq".into()), ("sdb".into(), "none".into())]);
    let sys = root()
        .file("/sys/block/sda/queue/scheduler", "mq-deadline [bfq] none\n")
        .file(IOSCHED_RULES, &existing);
    run(
        &sys,
        &Cmd::Scheduler {
            disk: "sda".into(),
            name: "none".into(),
        },
        HOME,
    )
    .unwrap();
    let w = sys.writes();
    assert_eq!(
        w[0],
        (
            "/sys/block/sda/queue/scheduler".to_string(),
            "none\n".to_string()
        )
    );
    let rules = parse_scheduler_rules(&w[1].1);
    assert_eq!(
        rules,
        [
            ("sda".to_string(), "none".to_string()),
            ("sdb".to_string(), "none".to_string())
        ]
    );
    let err = run(
        &sys,
        &Cmd::Scheduler {
            disk: "sda".into(),
            name: "cfq".into(),
        },
        HOME,
    )
    .unwrap_err();
    assert!(err.contains("offers"));
    let err = run(
        &sys,
        &Cmd::Scheduler {
            disk: "sdz".into(),
            name: "none".into(),
        },
        HOME,
    )
    .unwrap_err();
    assert!(err.contains("no disk"));
}

#[test]
fn scheduler_rules_roundtrip_and_ignore_junk() {
    let text = "# c\nKERNEL==\"../x\", ATTR{queue/scheduler}=\"bfq\"\nKERNEL==\"sda\", ATTR{queue/scheduler}=\"b fq\"\n";
    assert!(parse_scheduler_rules(text).is_empty());
}

#[test]
fn zram_on_writes_a_marked_file_and_refuses_a_foreign_one() {
    let sys = root().path("/usr/lib/systemd/system-generators/zram-generator");
    let out = run(
        &sys,
        &Cmd::Zram {
            on: true,
            size_mib: Some(4096),
        },
        HOME,
    )
    .unwrap();
    assert!(out.contains("4096"));
    let w = sys.writes();
    assert_eq!(w[0].0, ZRAM_CONF);
    assert!(w[0].1.starts_with(ZRAM_MARK) && w[0].1.contains("zram-size = 4096"));
    assert!(sys.calls().contains(&"systemctl daemon-reload".to_string()));

    let foreign = root()
        .path("/usr/lib/systemd/system-generators/zram-generator")
        .file(ZRAM_CONF, "[zram0]\nzram-size = ram\n");
    let err = run(
        &foreign,
        &Cmd::Zram {
            on: true,
            size_mib: None,
        },
        HOME,
    )
    .unwrap_err();
    assert!(err.contains("by hand"));
    assert!(foreign.writes().is_empty());

    let missing = root();
    assert!(run(
        &missing,
        &Cmd::Zram {
            on: true,
            size_mib: None
        },
        HOME
    )
    .unwrap_err()
    .contains("not installed"));
}

#[test]
fn zram_off_writes_an_empty_config_and_releases_swap() {
    let sys = root()
        .path("/dev/zram0")
        .file(ZRAM_CONF, &format!("{ZRAM_MARK}\n[zram0]\n"));
    run(
        &sys,
        &Cmd::Zram {
            on: false,
            size_mib: None,
        },
        HOME,
    )
    .unwrap();
    assert!(!sys.writes()[0].1.contains("[zram0]\n"));
    assert!(sys.calls().contains(&"swapoff /dev/zram0".to_string()));
}

#[test]
fn startup_apps_merge_system_and_account_entries() {
    let sys = Fake::default()
        .dir(
            "/etc/xdg/autostart",
            &["a.desktop", "b.desktop", "notes.txt"],
        )
        .file(
            "/etc/xdg/autostart/a.desktop",
            "[Desktop Entry]\nName=Alpha\nExec=a\n",
        )
        .file(
            "/etc/xdg/autostart/b.desktop",
            "[Desktop Entry]\nName=Beta\nExec=b\n",
        )
        .dir("/home/u/.config/autostart", &["b.desktop", "c.desktop"])
        .file(
            "/home/u/.config/autostart/b.desktop",
            "[Desktop Entry]\nName=Beta\nHidden=true\n",
        )
        .file(
            "/home/u/.config/autostart/c.desktop",
            "[Desktop Entry]\nName=Cee\nX-GNOME-Autostart-enabled=false\n",
        );
    let apps = startup_apps(&sys, HOME);
    let row = |f: &str| apps.iter().find(|x| x.file == f).unwrap();
    assert_eq!(apps.len(), 3);
    assert!(row("a.desktop").enabled && row("a.desktop").system);
    assert!(!row("b.desktop").enabled && row("b.desktop").system);
    assert!(!row("c.desktop").enabled && !row("c.desktop").system);
    assert_eq!(apps[0].name, "Alpha");
}

#[test]
fn disabling_a_system_entry_writes_a_hidden_copy_for_the_account() {
    let sys = user()
        .file(
            "/etc/xdg/autostart/a.desktop",
            "[Desktop Entry]\nName=Alpha\nExec=a\n[Desktop Action x]\nName=X\n",
        )
        .path("/etc/xdg/autostart/a.desktop");
    run(
        &sys,
        &Cmd::Autostart {
            enable: false,
            file: "a.desktop".into(),
        },
        HOME,
    )
    .unwrap();
    let w = sys.writes();
    assert_eq!(w[0].0, "/home/u/.config/autostart/a.desktop");
    assert_eq!(
        w[0].1,
        "[Desktop Entry]\nName=Alpha\nExec=a\nHidden=true\n[Desktop Action x]\nName=X\n"
    );
    assert!(sys
        .calls()
        .contains(&"mkdir -p /home/u/.config/autostart".to_string()));
    let err = run(
        &sys,
        &Cmd::Autostart {
            enable: false,
            file: "nope.desktop".into(),
        },
        HOME,
    )
    .unwrap_err();
    assert!(err.contains("not a login program"));
}

#[test]
fn enabling_clears_the_switch_only_where_the_account_has_a_copy() {
    let sys = user()
        .file(
            "/home/u/.config/autostart/a.desktop",
            "[Desktop Entry]\nName=A\nHidden=true\nExec=a\n",
        )
        .path("/home/u/.config/autostart/a.desktop");
    run(
        &sys,
        &Cmd::Autostart {
            enable: true,
            file: "a.desktop".into(),
        },
        HOME,
    )
    .unwrap();
    assert_eq!(
        sys.writes()[0].1,
        "[Desktop Entry]\nName=A\nHidden=false\nExec=a\n"
    );
    assert_eq!(
        set_hidden("[Desktop Entry]\nName=A\n", true),
        "[Desktop Entry]\nName=A\nHidden=true\n"
    );
}

#[test]
fn profile_runs_the_fixed_command() {
    let sys = user();
    run(&sys, &Cmd::Profile("performance".into()), HOME).unwrap();
    assert!(sys
        .calls()
        .contains(&"powerprofilesctl set performance".to_string()));
}

#[test]
fn gpu_status_from_sysfs_and_nvidia_smi() {
    let sys = Fake::default()
        .dir("/sys/class/drm", &["card0", "card1", "card0-HDMI-A-1", "renderD128"])
        .file("/sys/class/drm/card0/device/vendor", "0x1002\n")
        .file("/sys/class/drm/card0/device/uevent", "DRIVER=amdgpu\nPCI_ID=1002:73BF\n")
        .file("/sys/class/drm/card0/device/gpu_busy_percent", "37\n")
        .file("/sys/class/drm/card0/device/mem_info_vram_used", "2147483648\n")
        .file("/sys/class/drm/card0/device/mem_info_vram_total", "8589934592\n")
        .dir("/sys/class/drm/card0/device/hwmon", &["hwmon3"])
        .file("/sys/class/drm/card0/device/hwmon/hwmon3/temp1_input", "61000\n")
        .file("/sys/class/drm/card1/device/vendor", "0x10de\n")
        .file("/sys/class/drm/card1/device/uevent", "DRIVER=nvidia\n")
        .cmd(
            "nvidia-smi --query-gpu=utilization.gpu,memory.used,memory.total,temperature.gpu --format=csv,noheader,nounits",
            0,
            "12, 1024, 8192, 45\n",
        );
    let g = gpus(&sys);
    assert_eq!(g.len(), 2);
    assert_eq!((g[0].vendor, g[0].driver.as_str()), ("amd", "amdgpu"));
    assert_eq!(
        (g[0].busy_percent, g[0].vram_used_mib, g[0].vram_total_mib),
        (Some(37), Some(2048), Some(8192))
    );
    assert_eq!(g[0].temp_c, Some(61.0));
    assert_eq!(
        (g[1].vendor, g[1].busy_percent, g[1].temp_c),
        ("nvidia", Some(12), Some(45.0))
    );
    let j = run(&sys, &Cmd::Gpu { json: true }, HOME).unwrap();
    assert!(j.contains("\"vendor\":\"nvidia\"") && j.contains("\"vram_total_mib\":8192"));
}

#[test]
fn status_reports_every_knob() {
    let sys = user()
        .file("/sys/devices/system/cpu/cpu0/cpufreq/scaling_available_governors", "performance powersave\n")
        .file("/sys/devices/system/cpu/cpu0/cpufreq/scaling_governor", "powersave\n")
        .file("/proc/sys/vm/swappiness", "60\n")
        .file(THP, "always [madvise] never\n")
        .path("/sys/block/zram0")
        .file("/sys/block/zram0/disksize", "4294967296\n")
        .dir("/sys/block", &["sda", "loop0"])
        .file("/sys/block/sda/queue/scheduler", "[mq-deadline] none\n")
        .file("/sys/block/sda/queue/rotational", "0\n")
        .cmd("powerprofilesctl get", 0, "balanced\n")
        .cmd(
            "powerprofilesctl list",
            0,
            "  performance:\n    Driver: x\n\n* balanced:\n    Driver: y\n\n  power-saver:\n    Driver: z\n",
        );
    let j = run(&sys, &Cmd::Status { json: true }, HOME).unwrap();
    assert!(j.contains("\"governor\":\"powersave\""));
    assert!(j.contains("\"profiles\":[\"performance\",\"balanced\",\"power-saver\"]"));
    assert!(j.contains("\"zram\":{\"active\":true,\"size_mib\":4096,\"managed\":false}"));
    assert!(j.contains("\"swappiness\":60"));
    assert!(j.contains("\"thp\":\"madvise\""));
    assert!(j.contains("\"name\":\"sda\",\"rotational\":false,\"scheduler\":\"mq-deadline\""));
    let t = run(&sys, &Cmd::Status { json: false }, HOME).unwrap();
    assert!(t.contains("zram             on, 4096 MiB"));
}
