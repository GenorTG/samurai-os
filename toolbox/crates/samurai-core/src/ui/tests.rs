use super::*;
use crate::health::system::fake::Fake;

fn a(s: &[&str]) -> Vec<String> {
    s.iter().map(|x| x.to_string()).collect()
}

const HOME: &str = "/home/u";
const FILE: &str = "/home/u/.config/samurai/ui.json";

#[test]
fn parses_the_commands() {
    assert_eq!(
        parse_args(&a(&["set", "corners", "rounded"])),
        Ok(Cmd::Corners("rounded".into()))
    );
    assert_eq!(
        parse_args(&a(&["set", "bar-scale", "1.25"])),
        Ok(Cmd::BarScale(1.25))
    );
    assert_eq!(
        parse_args(&a(&["set", "widget-scale", "0.7"])),
        Ok(Cmd::WidgetScale(0.7))
    );
    assert_eq!(
        parse_args(&a(&["show", "--json"])),
        Ok(Cmd::Show { json: true })
    );
    assert_eq!(parse_args(&a(&["reset"])), Ok(Cmd::Reset));
    assert_eq!(parse_args(&a(&["restart-shell"])), Ok(Cmd::RestartShell));
    assert_eq!(parse_args(&a(&[])), Ok(Cmd::Help));
}

#[test]
fn refuses_out_of_range_or_odd_values() {
    for bad in [
        &["set", "corners", "round"][..],
        &["set", "bar-scale", "0.5"],
        &["set", "bar-scale", "2.5"],
        &["set", "bar-scale", "nan"],
        &["set", "bar-scale", "inf"],
        &["set", "bar-scale", "-1"],
        &["set", "bar-scale", "1;rm"],
        &["set", "colour", "red"],
        &["set", "corners"],
        &["reset", "--json"],
    ] {
        assert!(parse_args(&a(bad)).is_err(), "{bad:?}");
    }
}

#[test]
fn flat_json_roundtrip_and_refusals() {
    let items = parse_flat("{\"corners\": \"rounded\", \"barScale\": 1.2, \"x\": true}").unwrap();
    assert_eq!(items.len(), 3);
    assert_eq!(parse_flat(&render_flat(&items)).unwrap(), items);
    assert_eq!(parse_flat("{}").unwrap(), vec![]);
    for bad in [
        "",
        "[]",
        "{\"a\": {\"b\": 1}}",
        "{\"a\": [1]}",
        "{\"a\": null}",
        "{\"a\": \"x\\ny\"}",
        "{\"a\" 1}",
        "{\"a\": 1 \"b\": 2}",
    ] {
        assert!(parse_flat(bad).is_err(), "{bad:?}");
    }
}

#[test]
fn look_has_defaults_and_clamps() {
    let l = look(&parse_flat("{\"barScale\": 9, \"corners\": \"weird\"}").unwrap());
    assert_eq!(
        l,
        Look {
            corners: "sharp".into(),
            bar_scale: 2.0,
            widget_scale: 1.0
        }
    );
}

#[test]
fn set_keeps_other_keys_and_completes_the_file() {
    let sys = Fake::default()
        .file(FILE, "{\"corners\":\"rounded\",\"theme\":\"dark\"}")
        .path("/home/u/.config/samurai");
    run(&sys, &Cmd::BarScale(1.25), HOME).unwrap();
    let w = sys.writes();
    assert_eq!(w[0].0, FILE);
    let back = parse_flat(&w[0].1).unwrap();
    assert!(back.contains(&("theme".into(), Val::Str("dark".into()))));
    assert!(back.contains(&("corners".into(), Val::Str("rounded".into()))));
    assert!(back.contains(&("barScale".into(), Val::Num("1.25".into()))));
    assert!(back.contains(&("widgetScale".into(), Val::Num("1".into()))));
}

#[test]
fn a_file_it_cannot_read_back_is_never_rewritten() {
    let sys = Fake::default().file(FILE, "{\"nested\": {\"a\": 1}}");
    let err = run(&sys, &Cmd::Corners("rounded".into()), HOME).unwrap_err();
    assert!(err.contains("flat JSON"));
    assert!(sys.writes().is_empty());
}

#[test]
fn first_save_creates_the_directory() {
    let sys = Fake::default().lenient();
    run(&sys, &Cmd::Corners("rounded".into()), HOME).unwrap();
    assert!(sys
        .calls()
        .contains(&"mkdir -p /home/u/.config/samurai".to_string()));
    assert!(sys.writes()[0].1.contains("\"corners\": \"rounded\""));
}

#[test]
fn show_reads_the_file() {
    let sys = Fake::default().file(
        FILE,
        "{\"corners\":\"rounded\",\"barScale\":1.1,\"widgetScale\":0.9}",
    );
    let j = run(&sys, &Cmd::Show { json: true }, HOME).unwrap();
    assert_eq!(
        j,
        "{\"corners\":\"rounded\",\"barScale\":1.1,\"widgetScale\":0.9}\n"
    );
    let none = Fake::default();
    let t = run(&none, &Cmd::Show { json: false }, HOME).unwrap();
    assert!(t.contains("sharp") && t.contains("1"));
}

#[test]
fn reset_keeps_a_backup() {
    let sys = Fake::default().file(FILE, "{\"corners\":\"rounded\"}");
    run(&sys, &Cmd::Reset, HOME).unwrap();
    let w = sys.writes();
    assert_eq!(
        w[0],
        (
            format!("{FILE}.bak"),
            "{\"corners\":\"rounded\"}".to_string()
        )
    );
    assert_eq!(w[1], (FILE.to_string(), "<removed>".to_string()));
    let none = Fake::default();
    assert!(run(&none, &Cmd::Reset, HOME)
        .unwrap()
        .contains("nothing to reset"));
}

#[test]
fn a_bad_home_is_refused() {
    for home in ["", "relative", "/", "/a/../b"] {
        let sys = Fake::default().lenient();
        assert!(
            run(&sys, &Cmd::Corners("sharp".into()), home).is_err(),
            "{home:?}"
        );
        assert!(sys.writes().is_empty());
    }
}

#[test]
fn shell_restart_goes_through_samurai_desktop() {
    let sys = Fake::default().cmd("samurai desktop restart", 0, "");
    assert_eq!(run(&sys, &Cmd::RestartShell, HOME).unwrap(), "done\n");
    let sys = Fake::default().cmd("samurai desktop layout", 0, "panes\nclock\n");
    assert_eq!(run(&sys, &Cmd::Layout, HOME).unwrap(), "panes\nclock\n");
    let sys = Fake::default().cmd("samurai desktop restart", 1, "");
    assert!(run(&sys, &Cmd::RestartShell, HOME).is_err());
}
