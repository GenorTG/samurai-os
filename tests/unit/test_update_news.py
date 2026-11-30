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
