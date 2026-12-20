"""Messengers at login: the gate of their autostart units, and embed-run.sh quitting a copy."""
import json
import os
import runpy
import subprocess
from pathlib import Path

import pytest

DASH = Path(__file__).resolve().parents[2] / "dashboard"
GATE = DASH / "session/messenger-gate"
EMBED = DASH / "plasmoid/contents/code/embed-run.sh"


def fake(path, body):
    path.write_text(f"#!/bin/sh\n{body}\n")
    path.chmod(0o755)


@pytest.fixture
def desktop(tmp_path):
    """A Samurai desktop with a Messaging widget and every messenger installed."""
    bin_ = tmp_path / "bin"
    bin_.mkdir()
    for name in ("caprine", "whatsie", "vesktop", "Telegram"):
        fake(bin_ / name, "exit 0")
    conf = tmp_path / "config"
    (conf / "samurai").mkdir(parents=True)
    (conf / "autostart").mkdir()
    (conf / "plasma-org.kde.plasma.desktop-appletsrc").write_text("[x]\nplugin=org.samurai.desktop\n")

    def pane(**settings):
        (conf / "samurai/dashboard.json").write_text(
            json.dumps({"panes": [{"type": "messaging", "settings": settings}]}))
    pane()
    env = {"PATH": f"{bin_}:/usr/bin:/bin", "HOME": str(tmp_path), "XDG_CONFIG_HOME": str(conf),
           "XDG_CURRENT_DESKTOP": "KDE", "QT_WAYLAND_HARDWARE_INTEGRATION": "linux-dmabuf-unstable-v1"}
    return env, conf, pane, bin_


def outside(env, name):
    return subprocess.run([str(GATE), "outside", name], env=env).returncode == 0


@pytest.mark.parametrize("name", ["app-caprine", "app-vesktop", "app-com.ktechpit.whatsie", "whatsie"])
def test_widget_takes_the_autostart_over(desktop, name):
    assert not outside(desktop[0], name)


def test_switched_off_apps_do_not_start_and_default_off_is_left_alone(desktop):
    env, _, pane, _ = desktop
    assert outside(env, "app-org.telegram.desktop")   # off by default: the user's own entry stands
    pane(off=["telegram", "vesktop"])
    assert not outside(env, "app-vesktop") and not outside(env, "app-org.telegram.desktop")


@pytest.mark.parametrize("change", ["no widget", "other shell", "other desktop", "no dmabuf", "broken"])
def test_without_the_widget_the_tray_behaviour_stays(desktop, change):
    env, conf, _, _ = desktop
    if change == "no widget":
        (conf / "samurai/dashboard.json").write_text('{"panes": [{"type": "clock"}]}')
    elif change == "other shell":
        (conf / "plasma-org.kde.plasma.desktop-appletsrc").write_text("plugin=org.kde.desktop\n")
    elif change == "other desktop":
        env["XDG_CURRENT_DESKTOP"] = "GNOME"
    elif change == "no dmabuf":
        del env["QT_WAYLAND_HARDWARE_INTEGRATION"]
    else:
        (conf / "samurai/dashboard.json").write_text("{")
    assert outside(env, "app-caprine")


def test_autostart_starts_enabled_installed_apps(desktop, tmp_path):
    env, conf, pane, _ = desktop
    log = tmp_path / "started"
    run = tmp_path / "embed.sh"
    run.write_text(f'echo "$1 $2" >> {log}\n')
    pane(off=["whatsie", "telegram"])
    (conf / "autostart/vesktop.desktop").write_text("[Desktop Entry]\nHidden=true\n")
    subprocess.run([str(GATE), "autostart", str(run)], env=env, check=True)
    assert log.read_text() == "autostart caprine\n"


def test_every_gated_unit_is_a_known_app():
    gate = runpy.run_path(str(GATE))
    pkgbuild = (DASH.parent / "pkgbuilds/samurai-desktop-kde/PKGBUILD").read_text()
    units = pkgbuild.split("for unit in ")[1].split("; do")[0].replace("\\\n", " ").split()
    assert len(units) > 9 and all(gate["app_id"](u.strip("'")) for u in units)


def test_move_signals_only_the_main_process(desktop, tmp_path):
    env, _, _, bin_ = desktop
    # our own stand-ins; pgrep is faked so no real messenger can ever be signalled
    app = tmp_path / "app.sh"
    app.write_text("sleep 30\n")
    procs = [subprocess.Popen(["sh", str(app), *extra]) for extra in ([], ["--type=zygote"])]
    try:
        listing = " ".join(str(p.pid) for p in procs)
        # the first listing shows both, later ones nothing (the app has gone)
        fake(bin_ / "pgrep", f'[ -e {tmp_path}/once ] && exit 1; touch {tmp_path}/once; printf "%s\\n" {listing}')
        fake(bin_ / "systemctl", 'case "$*" in *is-active*) exit 3 ;; esac')
        fake(bin_ / "systemd-run", "exit 0")
        fake(bin_ / "busctl", "exit 1")
        subprocess.run(["sh", str(EMBED), "move", "caprine"], env=env, check=True, timeout=30)
        assert procs[0].wait(timeout=5) == -15
        assert procs[1].poll() is None
    finally:
        for p in procs:
            p.kill()


@pytest.mark.parametrize("action, relaunched", [("start", True), ("autostart", False)])
def test_click_raises_a_running_app_and_login_leaves_it(desktop, tmp_path, action, relaunched):
    env, _, _, bin_ = desktop
    log = tmp_path / "run.log"
    fake(bin_ / "systemctl", "exit 0")
    fake(bin_ / "systemd-run", f'echo "$@" > {log}')
    fake(bin_ / "busctl", "exit 1")
    subprocess.run(["sh", str(EMBED), action, "caprine"], env=env, check=True)
    assert log.exists() is relaunched
    if relaunched:
        assert "--unit" not in log.read_text()


@pytest.mark.parametrize("active", [True, False])
def test_switching_off_quits_the_main_process_before_the_unit(desktop, tmp_path, active):
    """Caprine and Vesktop leave only helpers in our unit: stopping it first crashes them."""
    env, _, _, bin_ = desktop
    log = tmp_path / "calls"
    app = tmp_path / "app.sh"
    app.write_text("sleep 30\n")
    procs = [subprocess.Popen(["sh", str(app), *extra]) for extra in ([], ["--type=renderer"])]
    try:
        listing = " ".join(str(p.pid) for p in procs)
        fake(bin_ / "pgrep", f'[ -e {tmp_path}/once ] && exit 1; touch {tmp_path}/once; '
                             f'printf "%s\\n" {listing}')
        state = 0 if active else 3
        fake(bin_ / "systemctl", f'case "$*" in *is-active*) exit {state} ;; '
                                 f'*) kill -0 {procs[0].pid} 2>/dev/null && echo "$*" >> {log} ;; esac')
        del env["QT_WAYLAND_HARDWARE_INTEGRATION"]   # quitting needs no display
        subprocess.run(["sh", str(EMBED), "stop", "caprine"], env=env, check=True, timeout=30)
        if active:
            assert procs[0].wait(timeout=5) == -15
            assert procs[1].poll() is None
        else:
            assert procs[0].poll() is None and not log.exists()
    finally:
        for p in procs:
            p.kill()


def test_element_is_found_although_the_system_electron_runs_it(desktop, tmp_path):
    env, _, _, bin_ = desktop
    fake(bin_ / "element-desktop", "exit 0")
    log = tmp_path / "pattern"
    fake(bin_ / "pgrep", f'for a; do :; done; printf "%s" "$a" > {log}; exit 1')
    fake(bin_ / "systemctl", 'case "$*" in *is-active*) exit 3 ;; esac')
    fake(bin_ / "systemd-run", "exit 0")
    fake(bin_ / "busctl", "exit 1")
    subprocess.run(["sh", str(EMBED), "move", "element"], env=env, check=True, timeout=30)
    found = subprocess.run(["grep", "-qE", log.read_text()], text=True,
                           input="/usr/lib/electron43/electron /usr/lib/element/app.asar\n")
    assert found.returncode == 0


def test_widget_never_stops_an_app_unit_directly():
    qml = (DASH / "plasmoid/contents/ui/MessagingPane.qml").read_text()
    assert "systemctl --user stop samurai-embed" not in qml and '" stop " + id' in qml


def test_app_windows_rebuild_their_picture_after_a_size_change():
    """Without it a window mapped or resized unseen was drawn magnified (headless harness)."""
    qml = (DASH / "plasmoid/contents/ui/MessagingPane.qml").read_text()
    for hook in ("onDestinationSizeChanged", "onBufferSizeChanged", "onVisibleChanged: { repaint.restart()",
                 "view.paintEnabled = false", "view.paintEnabled = true"):
        assert hook in qml


def test_hidden_app_views_leave_the_screen_output():
    """A view on the output gets frame callbacks even unseen: hidden tabs drew at 60 fps."""
    qml = (DASH / "plasmoid/contents/ui/AppSurface.qml").read_text()
    assert "item.output = view.visible ? view.display : null" in qml
    for hook in ("onVisibleChanged", "onSurfaceChanged", "Component.onCompleted"):
        assert f"{hook}: view.follow(view)" in qml
    assert "view.follow(item.children[i])" in qml   # subsurfaces too
