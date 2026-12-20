use super::*;
use crate::health::system::fake::Fake;

const STATUS: &str = include_str!("../../../../../tests/unit/tailscale/status.json");
const SERVE: &str = include_str!("../../../../../tests/unit/tailscale/serve.json");
const SS: &str = include_str!("../../../../../tests/unit/tailscale/ss.txt");

fn args(line: &str) -> Vec<String> {
    line.split_whitespace().map(str::to_string).collect()
}

fn base(serve: &[&str]) -> Fake {
    let mut f = Fake::default()
        .path("/usr/bin/tailscale")
        .cmd("tailscale status --json", 0, STATUS)
        .cmd("id -un", 0, "genor\n")
        .cmd("tailscale debug prefs", 0, r#"{"OperatorUser":"genor"}"#)
        .cmd("ss -H -tlnp", 0, SS);
    for s in serve {
        f = f.cmd("tailscale serve status --json", 0, s);
    }
    f
}

#[test]
fn arguments_are_strict() {
    assert_eq!(
        parse_args(&args("serve add --https 8443 --to 3000")),
        Ok(Cmd::ServeAdd {
            port: 8443,
            to: 3000,
            dry_run: false
        })
    );
    assert_eq!(
        parse_args(&args("serve remove --tls-tcp 5 ")),
        Ok(Cmd::ServeRemove {
            kind: Kind::TlsTcp,
            port: 5,
            path: "/".into()
        })
    );
    for bad in [
        "serve reset",
        "funnel",
        "serve add --https 443",
        "serve add --https 0 --to 1",
        "serve add --https 70000 --to 1",
        "serve add --https +1 --to 1",
        "serve add --https 443 --to 1 --funnel",
        "serve remove --https 1 --http 2",
        "serve remove --https 1 --path x",
        "serve remove",
    ] {
        assert!(parse_args(&args(bad)).is_err(), "{bad}");
    }
}

#[test]
fn status_lists_devices_online_first_without_mullvad() {
    let s = parse_status(STATUS).unwrap();
    assert_eq!(s.state, "Running");
    assert_eq!(s.this.name, "genorbox1");
    let names: Vec<&str> = s.devices.iter().map(|d| d.name.as_str()).collect();
    assert_eq!(names, ["pi5", "stealth-dragon", "phone"]);
    assert_eq!(s.devices[0].last_seen, "");
    assert!(s.devices[2].last_seen.starts_with("2026-12-18"));
    let json = run(&base(&[SERVE]), &Cmd::Status { json: true }, None).unwrap();
    assert!(parse(&json).is_some(), "{json}");
    assert!(json.contains("\"can_serve\":true"));
}

#[test]
fn missing_tailscale_and_dead_daemon() {
    let none = Fake::default();
    assert_eq!(
        run(&none, &Cmd::Status { json: true }, None).unwrap(),
        "{\"installed\":false}\n"
    );
    assert!(run(&none, &Cmd::ServeList { json: true }, None).is_err());
    assert!(run(&none, &Cmd::Installed, None).is_err());
    let dead = Fake::default()
        .path("/usr/bin/tailscale")
        .cmd("tailscale status --json", 1, "")
        .lenient();
    assert!(run(&dead, &Cmd::Status { json: true }, None)
        .unwrap()
        .contains("\"state\":\"Unavailable\""));
}

#[test]
fn serve_entries_funnel_and_foreground() {
    let (entries, funnel) = parse_serve(SERVE).unwrap();
    assert!(funnel);
    let rows: Vec<(u16, &str, &str, bool, &str)> = entries
        .iter()
        .map(|e| {
            (
                e.port,
                e.kind.name(),
                e.path.as_str(),
                e.funnel,
                e.owner.as_str(),
            )
        })
        .collect();
    assert_eq!(
        rows,
        [
            (443, "https", "/", false, "node"),
            (443, "https", "/grafana", false, "node"),
            (2222, "tcp", "", false, "node"),
            (8443, "https", "/", true, "node"),
            (10000, "https", "/", false, "foreground"),
        ]
    );
    assert_eq!(
        url(&entries[1]),
        "https://genorbox1.tail1234.ts.net/grafana"
    );
    assert_eq!(parse_serve("{}"), Some((Vec::new(), false)));
    assert_eq!(parse_serve("not json"), None);
}

#[test]
fn listening_separates_tailnet_from_local_and_finds_conflicts() {
    let ips = parse_status(STATUS).unwrap().this.ips;
    let fake = base(&[SERVE]);
    let rows = reachable(&fake, &ips, &[443]).unwrap();
    let find = |port: u16| rows.iter().find(|r| r.port == port);
    assert!(find(22).unwrap().blocks_serve);
    assert!(!find(3000).unwrap().tailnet);
    // the LAN-only socket is not Tailscale's business
    assert!(find(631).is_none());
    // tailscaled's own serve socket, name hidden without root
    assert!(!find(443).unwrap().blocks_serve);
    assert!(conflict_text(9000, &rows)
        .unwrap()
        .contains("127.0.0.1 only"));
    assert_eq!(conflicts(&rows).len(), 2);
    assert!(conflict_text(3000, &rows).is_none());
}

const ONE: &str = r#"{"TCP":{"443":{"HTTPS":true}},"Web":{"genorbox1.tail1234.ts.net:443":{"Handlers":{"/":{"Proxy":"http://127.0.0.1:3000"}}}}}"#;
const TWO: &str = r#"{"TCP":{"443":{"HTTPS":true},"9443":{"HTTPS":true}},"Web":{"genorbox1.tail1234.ts.net:443":{"Handlers":{"/":{"Proxy":"http://127.0.0.1:3000"}}},"genorbox1.tail1234.ts.net:9443":{"Handlers":{"/":{"Proxy":"http://127.0.0.1:8188"}}}}}"#;

#[test]
fn add_and_remove_touch_one_entry_and_never_reset() {
    let add_line =
        "timeout --foreground 40 tailscale serve --bg --yes --https=9443 http://127.0.0.1:8188";
    let f = base(&[ONE, TWO]).cmd(add_line, 0, "");
    let cmd = parse_args(&args("serve add --https 9443 --to 8188")).unwrap();
    assert!(run(&f, &cmd, None).unwrap().contains(":9443"));

    let off_line = "timeout --foreground 40 tailscale serve --yes --https=9443 --set-path=/ off";
    let f = base(&[TWO, ONE]).cmd(off_line, 0, "");
    let cmd = parse_args(&args("serve remove --https 9443")).unwrap();
    run(&f, &cmd, None).unwrap();
    assert!(f
        .calls()
        .iter()
        .all(|c| !c.contains("reset") && !c.contains("funnel")));

    // something else vanished: say so
    let f = base(&[TWO, "{}"]).cmd(off_line, 0, "");
    assert!(run(&f, &cmd, None).is_err());
}

#[test]
fn add_refuses_to_replace_and_needs_https_and_rights() {
    let cmd = parse_args(&args("serve add --https 443 --to 8188")).unwrap();
    let f = base(&[ONE]);
    assert!(run(&f, &cmd, None).unwrap_err().contains("already used"));
    let same = parse_args(&args("serve add --https 443 --to 3000")).unwrap();
    assert!(run(&base(&[ONE]), &same, None)
        .unwrap()
        .contains("nothing to change"));

    let no_certs = STATUS.replace("\"genorbox1.tail1234.ts.net\"]", "]");
    let f = Fake::default()
        .path("/usr/bin/tailscale")
        .cmd("tailscale status --json", 0, &no_certs);
    assert!(run(&f, &cmd, None)
        .unwrap_err()
        .contains("HTTPS certificates"));

    let f = Fake::default()
        .path("/usr/bin/tailscale")
        .cmd("tailscale status --json", 0, STATUS)
        .cmd("tailscale serve status --json", 0, "{}")
        .cmd("id -un", 0, "genor\n")
        .cmd("tailscale debug prefs", 0, r#"{"OperatorUser":""}"#)
        .cmd("ss -H -tlnp", 0, SS);
    assert!(run(&f, &cmd, None).unwrap_err().contains("operator set"));
    assert!(f.calls().iter().all(|c| !c.starts_with("timeout")));
}

#[test]
fn operator_is_the_asking_account_only() {
    let passwd = "root:x:0:0::/root:/bin/sh\ngenor:x:1000:1000::/home/genor:/bin/fish\n";
    let f = Fake::default()
        .path("/usr/bin/tailscale")
        .cmd("id -un", 0, "root\n")
        .file("/etc/passwd", passwd)
        .cmd("tailscale set --operator=genor", 0, "");
    assert!(run(&f, &Cmd::OperatorSet, Some(1000)).is_ok());
    assert!(run(&f, &Cmd::OperatorSet, Some(0)).is_err());
    assert!(run(&f, &Cmd::OperatorSet, None).is_err());
    assert_eq!(name_of("-x:x:5:5::/:/bin/sh\n", 5), None);
}

/// An app on the Tailscale address and loopback at 8169, served on 8169: allowed, with a warning.
#[test]
fn serving_the_port_an_app_already_uses_is_allowed_with_a_warning() {
    let ss = "LISTEN 0 1 100.100.1.1:8169 0.0.0.0:* users:((\"app\",pid=1,fd=3))\n\
              LISTEN 0 1 127.0.0.1:8169 0.0.0.0:* users:((\"app\",pid=1,fd=4))\n";
    let f = Fake::default()
        .path("/usr/bin/tailscale")
        .cmd("tailscale status --json", 0, STATUS)
        .cmd("tailscale serve status --json", 0, "{}")
        .cmd("ss -H -tlnp", 0, ss);
    let cmd = parse_args(&args("serve add --https 8169 --to 8169 --dry-run")).unwrap();
    let out = run(&f, &cmd, None).unwrap();
    assert!(
        out.contains("warning: app already listens on 100.100.1.1:8169"),
        "{out}"
    );
    assert!(out.contains("--https=8169 http://127.0.0.1:8169"));
    let json = run(&f, &Cmd::Listening { json: true }, None).unwrap();
    assert!(json.contains("\"conflicts\":{\"8169\":"), "{json}");
    assert!(parse(&json).is_some());
}
