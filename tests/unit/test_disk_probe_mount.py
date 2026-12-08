"""The disk planner's read-only probe mount is always released, also when a desktop service
keeps it busy for a moment (live Plasma session, migration VM 2026-12-08)."""
from __future__ import annotations

import pathlib
import sys

REPO = pathlib.Path(__file__).resolve().parents[2]
sys.path.insert(0, str(REPO / "installer" / "disk"))

from samurai_disk import run as runmod  # noqa: E402


class Busy(runmod.Runner):
    def __init__(self, busy_times: int):
        super().__init__()
        self.calls: list[list[str]] = []
        self.busy = busy_times

    def run(self, argv, stdin=None, ok=(0,)):
        self.calls.append(argv)
        if argv[0] == "umount" and argv[1] != "-l" and self.busy > 0:
            self.busy -= 1
            raise runmod.CommandError(argv, 32, "umount: target is busy.")
        return ""


def test_busy_probe_mount_is_retried(monkeypatch):
    monkeypatch.setattr(runmod.time, "sleep", lambda _s: None)
    r = Busy(2)
    with r.read_only_mount("/dev/vda2", "btrfs"):
        pass
    umounts = [c for c in r.calls if c[0] == "umount"]
    assert len(umounts) == 3 and all(c[1] != "-l" for c in umounts)


def test_a_mount_that_stays_busy_is_detached_lazily(monkeypatch):
    monkeypatch.setattr(runmod.time, "sleep", lambda _s: None)
    r = Busy(100)
    with r.read_only_mount("/dev/vda2", "btrfs"):
        pass
    assert r.calls[-1][:2] == ["umount", "-l"]
    assert any(c[0] == "fuser" for c in r.calls)
