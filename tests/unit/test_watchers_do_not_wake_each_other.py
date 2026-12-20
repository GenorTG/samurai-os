# SPDX-FileCopyrightText: 2026 Samurai OS contributors
# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
"""Two screens watch one file. A watcher that touches it while arming wakes the other one, which
touches it again: an endless loop that pinned plasmashell at a full core (2026-12-20)."""
import re
import shutil
import subprocess
import time
from pathlib import Path

import pytest

DASH = Path(__file__).resolve().parents[2] / "dashboard"


def watchers():
    for f in DASH.rglob("*.qml"):
        for cmd in re.findall(r"sh -c '([^']*/tmp/[^']*inotifywait[^']*)'", f.read_text()):
            yield f.name, cmd


@pytest.mark.skipif(not shutil.which("inotifywait"), reason="inotify-tools not installed")
def test_arming_a_second_watcher_does_not_wake_the_first(tmp_path):
    found = list(watchers())
    assert found
    for name, cmd in found:
        cmd = cmd.replace("/tmp/", f"{tmp_path}/")
        for path in re.findall(rf"{tmp_path}/[\w.-]+\.json", cmd):
            Path(path).touch()
        first = subprocess.Popen(["sh", "-c", cmd])
        time.sleep(0.4)
        second = subprocess.Popen(["sh", "-c", cmd])
        time.sleep(0.6)
        try:
            assert first.poll() is None, f"{name}: arming wakes the other screen's watcher"
        finally:
            for p in (first, second):
                p.kill()
            subprocess.run(["pkill", "-f", f"inotifywait.*{tmp_path}"])
