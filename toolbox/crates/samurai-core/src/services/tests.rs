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
fn unit_names() {
    for ok in [
        "sshd.service",
        "fstrim.timer",
        "systemd-networkd-wait-online.service",
        "getty@tty1.service",
        "dbus.socket",
        "dev-sda1.service",
    ] {
        assert!(valid_unit(ok), "{ok}");
    }
    for bad in [
        "",
        ".service",
        "-x.service",
        "x.mount",
        "x",
        "x.service --now",
        "x;y.service",
        "../x.service",
        "x/y.service",
        "x.service\n",
        "$(id).service",
    ] {
        assert!(!valid_unit(bad), "{bad:?}");
    }
}

#[test]
fn protected_units_are_the_session_ones() {
    for u in [
        "dbus.service",
        "systemd-logind.service",
        "sddm.service",
        "user@1000.service",
        "getty@tty1.service",
        "polkit.service",
    ] {
        assert!(protected(u), "{u}");
    }
    for u in [
        "sshd.service",
        "NetworkManager-wait-online.service",
        "cups.service",
    ] {
        assert!(!protected(u), "{u}");
    }
}

#[test]
fn parses_the_commands() {
    assert_eq!(
        parse_args(&a(&[
            "list", "--failed", "--search", "net", "--json", "--user"
        ])),
        Ok(Cmd::List {
            user: true,
            failed: true,
            search: Some("net".into()),
            json: true
        })
    );
    assert_eq!(
        parse_args(&a(&["disable", "cups.service"])),
        Ok(Cmd::Act {
            user: false,
            verb: Verb::Disable,
            unit: "cups.service".into()
        })
    );
    assert_eq!(
        parse_args(&a(&["reset-failed"])),
        Ok(Cmd::ResetFailed {
            user: false,
            unit: None
        })
    );
    assert_eq!(
        parse_args(&a(&["blame", "--top", "5"])),
        Ok(Cmd::Blame {
            user: false,
            top: 5,
            json: false
        })
    );
}

#[test]
fn refuses_bad_requests() {
    for bad in [
        &["start"][..],
        &["start", "--now"],
        &["start", "x.mount"],
        &["start", "a.service", "b.service"],
        &["stop", "-all.service"],
        &["mask", "a.service"],
        &["start", "a.service", "--failed"],
        &["list", "--bogus"],
        &["list", "--search"],
        &["blame", "--top", "0"],
        &["blame", "--top", "x"],
        &["enable", "a.service", "--json"],
    ] {
        assert!(parse_args(&a(bad)).is_err(), "{bad:?}");
    }
}

#[test]
fn merges_units_and_unit_files() {
    let units = "\
  sshd.service loaded active running OpenSSH Daemon
● bad.service loaded failed failed A broken thing
  ghost.service not-found inactive dead ghost.service
  run-u1.service loaded active running transient thing
";
    let files = "\
sshd.service enabled disabled
bad.service disabled disabled
idle.service disabled disabled
getty@.service enabled enabled
fstrim.timer enabled enabled
";
    let u = parse_units(units, files);
    let names: Vec<&str> = u.iter().map(|x| x.name.as_str()).collect();
    assert_eq!(
        names,
        [
            "bad.service",
            "fstrim.timer",
            "idle.service",
            "run-u1.service",
            "sshd.service"
        ]
    );
    let bad = &u[0];
    assert_eq!(
        (bad.active.as_str(), bad.enabled.as_str()),
        ("failed", "disabled")
    );
    assert_eq!(u[2].active, "inactive");
    assert_eq!(u[3].enabled, "transient");
    assert_eq!(u[4].description, "OpenSSH Daemon");
}

#[test]
fn durations() {
    assert_eq!(parse_duration("1.5s"), Some(1.5));
    assert_eq!(parse_duration("1min 2.5s"), Some(62.5));
    assert!((parse_duration("340ms").unwrap() - 0.34).abs() < 1e-9);
    assert_eq!(parse_duration("2h 1min"), Some(7260.0));
    assert_eq!(parse_duration("fast"), None);
    assert_eq!(parse_duration(""), None);
    assert_eq!(parse_duration("3 weeks"), None);
}

#[test]
fn blame_rows() {
    let out = "\
1min 2.500s plymouth-quit-wait.service
     5.100s NetworkManager-wait-online.service
      340ms systemd-journal-flush.service
      12us  weird.mount
not a row
";
    let rows = parse_blame(out);
    assert_eq!(rows.len(), 3);
    assert_eq!(rows[0], (62.5, "plymouth-quit-wait.service".to_string()));
    assert_eq!(rows[1].1, "NetworkManager-wait-online.service");
}

#[test]
fn list_filters_and_json() {
    let sys = user()
        .cmd(
            "systemctl list-units --all --type service,timer,socket --plain --no-legend --no-pager",
            0,
            "a.service loaded active running Alpha\nb.service loaded failed failed Beta thing\n",
        )
        .cmd(
            "systemctl list-unit-files --type service,timer,socket --no-legend --no-pager",
            0,
            "a.service enabled disabled\nb.service disabled disabled\n",
        );
    let j = run(
        &sys,
        &Cmd::List {
            user: false,
            failed: true,
            search: None,
            json: true,
        },
    )
    .unwrap();
    assert!(j.contains("\"unit\":\"b.service\""));
    assert!(!j.contains("a.service"));
    let t = run(
        &sys,
        &Cmd::List {
            user: false,
            failed: false,
            search: Some("ALPHA".into()),
            json: false,
        },
    )
    .unwrap();
    assert!(t.contains("a.service") && !t.contains("b.service"));
    assert!(t.ends_with("1 unit(s)\n"));
}

#[test]
fn system_changes_need_root_user_changes_must_not_be_root() {
    let act = |user| Cmd::Act {
        user,
        verb: Verb::Restart,
        unit: "cups.service".into(),
    };
    let sys = user().lenient();
    assert!(run(&sys, &act(false)).unwrap_err().contains("needs root"));
    assert!(!sys.calls().iter().any(|c| c.starts_with("systemctl")));
    let sys = root().lenient();
    assert!(run(&sys, &act(true)).unwrap_err().contains("without sudo"));
    let sys = user().lenient();
    run(&sys, &act(true)).unwrap();
    assert!(sys
        .calls()
        .contains(&"systemctl --user restart -- cups.service".to_string()));
}

#[test]
fn protected_units_are_refused_but_start_is_fine() {
    for verb in [Verb::Stop, Verb::Restart, Verb::Disable] {
        let sys = root().lenient();
        let err = run(
            &sys,
            &Cmd::Act {
                user: false,
                verb,
                unit: "dbus.service".into(),
            },
        )
        .unwrap_err();
        assert!(err.contains("keeps the session"), "{err}");
        assert!(!sys.calls().iter().any(|c| c.starts_with("systemctl")));
    }
    let sys = root().lenient();
    run(
        &sys,
        &Cmd::Act {
            user: false,
            verb: Verb::Start,
            unit: "dbus.service".into(),
        },
    )
    .unwrap();
}

#[test]
fn argv_is_fixed_and_ends_option_parsing() {
    let cases = [
        (Verb::Start, "systemctl start -- cups.service"),
        (Verb::Stop, "systemctl stop -- cups.service"),
        (Verb::Enable, "systemctl enable --now -- cups.service"),
        (Verb::Disable, "systemctl disable --now -- cups.service"),
    ];
    for (verb, line) in cases {
        let sys = root().lenient();
        run(
            &sys,
            &Cmd::Act {
                user: false,
                verb,
                unit: "cups.service".into(),
            },
        )
        .unwrap();
        assert!(sys.calls().contains(&line.to_string()), "{line}");
    }
    let sys = root().lenient();
    run(
        &sys,
        &Cmd::ResetFailed {
            user: false,
            unit: Some("a.service".into()),
        },
    )
    .unwrap();
    run(
        &sys,
        &Cmd::ResetFailed {
            user: false,
            unit: None,
        },
    )
    .unwrap();
    let calls = sys.calls();
    assert!(calls.contains(&"systemctl reset-failed -- a.service".to_string()));
    assert!(calls.contains(&"systemctl reset-failed".to_string()));
}

#[test]
fn a_failing_systemctl_is_an_error() {
    let sys = root().cmd("systemctl start -- x.service", 5, "");
    let err = run(
        &sys,
        &Cmd::Act {
            user: false,
            verb: Verb::Start,
            unit: "x.service".into(),
        },
    )
    .unwrap_err();
    assert!(err.contains("exited 5"));
}

#[test]
fn blame_json() {
    let sys = user()
        .cmd(
            "systemd-analyze blame --no-pager",
            0,
            "5.0s slow.service\n1.0s dbus.service\n",
        )
        .cmd(
            "systemd-analyze time --no-pager",
            0,
            "Startup finished in 3s (kernel) + 9s (userspace) = 12s\n",
        );
    let j = run(
        &sys,
        &Cmd::Blame {
            user: false,
            top: 1,
            json: true,
        },
    )
    .unwrap();
    assert!(j.contains("\"unit\":\"slow.service\",\"seconds\":5.000,\"protected\":false"));
    assert!(!j.contains("dbus.service"));
    assert!(j.contains("Startup finished in 3s"));
}
