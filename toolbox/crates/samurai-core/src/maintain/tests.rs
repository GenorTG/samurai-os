use super::*;
use crate::health::system::fake::Fake;

fn a(s: &[&str]) -> Vec<String> {
    s.iter().map(|x| x.to_string()).collect()
}

fn root() -> Fake {
    Fake::default().cmd("id -u", 0, "0\n")
}

fn user() -> Fake {
    Fake::default().cmd("id -u", 0, "1000\n")
}

#[test]
fn parses_the_commands() {
    assert_eq!(parse_args(&a(&["trim"])), Ok(Cmd::Trim));
    assert_eq!(
        parse_args(&a(&["status", "--json"])),
        Ok(Cmd::Status { json: true })
    );
    assert_eq!(
        parse_args(&a(&["scrub", "start"])),
        Ok(Cmd::Scrub(Job::Start))
    );
    assert_eq!(
        parse_args(&a(&["balance", "status"])),
        Ok(Cmd::Balance(Job::Status))
    );
    assert_eq!(
        parse_args(&a(&["journal", "200M"])),
        Ok(Cmd::Journal {
            size: "200M".into()
        })
    );
    assert_eq!(parse_args(&a(&[])), Ok(Cmd::Help));
    assert_eq!(parse_args(&a(&["trim", "--help"])), Ok(Cmd::Help));
}

#[test]
fn refuses_what_it_does_not_know() {
    for bad in [
        &["bogus"][..],
        &["scrub"],
        &["scrub", "cancel"],
        &["trim", "--json"],
        &["trim", "--all"],
        &["journal"],
        &["journal", "0M"],
        &["journal", "5M"],
        &["journal", "200"],
        &["journal", "200K"],
        &["journal", "1e3M"],
        &["journal", "99999999G"],
        &["journal", "-1M"],
        &["journal", "1G;reboot"],
    ] {
        assert!(parse_args(&a(bad)).is_err(), "{bad:?}");
    }
}

#[test]
fn journal_sizes() {
    for ok in ["16M", "200M", "1G", "64G", "65536M"] {
        assert!(valid_journal_size(ok), "{ok}");
    }
    for bad in ["", "M", "15M", "65G", "065M", "12m", "1 G"] {
        assert!(!valid_journal_size(bad), "{bad}");
    }
}

#[test]
fn verify_output_is_split_into_problems() {
    let out = "\
warning: coreutils: /usr/bin/ls (Modification time mismatch)
warning: coreutils: /usr/bin/ls (Size mismatch)
backup file: sudo: /etc/sudoers (Modification time mismatch)
error: foo: /usr/share/foo/a.txt (No such file or directory)
coreutils: 300 total files, 1 altered files
warning: gcc-libs: not a path line
";
    let p = parse_verify(out);
    assert_eq!(p.len(), 4);
    assert_eq!(p[0].package, "coreutils");
    assert_eq!(p[0].path, "/usr/bin/ls");
    assert_eq!(p[0].reason, "Modification time mismatch");
    assert!(!p[0].backup);
    assert!(p[2].backup && p[2].path == "/etc/sudoers");
    assert_eq!(p[3].reason, "No such file or directory");
}

#[test]
fn verify_text_and_json() {
    let sys = user().cmd(
        "pacman -Qkk",
        1,
        "warning: a: /usr/bin/a (Size mismatch)\nbackup file: b: /etc/b.conf (Modification time mismatch)\n",
    );
    let text = run(&sys, &Cmd::Verify { json: false }).unwrap();
    assert!(text.contains("a: /usr/bin/a (Size mismatch)"));
    assert!(text.contains("1 package file(s) differ, 1 changed config"));
    assert!(text.contains("not root"));
    let json = run(&sys, &Cmd::Verify { json: true }).unwrap();
    assert!(json.contains("\"root\":false"));
    assert!(json.contains("\"backup\":true"));
}

#[test]
fn scrub_and_balance_states() {
    assert_eq!(parse_scrub_state("Status:           running\n"), "running");
    assert_eq!(
        parse_scrub_state("Status:           finished\n"),
        "finished"
    );
    assert_eq!(parse_scrub_state("Status:           aborted\n"), "aborted");
    assert_eq!(parse_scrub_state("UUID: x\n\tno stats available\n"), "none");
    assert_eq!(parse_scrub_state("garbage"), "unknown");
    assert!(scrub_has_errors("Error summary:    csum=2\n"));
    assert!(!scrub_has_errors("Error summary:    no errors found\n"));
    assert_eq!(parse_balance_state("No balance found on '/'\n"), "none");
    assert_eq!(
        parse_balance_state("Balance on '/' is running\n"),
        "running"
    );
    assert_eq!(parse_balance_state("Balance on '/' is paused\n"), "paused");
}

#[test]
fn journal_usage_is_read() {
    let out = "Archived and active journals take up 1.5G in the file system.\n";
    assert_eq!(parse_journal_usage(out), Some(1610612736));
    assert_eq!(parse_journal_usage("nothing"), None);
}

#[test]
fn changes_need_root() {
    for cmd in [
        Cmd::Trim,
        Cmd::Scrub(Job::Start),
        Cmd::Balance(Job::Start),
        Cmd::Journal {
            size: "200M".into(),
        },
        Cmd::Initramfs,
        Cmd::Bootloader,
        Cmd::Microcode,
    ] {
        let sys = user().lenient();
        let err = run(&sys, &cmd).unwrap_err();
        assert!(err.contains("needs root"), "{cmd:?}: {err}");
        assert!(
            !sys.calls().iter().any(|c| c.starts_with("fstrim")
                || c.starts_with("btrfs")
                || c.starts_with("journalctl")
                || c.starts_with("mkinitcpio")
                || c.starts_with("pacman")
                || c.starts_with("samurai")),
            "{cmd:?} ran something"
        );
    }
}

#[test]
fn root_commands_run_the_fixed_argv() {
    let cases: Vec<(Cmd, &str)> = vec![
        (Cmd::Trim, "fstrim -av"),
        (Cmd::Initramfs, "mkinitcpio -P"),
        (Cmd::Bootloader, "samurai boot sync"),
        (
            Cmd::Journal {
                size: "200M".into(),
            },
            "journalctl --vacuum-size=200M",
        ),
    ];
    for (cmd, line) in cases {
        let sys = root().lenient();
        run(&sys, &cmd).unwrap();
        assert!(sys.calls().contains(&line.to_string()), "{line}");
    }
}

#[test]
fn btrfs_tasks_refuse_other_file_systems() {
    let sys = root().cmd("findmnt -no FSTYPE /", 0, "ext4\n").lenient();
    let err = run(&sys, &Cmd::Scrub(Job::Start)).unwrap_err();
    assert!(err.contains("not btrfs"), "{err}");
    assert!(!sys.calls().iter().any(|c| c.starts_with("btrfs")));
    let sys = root().cmd("findmnt -no FSTYPE /", 0, "btrfs\n").lenient();
    run(&sys, &Cmd::Balance(Job::Start)).unwrap();
    assert!(sys
        .calls()
        .contains(&"btrfs balance start --bg -dusage=10 -musage=5 /".to_string()));
    run(&sys, &Cmd::Scrub(Job::Start)).unwrap();
    assert!(sys.calls().contains(&"btrfs scrub start /".to_string()));
}

#[test]
fn a_failing_tool_is_reported() {
    let sys = root().cmd("fstrim -av", 32, "");
    let err = run(&sys, &Cmd::Trim).unwrap_err();
    assert!(err.contains("exited 32"), "{err}");
    let sys = root();
    assert!(run(&sys, &Cmd::Trim).unwrap_err().contains("not installed"));
}

#[test]
fn status_summarises() {
    let sys = user()
        .cmd("findmnt -no FSTYPE /", 0, "btrfs\n")
        .cmd("systemctl is-enabled fstrim.timer", 0, "enabled\n")
        .cmd("btrfs scrub status /", 0, "Status:           finished\n")
        .cmd("btrfs balance status /", 0, "No balance found on '/'\n")
        .cmd(
            "journalctl --disk-usage",
            0,
            "Archived and active journals take up 512.0M in the file system.\n",
        )
        .cmd("pacman -Qdtq", 0, "old-lib\nother\n")
        .cmd(
            "systemctl --failed --plain --no-legend --no-pager",
            0,
            "foo.service loaded failed failed Foo\n",
        );
    let j = run(&sys, &Cmd::Status { json: true }).unwrap();
    assert!(j.contains("\"btrfs\":true"));
    assert!(j.contains("\"trim_timer\":true"));
    assert!(j.contains("\"scrub\":\"finished\""));
    assert!(j.contains("\"journal_bytes\":536870912"));
    assert!(j.contains("\"orphans\":2"));
    assert!(j.contains("\"failed_units\":1"));
    let t = run(&sys, &Cmd::Status { json: false }).unwrap();
    assert!(t.contains("orphan packages   2"));
}

#[test]
fn orphans_none_and_some() {
    let sys = user().cmd("pacman -Qdtq", 1, "");
    assert_eq!(
        run(&sys, &Cmd::Orphans { json: false }).unwrap(),
        "no orphan packages\n"
    );
    let sys = user().cmd("pacman -Qdtq", 0, "a\nb\n");
    assert_eq!(
        run(&sys, &Cmd::Orphans { json: true }).unwrap(),
        "{\"orphans\":[\"a\",\"b\"]}\n"
    );
}

#[test]
fn microcode_matches_the_cpu_vendor() {
    assert_eq!(
        microcode_package("processor\t: 0\nvendor_id\t: GenuineIntel\n"),
        Some("intel-ucode")
    );
    assert_eq!(
        microcode_package("vendor_id : AuthenticAMD\n"),
        Some("amd-ucode")
    );
    assert_eq!(microcode_package("vendor_id : Other\n"), None);
    assert_eq!(microcode_package(""), None);
    let sys = root()
        .file("/proc/cpuinfo", "vendor_id\t: AuthenticAMD\n")
        .lenient();
    run(&sys, &Cmd::Microcode).unwrap();
    let calls = sys.calls();
    assert!(calls.contains(&"pacman -S --needed --noconfirm amd-ucode".to_string()));
    assert!(calls.contains(&"samurai boot sync".to_string()));
    let unknown = root().lenient();
    assert!(run(&unknown, &Cmd::Microcode)
        .unwrap_err()
        .contains("neither Intel nor AMD"));
    assert!(!unknown.calls().iter().any(|c| c.starts_with("pacman")));
}
