use super::*;
use crate::health::system::fake::Fake;

const GPU_3090: &str = r#"0000:01:00.0 "VGA compatible controller [0300]" "NVIDIA Corporation [10de]" "GA102 [GeForce RTX 3090] [2204]" -p00 "" """#;
const GPU_1070: &str = r#"0000:02:00.0 "VGA compatible controller [0300]" "NVIDIA Corporation [10de]" "GP104 [GeForce GTX 1070] [1b81]" -p00 "" """#;
const GPU_5080: &str = r#"0000:01:00.0 "VGA compatible controller [0300]" "NVIDIA Corporation [10de]" "GB203 [GeForce RTX 5080] [2c02]" -p00 "" """#;
const GPU_2070: &str = r#"0000:01:00.0 "VGA compatible controller [0300]" "NVIDIA Corporation [10de]" "TU104 [GeForce RTX 2070 SUPER] [1e84]" -p00 "" """#;
const GPU_2070_SECOND: &str = r#"0000:02:00.0 "VGA compatible controller [0300]" "NVIDIA Corporation [10de]" "TU104 [GeForce RTX 2070 SUPER] [1e84]" -p00 "" """#;

const LIMINE_CONF: &str = "timeout: 3\n\n/Samurai OS (linux)\n    protocol: linux\n    path: boot():/vmlinuz-linux\n    cmdline: root=UUID=a rw quiet\n    module_path: boot():/initramfs-linux.img\n";
const LIMINE_CONF_TARGETED: &str = "timeout: 3\n\n/Samurai OS (linux)\n    protocol: linux\n    path: boot():/vmlinuz-linux\n    cmdline: root=UUID=a rw quiet gpu_unlock.targets=0000:01:00.0\n    module_path: boot():/initramfs-linux.img\n";
const LIMINE_CONF_BOTH_TARGETED: &str = "timeout: 3\n\n/Samurai OS (linux)\n    protocol: linux\n    path: boot():/vmlinuz-linux\n    cmdline: root=UUID=a rw quiet gpu_unlock.targets=0000:01:00.0,0000:02:00.0\n    module_path: boot():/initramfs-linux.img\n";

/// A machine with these cards and `pacman -Qq` output, boot menu optionally targeted already.
fn machine(cards: &[&str], installed: &str, targeted: bool) -> Fake {
    Fake::default()
        .cmd("lspci -Dnnmm", 0, &cards.join("\n"))
        .file("/sys/bus/pci/devices/0000:01:00.0/boot_vga", "1\n")
        .file(
            "/sys/bus/pci/devices/0000:01:00.0/uevent",
            "PCI_SLOT_NAME=0000:01:00.0\n",
        )
        .file(
            "/sys/bus/pci/devices/0000:02:00.0/uevent",
            "PCI_SLOT_NAME=0000:02:00.0\n",
        )
        .cmd("pacman -Qq", 0, installed)
        .file(
            boot::LIMINE_CONF,
            if targeted {
                LIMINE_CONF_TARGETED
            } else {
                LIMINE_CONF
            },
        )
        .dir("/boot", &["limine"])
}

#[test]
fn recipe_table_knows_each_family_and_source() {
    assert_eq!(
        recipe("2204").map(|r| (r.family, r.source)),
        Some(("GA102", Source::Upstream))
    );
    assert_eq!(
        recipe("1e84").map(|r| (r.family, r.source)),
        Some(("TU104", Source::Fork))
    );
    assert_eq!(
        recipe("2782").map(|r| (r.family, r.source)),
        Some(("AD104", Source::Upstream))
    );
    assert_eq!(
        recipe("28e0").map(|r| (r.family, r.source)),
        Some(("AD107", Source::Upstream))
    );
    assert!(recipe("1b81").is_none(), "Pascal has no recipe");
    assert!(recipe("2c02").is_none(), "Blackwell has no recipe");
}

#[test]
fn status_reports_a_fully_compatible_machine() {
    let sys = machine(&[GPU_3090], "samurai-gpu-unlock\nnvidia-utils\n", false);
    let st = status(&sys).unwrap();
    assert_eq!(st.cards.len(), 1);
    assert!(st.cards[0].compatible());
    assert_eq!(st.cards[0].source.as_deref(), Some("upstream"));
    assert!(st.any_compatible());
    assert!(st.package_installed);
    assert!(st.nvidia_managed);
    assert!(!st.cards[0].targeted);
}

#[test]
fn status_reports_an_incompatible_only_machine() {
    let sys = machine(&[GPU_1070], "nvidia-580xx-utils\n", false);
    let st = status(&sys).unwrap();
    assert_eq!(st.cards.len(), 1);
    assert!(!st.cards[0].compatible());
    assert!(!st.any_compatible());
}

#[test]
fn status_reports_a_mixed_machine_each_card_on_its_own_merit() {
    let sys = machine(
        &[GPU_3090, GPU_1070],
        "samurai-gpu-unlock\nnvidia-580xx-utils\n",
        false,
    );
    let st = status(&sys).unwrap();
    assert_eq!(st.cards.len(), 2);
    assert!(st.any_compatible());
    let compatible: Vec<_> = st.cards.iter().filter(|c| c.compatible()).collect();
    assert_eq!(compatible.len(), 1);
    assert_eq!(compatible[0].addr, "0000:01:00.0");
}

#[test]
fn status_reports_blackwell_as_unsupported() {
    let sys = machine(&[GPU_5080], "nvidia-utils\n", false);
    let st = status(&sys).unwrap();
    assert!(!st.any_compatible());
}

#[test]
fn status_marks_a_turing_card_as_a_fork_recipe() {
    let sys = machine(&[GPU_2070], "samurai-gpu-unlock\nnvidia-utils\n", false);
    let st = status(&sys).unwrap();
    assert_eq!(st.cards[0].source.as_deref(), Some("fork"));
}

#[test]
fn status_reads_the_current_target_from_the_boot_menu() {
    let sys = machine(&[GPU_3090], "samurai-gpu-unlock\nnvidia-utils\n", true);
    let st = status(&sys).unwrap();
    assert!(st.cards[0].targeted);
    assert_eq!(st.targets(), vec!["0000:01:00.0".to_string()]);
}

#[test]
fn enable_refuses_without_the_package() {
    let sys = machine(&[GPU_3090], "nvidia-utils\n", false);
    let st = status(&sys).unwrap();
    let plan = plan_enable(&st, &[]);
    assert!(plan.refusals.iter().any(|r| r.contains(PACKAGE)));
}

#[test]
fn enable_refuses_an_unmanaged_driver() {
    let sys = machine(&[GPU_3090], "samurai-gpu-unlock\n", false);
    let st = status(&sys).unwrap();
    let plan = plan_enable(&st, &[]);
    assert!(plan
        .refusals
        .iter()
        .any(|r| r.contains("not one samurai manages")));
}

#[test]
fn enable_refuses_when_no_compatible_card_is_present() {
    let sys = machine(
        &[GPU_1070],
        "samurai-gpu-unlock\nnvidia-580xx-utils\n",
        false,
    );
    let st = status(&sys).unwrap();
    let plan = plan_enable(&st, &[]);
    assert!(plan.targets.is_empty());
    assert!(plan.refusals.iter().any(|r| r.contains("no NVIDIA card")));
}

#[test]
fn enable_refuses_an_explicitly_named_unsupported_card_without_touching_others() {
    let sys = machine(
        &[GPU_3090, GPU_1070],
        "samurai-gpu-unlock\nnvidia-utils\n",
        false,
    );
    let st = status(&sys).unwrap();
    let plan = plan_enable(&st, &["0000:02:00.0".to_string()]);
    assert!(plan.refusals.iter().any(|r| r.contains("unsupported")));
    assert!(plan.targets.is_empty());
}

#[test]
fn enable_refuses_when_the_package_is_installed_but_not_yet_built() {
    let sys = machine(&[GPU_3090], "samurai-gpu-unlock\nnvidia-utils\n", false);
    let st = status(&sys).unwrap();
    let plan = plan_enable(&st, &[]);
    assert!(plan
        .refusals
        .iter()
        .any(|r| r.contains("samurai-gpu-unlock-build")));
}

#[test]
fn enable_targets_every_compatible_card_by_default_never_all() {
    let sys = machine(
        &[GPU_3090, GPU_1070],
        "samurai-gpu-unlock\ngpu-unlock-dkms\ngpu-unlock-firmware\nnvidia-utils\n",
        false,
    );
    let st = status(&sys).unwrap();
    let plan = plan_enable(&st, &[]);
    assert!(plan.refusals.is_empty(), "{:?}", plan.refusals);
    assert_eq!(plan.targets, vec!["0000:01:00.0".to_string()]);
    assert!(plan.warnings.iter().any(|w| w.contains("untested")));
}

#[test]
fn enable_explains_secure_boot_without_refusing() {
    let sys = machine(
        &[GPU_3090],
        "samurai-gpu-unlock\ngpu-unlock-dkms\ngpu-unlock-firmware\nnvidia-utils\n",
        false,
    )
    .file("/sys/firmware/efi", "")
    .file(SECUREBOOT_VAR, "\0\0\0\0\u{1}");
    let st = status(&sys).unwrap();
    assert_eq!(st.secure_boot, Some(true));
    let plan = plan_enable(&st, &[]);
    assert!(plan.refusals.is_empty());
    assert!(plan.warnings.iter().any(|w| w.contains("Secure Boot")));
}

#[test]
fn apply_enable_writes_the_exact_target_list_never_all() {
    let sys = machine(
        &[GPU_3090],
        "samurai-gpu-unlock\ngpu-unlock-dkms\ngpu-unlock-firmware\nnvidia-utils\n",
        false,
    );
    apply_enable(&sys, &["0000:01:00.0".to_string()]).unwrap();
    let (_, new) = sys
        .writes()
        .into_iter()
        .find(|(p, _)| p == boot::LIMINE_CONF)
        .unwrap();
    assert!(new.contains("gpu_unlock.targets=0000:01:00.0"), "{new}");
    assert!(!new.contains("targets=all"));
}

#[test]
fn enable_with_an_explicit_card_adds_to_what_is_already_targeted() {
    let sys = machine(
        &[GPU_3090, GPU_2070_SECOND],
        "samurai-gpu-unlock\ngpu-unlock-dkms\ngpu-unlock-firmware\nnvidia-utils\n",
        true,
    );
    let st = status(&sys).unwrap();
    assert_eq!(st.targets(), vec!["0000:01:00.0".to_string()]);
    let plan = plan_enable(&st, &["0000:02:00.0".to_string()]);
    assert!(plan.refusals.is_empty(), "{:?}", plan.refusals);
    let mut got = plan.targets.clone();
    got.sort();
    assert_eq!(
        got,
        vec!["0000:01:00.0".to_string(), "0000:02:00.0".to_string()]
    );
}

#[test]
fn disable_with_an_explicit_card_keeps_the_sibling_targeted() {
    let sys = machine(
        &[GPU_3090, GPU_2070_SECOND],
        "samurai-gpu-unlock\ngpu-unlock-dkms\ngpu-unlock-firmware\nnvidia-utils\n",
        true,
    )
    .file(boot::LIMINE_CONF, LIMINE_CONF_BOTH_TARGETED);
    let st = status(&sys).unwrap();
    let plan = plan_disable(&st, &["0000:02:00.0".to_string()]);
    assert!(plan.refusals.is_empty(), "{:?}", plan.refusals);
    assert_eq!(plan.remaining, vec!["0000:01:00.0".to_string()]);
    apply_disable_plan(&sys, &plan).unwrap();
    let (_, new) = sys
        .writes()
        .into_iter()
        .find(|(p, _)| p == boot::LIMINE_CONF)
        .unwrap();
    assert!(new.contains("gpu_unlock.targets=0000:01:00.0"), "{new}");
    assert!(!new.contains("0000:02:00.0"), "{new}");
}

#[test]
fn disable_with_no_card_refuses_an_address_not_currently_targeted() {
    let sys = machine(
        &[GPU_3090],
        "samurai-gpu-unlock\ngpu-unlock-dkms\ngpu-unlock-firmware\nnvidia-utils\n",
        false,
    );
    let st = status(&sys).unwrap();
    let plan = plan_disable(&st, &["0000:01:00.0".to_string()]);
    assert!(plan
        .refusals
        .iter()
        .any(|r| r.contains("not currently targeted")));
}

#[test]
fn apply_disable_removes_the_parameter_cleanly() {
    let sys = machine(
        &[GPU_3090],
        "samurai-gpu-unlock\ngpu-unlock-dkms\ngpu-unlock-firmware\nnvidia-utils\n",
        true,
    );
    apply_disable(&sys).unwrap();
    let (_, new) = sys
        .writes()
        .into_iter()
        .find(|(p, _)| p == boot::LIMINE_CONF)
        .unwrap();
    assert!(!new.contains("gpu_unlock.targets"), "{new}");
}

#[test]
fn health_skips_when_not_installed() {
    let sys = machine(&[GPU_3090], "nvidia-utils\n", false);
    assert!(matches!(health(&sys), Outcome::Skipped(_)));
}

#[test]
fn health_skips_when_disabled() {
    let sys = machine(
        &[GPU_3090],
        "samurai-gpu-unlock\ngpu-unlock-dkms\ngpu-unlock-firmware\nnvidia-utils\n",
        false,
    );
    assert!(matches!(health(&sys), Outcome::Skipped(_)));
}

#[test]
fn health_skips_when_the_package_is_installed_but_not_yet_built() {
    let sys = machine(&[GPU_3090], "samurai-gpu-unlock\nnvidia-utils\n", true);
    assert!(matches!(health(&sys), Outcome::Skipped(_)));
}

#[test]
fn health_flags_a_target_that_never_loaded() {
    let sys = machine(
        &[GPU_3090],
        "samurai-gpu-unlock\ngpu-unlock-dkms\ngpu-unlock-firmware\nnvidia-utils\n",
        true,
    );
    match health(&sys) {
        Outcome::Issue(i) => assert!(i.summary.contains("module is not loaded")),
        other => panic!("{other:?}"),
    }
}

#[test]
fn health_is_ok_when_the_kernel_log_confirms_every_target() {
    let sys = machine(
        &[GPU_3090],
        "samurai-gpu-unlock\ngpu-unlock-dkms\ngpu-unlock-firmware\nnvidia-utils\n",
        true,
    )
    .file("/sys/module/gpu_unlock", "")
    .cmd(
        "journalctl -k -b --no-pager -g gpu_unlock",
        0,
        "pci 0000:01:00.0: gpu_unlock: unlocked\n",
    );
    assert_eq!(health(&sys), Outcome::Ok);
}

#[test]
fn health_flags_a_target_the_kernel_log_never_confirmed() {
    let sys = machine(
        &[GPU_3090],
        "samurai-gpu-unlock\ngpu-unlock-dkms\ngpu-unlock-firmware\nnvidia-utils\n",
        true,
    )
    .file("/sys/module/gpu_unlock", "")
    .cmd(
        "journalctl -k -b --no-pager -g gpu_unlock",
        0,
        "pci 0000:01:00.0: gpu_unlock: unlock failed (-19)\n",
    );
    match health(&sys) {
        Outcome::Issue(i) => assert!(i.evidence.contains(&"0000:01:00.0".to_string())),
        other => panic!("{other:?}"),
    }
}

#[test]
fn parse_args_status_takes_no_extra_options() {
    assert!(parse_args(&["status".into(), "--card".into(), "x".into()]).is_err());
    let opts = parse_args(&["status".into(), "--json".into()]).unwrap();
    assert_eq!(opts.action, Action::Status);
    assert!(opts.json);
}

#[test]
fn parse_args_enable_collects_repeated_cards() {
    let opts = parse_args(&[
        "enable".into(),
        "--card".into(),
        "0000:01:00.0".into(),
        "--card".into(),
        "0000:02:00.0".into(),
        "--yes".into(),
    ])
    .unwrap();
    assert_eq!(
        opts.action,
        Action::Enable {
            cards: vec!["0000:01:00.0".into(), "0000:02:00.0".into()],
            dry_run: false
        }
    );
    assert!(opts.yes);
}

#[test]
fn parse_args_rejects_a_malformed_pci_address() {
    assert!(parse_args(&["enable".into(), "--card".into(), "nope".into()]).is_err());
}

#[test]
fn hw_parse_args_dispatches_gpu_unlock() {
    let opts = super::super::parse_args(&["gpu-unlock".into(), "status".into()]).unwrap();
    assert!(matches!(opts.cmd, super::super::Cmd::GpuUnlock(_)));
}

#[test]
fn build_installs_the_builder_first_and_never_syncs() {
    let sys = machine(&[GPU_3090], "nvidia-utils\n", false);
    let st = status(&sys).unwrap();
    assert!(build_refusals(&st).is_empty());
    let steps = build_steps(&st);
    assert_eq!(steps[0].0, "pacman");
    assert!(steps[0].1.iter().all(|a| !a.starts_with("-Sy")));
    assert_eq!(steps[1].0, "samurai-gpu-unlock-build");

    let sys = machine(&[GPU_3090], "samurai-gpu-unlock\nnvidia-utils\n", false);
    assert_eq!(build_steps(&status(&sys).unwrap()).len(), 1);
}

#[test]
fn build_refuses_without_a_compatible_card_or_managed_driver() {
    let sys = machine(&[GPU_1070], "nvidia-580xx-utils\n", false);
    assert_eq!(build_refusals(&status(&sys).unwrap()).len(), 1);
    let sys = machine(&[GPU_3090], "", false);
    assert_eq!(build_refusals(&status(&sys).unwrap()).len(), 1);
}

#[test]
fn build_installs_missing_kernel_headers_so_dkms_has_something_to_build() {
    let sys = machine(&[GPU_3090], "samurai-gpu-unlock\nnvidia-utils\n", false)
        .dir("/usr/lib/modules", &["7.3-cachyos", "7.3-zen", "leftover"])
        .file("/usr/lib/modules/7.3-cachyos/pkgbase", "linux-cachyos\n")
        .file("/usr/lib/modules/7.3-zen/pkgbase", "linux-zen\n")
        .path("/usr/lib/modules/7.3-zen/build/Makefile");
    let st = status(&sys).unwrap();
    assert_eq!(st.missing_headers, ["linux-cachyos"]);
    let steps = build_steps(&st);
    assert_eq!(
        steps[0].1,
        [
            "-S",
            "--needed",
            "--noconfirm",
            "--",
            "linux-cachyos-headers",
            "cachyos/pahole"
        ]
    );
    assert_eq!(steps[1].0, "samurai-gpu-unlock-build");
}

#[test]
fn an_unreadable_esp_is_not_reported_as_grub() {
    let sys = Fake::default().cmd("lspci -Dnnmm", 0, GPU_3090).cmd(
        "pacman -Qq",
        0,
        "samurai-gpu-unlock\nnvidia-utils\n",
    );
    let st = status(&sys).unwrap();
    assert!(!st.boot_readable);
    for refusals in [
        plan_enable(&st, &[]).refusals,
        plan_disable(&st, &[]).refusals,
    ] {
        assert!(
            refusals.iter().any(|r| r.contains("run as root")),
            "{refusals:?}"
        );
        assert!(!refusals.iter().any(|r| r.contains("GRUB")), "{refusals:?}");
    }
    assert!(render_status_json(&st).contains("\"boot_readable\":false"));
}

#[test]
fn build_warns_about_the_display_card_and_a_laptop_gpu_before_building() {
    const GPU_LAPTOP: &str = r#"0000:01:00.0 "VGA compatible controller [0300]" "NVIDIA Corporation [10de]" "GA104M [GeForce RTX 3080 Mobile / Max-Q 8GB/16GB] [249c]" -p00 "" """#;
    let sys = machine(&[GPU_LAPTOP], "nvidia-open-dkms\n", false);
    let warnings = build_warnings(&status(&sys).unwrap()).join("\n");
    assert!(warnings.contains("goes blank"), "{warnings}");
    assert!(warnings.contains("laptop GPU"), "{warnings}");
}
