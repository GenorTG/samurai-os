"""Logs widget (code/logs.sh): a flood of one message is one line with a count."""
import os
import subprocess
from pathlib import Path

LOGS = Path(__file__).resolve().parents[2] / "dashboard/plasmoid/contents/code/logs.sh"


def test_repeated_messages_fold_and_cannot_bury_the_rest(tmp_path):
    out = tmp_path / "journal.txt"
    lines = ["2026-12-19T19:00:00+01:00 box kernel: usb 1-1: device offline"]
    lines += [f"2026-12-19T19:{i // 60 % 60:02d}:{i % 60:02d}+01:00 box kernel: ACPI Error: AE_NOT_FOUND at 0x{i:x} ({i})"
              for i in range(1000)]
    lines += ["2026-12-19T19:30:00+01:00 box kernel: nvme nvme0: timeout"]
    out.write_text("\n".join(lines) + "\n")
    fake = tmp_path / "journalctl"
    fake.write_text(f"#!/bin/sh\ncat {out}\n")
    fake.chmod(0o755)
    env = {**os.environ, "PATH": f"{tmp_path}:{os.environ['PATH']}"}
    got = subprocess.run(["sh", str(LOGS), "read", "boot"], env=env, capture_output=True,
                         text=True, check=True).stdout.splitlines()
    assert got == [lines[0], lines[-2] + "  (×1000)", lines[-1]]
