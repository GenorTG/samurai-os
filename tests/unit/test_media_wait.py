"""Media widget: dbus-wait.sh media wakes on an MPRIS announcement and prints the player's state."""
import os
import subprocess
from pathlib import Path

import pytest

WAIT = Path(__file__).resolve().parents[2] / "dashboard/plasmoid/contents/code/dbus-wait.sh"
SELF = 'signal member=NameAcquired\n   string ":1.5"'


@pytest.mark.parametrize("announced, woke", [
    ('   string "PlaybackStatus"', True),
    ('   string "org.mpris.MediaPlayer2.vlc"', True),
    (None, False),
])
def test_wait_wakes_only_on_a_player(tmp_path, announced, woke):
    out = SELF + ("\n" + announced if announced else "")
    (tmp_path / "signals").write_text(out + "\n")
    for name, body in {"dbus-monitor": f"cat {tmp_path}/signals",
                       "playerctl": 'case "$*" in -l) echo vlc ;; *status) echo Paused ;; esac'}.items():
        (tmp_path / name).write_text(f"#!/bin/sh\n{body}\n")
        (tmp_path / name).chmod(0o755)
    env = {**os.environ, "PATH": f"{tmp_path}:{os.environ['PATH']}", "DBUS_MONITOR": str(tmp_path / "dbus-monitor")}
    run = subprocess.run(["bash", str(WAIT), "media", "wait", "1"], env=env, capture_output=True, text=True, timeout=10)
    assert (run.returncode == 0) is woke
    assert ("state Paused" in run.stdout.splitlines()) is woke
