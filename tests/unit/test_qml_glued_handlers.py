# SPDX-FileCopyrightText: 2026 Samurai OS contributors
# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
"""A lost newline once glued a signal handler onto a comment and the top bar failed to load."""
import re
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
GLUED = re.compile(r"//.*\s{2,}on[A-Z]\w*:")


def test_no_signal_handler_is_hidden_in_a_comment():
    bad = [f"{p.relative_to(REPO)}:{n}" for p in (REPO / "dashboard").rglob("*.qml")
           for n, line in enumerate(p.read_text().splitlines(), 1) if GLUED.search(line)]
    assert not bad
