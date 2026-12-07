use super::*;
use crate::health::system::fake::Fake;

fn s(a: &[&str]) -> Vec<String> {
    a.iter().map(|x| (*x).to_string()).collect()
}
const FF: &str = "[Desktop Entry]\nName=Firefox\nMimeType=text/html;x-scheme-handler/http;x-scheme-handler/https;\n[Desktop Action new-window]\nName=New Window\n";
const CR: &str = "[Desktop Entry]\nName=Chromium\nMimeType=text/html;x-scheme-handler/https;\n";
const KONQ: &str =
    "[Desktop Entry]\nName=Helper\nNoDisplay=true\nMimeType=x-scheme-handler/https;\n";

fn sys() -> Fake {
    Fake::default()
        .dir(
            APPS,
            &[
                "chromium.desktop",
                "firefox.desktop",
                "helper.desktop",
                "org.kde.dolphin.desktop",
            ],
        )
        .file(&format!("{APPS}/firefox.desktop"), FF)
        .file(&format!("{APPS}/chromium.desktop"), CR)
        .file(&format!("{APPS}/helper.desktop"), KONQ)
        .file(
            &format!("{APPS}/org.kde.dolphin.desktop"),
            "[Desktop Entry]\nName=Dolphin\nMimeType=inode/directory;\n",
        )
        .cmd(
            "pacman -Qlq ungoogled-chromium-bin",
            0,
            "/usr/bin/chromium\n/usr/share/applications/chromium.desktop\n",
        )
        .cmd("pacman -Qlq nope", 1, "")
}

#[test]
fn lists_only_visible_https_handlers() {
    let l = list(&sys());
    assert_eq!(
        l.iter().map(|b| b.desktop.as_str()).collect::<Vec<_>>(),
        ["chromium.desktop", "firefox.desktop"]
    );
    assert_eq!(l[1].name, "Firefox"); // not the action's name
}

#[test]
fn resolves_by_file_name_or_package() {
    let s = sys();
    assert_eq!(resolve(&s, "firefox").unwrap().desktop, "firefox.desktop");
    assert_eq!(
        resolve(&s, "firefox.desktop").unwrap().desktop,
        "firefox.desktop"
    );
    assert_eq!(
        resolve(&s, "ungoogled-chromium-bin").unwrap().desktop,
        "chromium.desktop"
    );
    assert!(resolve(&s, "nope")
        .unwrap_err()
        .contains("installed: chromium.desktop, firefox.desktop"));
}

#[test]
fn ini_merge_keeps_other_entries() {
    let old = "[Added Associations]\ntext/html=chromium.desktop;\n\n[Default Applications]\napplication/x-msi=samurai-wine.desktop\nx-scheme-handler/https=chromium.desktop\n\n[Removed Associations]\n";
    let new = ini_set(
        old,
        "Default Applications",
        &[
            ("x-scheme-handler/https", "firefox.desktop"),
            ("text/html", "firefox.desktop"),
        ],
    );
    assert!(new.contains("application/x-msi=samurai-wine.desktop"));
    assert!(new.contains("x-scheme-handler/https=firefox.desktop\ntext/html=firefox.desktop\n\n[Removed Associations]"), "{new}");
    assert!(!new.contains("https=chromium"));
    assert!(new.contains("[Added Associations]\ntext/html=chromium.desktop;")); // other sections untouched
    assert_eq!(
        ini_get(&new, "Default Applications", "text/html").as_deref(),
        Some("firefox.desktop")
    );
    assert_eq!(
        ini_set("", "General", &[("BrowserApplication", "firefox.desktop")]),
        "[General]\nBrowserApplication=firefox.desktop\n"
    );
}

#[test]
fn writes_user_and_system_files() {
    let s = sys().file(
        "/home/g/.config/kdeglobals",
        "[General]\nColorScheme=Samurai\n",
    );
    let b = resolve(&s, "firefox").unwrap();
    let w = writes(&s, &b, Some("/home/g"), true);
    let paths: Vec<&str> = w.iter().map(|(p, _)| p.as_str()).collect();
    assert_eq!(
        paths,
        [
            SYSTEM_LIST,
            "/home/g/.config/mimeapps.list",
            "/home/g/.config/kdeglobals"
        ]
    );
    for m in MIMES {
        assert!(
            w[0].1.contains(&format!("{m}=firefox.desktop"))
                && w[1].1.contains(&format!("{m}=firefox.desktop"))
        );
    }
    assert_eq!(
        w[2].1,
        "[General]\nColorScheme=Samurai\nBrowserApplication=firefox.desktop\n"
    );
}

#[test]
fn current_prefers_the_users_choice() {
    let s = sys().file(
        SYSTEM_LIST,
        "[Default Applications]\nx-scheme-handler/https=firefox.desktop\n",
    );
    assert_eq!(
        current(&s, "/home/g"),
        Some(("firefox.desktop".into(), "system default"))
    );
    let s = s.file(
        "/home/g/.config/mimeapps.list",
        "[Default Applications]\nx-scheme-handler/https=chromium.desktop;\n",
    );
    assert_eq!(
        current(&s, "/home/g"),
        Some(("chromium.desktop".into(), "your choice"))
    );
}

#[test]
fn args() {
    assert_eq!(parse_args(&s(&["default"])), Ok(Cmd::Get { json: false }));
    assert_eq!(
        parse_args(&s(&["default", "firefox", "--system", "--user", "g"])),
        Ok(Cmd::Set {
            browser: "firefox".into(),
            system: true,
            user: Some("g".into())
        })
    );
    assert!(parse_args(&s(&["default", "../x"])).is_err());
    assert!(parse_args(&s(&["default", "a", "b"])).is_err());
}
