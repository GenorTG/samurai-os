"""The taskbar's start menu runs every item through ../code/actions.sh: the package must install
that script beside the taskbar applet and the script must know every verb the menu sends.
(2026-12-08: actions.sh was only installed for the strip, so no start-menu item did anything.)"""
import pathlib
import re

REPO = pathlib.Path(__file__).resolve().parents[2]
QML = REPO / "dashboard/plasmoids/org.samurai.taskbar/contents/ui/main.qml"
ACTIONS = REPO / "dashboard/plasmoid/contents/code/actions.sh"
PKGBUILD = REPO / "pkgbuilds/samurai-desktop-kde/PKGBUILD"


def test_taskbar_actions_script_is_installed_beside_the_applet():
    qml = QML.read_text()
    assert '"../code/actions.sh"' in qml
    text = PKGBUILD.read_text()
    assert re.search(r'code/actions\.sh" \\\s*\n\s*"\$pkgdir/usr/share/plasma/plasmoids/'
                     r'org\.samurai\.taskbar/contents/code/actions\.sh"', text), \
        "samurai-desktop-kde must install actions.sh for org.samurai.taskbar"


def test_every_start_menu_verb_is_handled():
    menu = (QML.parent / "StartMenu.qml").read_text()
    verbs = {v.split()[0] for v in re.findall(r'action: "([^"]+)"', menu)}
    assert verbs >= {"files", "konsole", "toolbox", "systemsettings", "lock", "suspend", "logout",
                     "reboot", "shutdown"}, verbs
    script = ACTIONS.read_text()
    labels = re.findall(r"^([a-z-]+)\)", script, flags=re.M)
    dupes = sorted({l for l in labels if labels.count(l) > 1})
    assert not dupes, f"actions.sh case labels used twice (the second never runs): {dupes}"
    handled = set(re.findall(r"^\s*([a-z-]+)\)", script, flags=re.M))
    assert verbs <= handled, f"actions.sh does not handle {sorted(verbs - handled)}"


def test_switch_user_asks_the_display_manager():
    # org.kde.screensaver.SwitchUser is gone in Plasma 6.8: the button did nothing
    block = ACTIONS.read_text().split("switchuser)", 1)[1].split(";;", 1)[0]
    assert "org.freedesktop.DisplayManager.Seat SwitchToGreeter" in block, block


def test_hibernate_is_offered_when_logind_asks_for_a_password():
    block = ACTIONS.read_text().split("can-hibernate)", 1)[1].split(";;", 1)[0]
    assert "challenge" in block, block


def test_every_strip_signal_has_a_handler():
    # StatusStrip emits signals; the panel applet must handle each one or the button is dead
    # (the clock emitted clockRequested with no handler, 2026-12-08)
    strip = (REPO / "dashboard/plasmoid/contents/ui/StatusStrip.qml").read_text()
    applet = (REPO / "dashboard/plasmoids/org.samurai.strip/contents/ui/main.qml").read_text()
    signals = re.findall(r"^    signal (\w+)\(", strip, flags=re.M)   # the root item's own
    assert signals
    missing = [s for s in signals if f"on{s[0].upper()}{s[1:]}:" not in applet]
    assert not missing, f"no handler in org.samurai.strip for {missing}"
