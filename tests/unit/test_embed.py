"""Embedded apps: menu placement (popup-place.js) and the theme handed to the app (embed-run.sh)."""
import json
import os
import shutil
import subprocess
from pathlib import Path

import pytest

CODE = Path(__file__).resolve().parents[2] / "dashboard/plasmoid/contents/code"


@pytest.mark.skipif(not shutil.which("node"), reason="needs node")
def test_menu_stays_inside_the_widget(tmp_path):
    js = (CODE / "popup-place.js").read_text().replace(".pragma library", "")
    # a submenu to the right of a 127 px menu: fits, flips, slides, shrinks
    cases = [
        ({}, {"width": 500, "height": 600}, [127, 44, 121, 88]),
        ({"anchorRect": [300, 44, 127, 1]}, {"width": 500, "height": 600}, [179, 44, 121, 88]),
        ({}, {"width": 230, "height": 600}, [109, 44, 121, 88]),
        ({"resizeY": False, "flipX": False}, {"width": 500, "height": 100}, [127, 12, 121, 88]),
        ({"resizeY": True}, {"width": 500, "height": 60}, [127, 0, 121, 60]),
    ]
    script = js + f"""
for (const [extra, size] of {json.dumps([[c[0], c[1]] for c in cases])}) {{
    const a = extra.anchorRect || [0, 44, 127, 1]
    const r = place(Object.assign({{offset: {{x: 0, y: 0}}, size: {{width: 121, height: 88}},
        anchorX: 1, anchorY: -1, gravityX: 1, gravityY: 1, flipX: true}}, extra,
        {{anchorRect: {{x: a[0], y: a[1], width: a[2], height: a[3]}}}}),
        Object.assign({{x: 0, y: 0}}, size))
    console.log(JSON.stringify([r.x, r.y, r.width, r.height]))
}}
"""
    out = subprocess.run(["node", "-e", script], capture_output=True, text=True, check=True).stdout
    assert [json.loads(line) for line in out.splitlines()] == [c[2] for c in cases]


@pytest.mark.parametrize("scheme, themed", [("v u 1", True), ("v u 2", False), ("v u 0", False)])
def test_dark_colour_scheme_asks_gtk_for_the_dark_theme(tmp_path, scheme, themed):
    log = tmp_path / "run.log"
    fakes = {
        "busctl": f"echo '{scheme}'",
        "systemd-run": f'printf "%s\\n" "$@" > {log}',
        "systemctl": 'case "$*" in *is-active*) exit 3 ;; esac',
        "pgrep": "exit 1",
        "kscreen-doctor": "exit 1",
        "caprine": "exit 0",
    }
    for name, body in fakes.items():
        path = tmp_path / name
        path.write_text(f"#!/bin/sh\n{body}\n")
        path.chmod(0o755)
    env = {**os.environ, "PATH": f"{tmp_path}:{os.environ['PATH']}",
           "QT_WAYLAND_HARDWARE_INTEGRATION": "linux-dmabuf-unstable-v1"}
    subprocess.run(["sh", str(CODE / "embed-run.sh"), "start", "caprine"], env=env, check=True)
    assert ("--setenv=GTK_THEME=Adwaita:dark" in log.read_text().split()) is themed


def test_refuses_to_embed_without_the_dmabuf_path(tmp_path):
    env = {k: v for k, v in os.environ.items() if k != "QT_WAYLAND_HARDWARE_INTEGRATION"}
    run = subprocess.run(["sh", str(CODE / "embed-run.sh"), "start", "caprine"],
                         env=env, capture_output=True, text=True)
    assert run.returncode == 5 and "Log out" in run.stderr
    conf = CODE.parents[2] / "environment/50-samurai-desktop.conf"
    assert "\nQT_WAYLAND_HARDWARE_INTEGRATION=linux-dmabuf-unstable-v1\n" in conf.read_text()


UI = Path(__file__).resolve().parents[2] / "dashboard" / "plasmoid" / "contents" / "ui"


def test_no_qt_shell_integration_in_the_desktop():
    """Qt's integration dereferences the view's output on set_maximized/set_fullscreen; a hidden
    view has none, so any app could crash plasmashell (Thunderbird, 2026-12-20)."""
    for qml in UI.glob("*.qml"):
        code = "\n".join(line.split("//")[0] for line in qml.read_text().splitlines())
        assert "ShellSurfaceItem" not in code, qml.name


def test_the_pane_answers_window_state_requests():
    pane = (UI / "MessagingPane.qml").read_text()
    for signal in ("onSetMaximized", "onUnsetMaximized", "onSetFullscreen", "onUnsetFullscreen"):
        assert signal in pane


def test_a_plain_tab_switch_does_not_rebuild_the_picture():
    pane = (UI / "MessagingPane.qml").read_text()
    assert "if (visible) { if (stale) drop();" in pane
    assert "repaint.restart(); if (visible)" not in pane


def test_a_hung_app_is_killed_so_it_can_be_restarted(tmp_path):
    app = subprocess.Popen(["sh", "-c", "trap '' TERM; while :; do sleep 0.1; done"])
    fakes = {
        "systemctl": "exit 0",
        "pgrep": f"kill -0 {app.pid} 2>/dev/null && grep -qv '^State:.Z' /proc/{app.pid}/status && "
                 f"grep -q '^State:.[^Z]' /proc/{app.pid}/status && echo {app.pid}",
    }
    for name, body in fakes.items():
        path = tmp_path / name
        path.write_text(f"#!/bin/sh\n{body}\n")
        path.chmod(0o755)
    env = {**os.environ, "PATH": f"{tmp_path}:{os.environ['PATH']}"}
    try:
        subprocess.run(["sh", str(CODE / "embed-run.sh"), "stop", "caprine"], env=env, check=True, timeout=60)
        assert app.wait(timeout=5) == -9
    finally:
        app.kill()


def test_a_second_launch_of_the_same_app_leaves_while_the_first_runs(tmp_path):
    log = tmp_path / "run.log"
    fakes = {"busctl": "echo 'v u 2'", "systemd-run": f'case "$*" in *scroll-relay*) exit 1 ;; esac; echo run >> {log}',
             "systemctl": 'case "$*" in *is-active*) exit 3 ;; esac',
             "pgrep": "exit 1", "kscreen-doctor": "exit 1", "caprine": "exit 0"}
    for name, body in fakes.items():
        (tmp_path / name).write_text(f"#!/bin/sh\n{body}\n")
        (tmp_path / name).chmod(0o755)
    env = {**os.environ, "PATH": f"{tmp_path}:{os.environ['PATH']}", "XDG_RUNTIME_DIR": str(tmp_path),
           "QT_WAYLAND_HARDWARE_INTEGRATION": "linux-dmabuf-unstable-v1"}
    import fcntl
    with open(tmp_path / "samurai-embed-caprine.lock", "w") as held:
        fcntl.flock(held, fcntl.LOCK_EX)
        subprocess.run(["sh", str(CODE / "embed-run.sh"), "start", "caprine"], env=env, check=True, timeout=20)
        assert not log.exists(), "launched while another launch of the app held the lock"
    subprocess.run(["sh", str(CODE / "embed-run.sh"), "start", "caprine"], env=env, check=True, timeout=20)
    assert log.read_text() == "run\n"


def test_messaging_launch_state_and_replies_are_per_app():
    pane = (UI / "MessagingPane.qml").read_text()
    assert 'property string launching: ""' in pane
    assert 'root.launching === root.current) return' in pane      # no duplicate start in one tick
    assert "const app = words[words.length - 1]" in pane and "if (!mine) return" in pane
    assert "root.starting = " not in pane
