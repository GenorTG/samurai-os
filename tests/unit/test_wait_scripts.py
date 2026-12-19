"""A watcher whose monitor dies must fail, or the desktop re-arms it in a tight loop (finding 148)."""
import os
import pathlib
import subprocess

CODE = pathlib.Path(__file__).resolve().parents[2] / "dashboard/plasmoid/contents/code"


def _fake(tmp_path, name, body):
    path = tmp_path / name
    path.write_text("#!/bin/sh\n" + body + "\n")
    path.chmod(0o755)
    return str(path)


def _run(tmp_path, script, *args):
    env = {**os.environ, "PATH": f"{tmp_path}:{os.environ['PATH']}", "GDBUS": str(tmp_path / "gdbus")}
    return subprocess.run(["bash", str(CODE / script), *args], env=env, capture_output=True, text=True, timeout=20)


def test_dbus_wait_fails_when_the_monitor_cannot_connect(tmp_path):
    _fake(tmp_path, "gdbus", "exit 1")
    _fake(tmp_path, "busctl", "echo 's \"balanced\"'")
    assert _run(tmp_path, "dbus-wait.sh", "power", "wait", "1").returncode != 0


def test_dbus_wait_reports_an_announced_change(tmp_path):
    _fake(tmp_path, "gdbus", "echo \"changed 'ActiveProfile'\"")
    _fake(tmp_path, "busctl", "echo 's \"balanced\"'")
    done = _run(tmp_path, "dbus-wait.sh", "power", "wait", "1")
    assert (done.returncode, done.stdout.strip()) == (0, "balanced")


def test_volume_wait_fails_when_pactl_dies(tmp_path):
    _fake(tmp_path, "pactl", "exit 1")
    _fake(tmp_path, "wpctl", "echo 'Volume: 0.50'")
    assert _run(tmp_path, "volume-wait.sh", "wait", "1").returncode != 0
