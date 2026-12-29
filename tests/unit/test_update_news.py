"""The Arch news gate of `samurai update`: --noconfirm (implied without a terminal, and what the
toolbox passes) must never acknowledge an item that needs manual steps.
"""
from __future__ import annotations

import re
import subprocess

import pytest

from conftest import REPO

SCRIPT = (REPO / "updates" / "samurai-update").read_text()


def _gate(noconfirm: int, interactive: int, ack: int, answer: str) -> int:
    confirm = re.search(r"(?ms)^confirm\(\) \{.*?^\}", SCRIPT)
    block = re.search(r'(?ms)^    if \[ "\$\{#NEWS_PENDING\[@\]\}" -gt 0 \]; then\n.*?^    fi$', SCRIPT)
    assert confirm and block
    # the terminal read is replaced by the scripted answer
    body = confirm.group(0).replace("< /dev/tty", f"<<<'{answer}'")
    code = (f"set -euo pipefail\nNOCONFIRM={noconfirm} INTERACTIVE={interactive} ACK_NEWS={ack} EXIT_NEWS=3\n"
            "NEWS_PENDING=(item)\nlog() { :; }\ndie() { exit \"$1\"; }\n"
            f"{body}\n{block.group(0)}\n")
    return subprocess.run(["bash", "-c", code], capture_output=True, text=True).returncode


@pytest.mark.parametrize("noconfirm, interactive, ack, answer, rc", [
    (1, 0, 0, "", 3),       # toolbox, notifier, pipes
    (1, 1, 0, "y", 3),      # -y in a terminal answers pacman, not the news
    (0, 1, 0, "n", 3),
    (0, 1, 0, "y", 0),
    (1, 0, 1, "", 0),       # --ack-news
])
def test_news_gate(noconfirm, interactive, ack, answer, rc):
    assert _gate(noconfirm, interactive, ack, answer) == rc


def test_iso_copy_matches():
    assert (REPO / "iso/airootfs/usr/local/bin/samurai-update").read_text() == SCRIPT


def test_failed_intervention_is_not_done(tmp_path):
    fn = re.search(r"(?m)^is_done\(\) \{.*\}$", SCRIPT).group(0)
    done = tmp_path / "done"
    done.write_text("0001-a 2026-01-01T00:00:00+01:00 failed\n0002-b 2026-01-01T00:00:00+01:00 ok\n"
                    "0003-c 2026-01-01T00:00:00+01:00 not-applicable\n0004-d 2026-01-01 failed\n0004-d 2026-01-02 ok\n")

    def is_done(i):
        code = f'DONE_FILE={done}\n{fn}\nis_done {i}'
        return subprocess.run(["bash", "-c", code], capture_output=True).returncode == 0
    assert not is_done("0001-a")
    assert is_done("0002-b") and is_done("0003-c") and is_done("0004-d")
    assert not is_done("0009-z")


def test_old_update_logs_are_pruned(tmp_path):
    fn = re.search(r"(?ms)^prune_logs\(\) \{.*?^\}", SCRIPT).group(0)
    for i in range(40):
        (tmp_path / f"update-20260101-{i:06d}.log").write_text("x")
    (tmp_path / "other.log").write_text("x")
    subprocess.run(["bash", "-c", f"LOG_DIR={tmp_path}\n{fn}\nprune_logs"], check=True)
    left = sorted(p.name for p in tmp_path.glob("update-*.log"))
    assert len(left) == 30 and left[0] == "update-20260101-000010.log"
    assert (tmp_path / "other.log").exists()
