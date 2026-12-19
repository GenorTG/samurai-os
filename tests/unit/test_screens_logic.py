"""Per-screen desktop configuration and the shared store (dashboard code/screens.js)."""
import shutil
import subprocess
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[2]


@pytest.mark.skipif(shutil.which("node") is None, reason="node not installed")
def test_screens_logic():
    out = subprocess.run(
        ["node", str(ROOT / "tests/unit/screens_logic.mjs"),
         str(ROOT / "dashboard/plasmoid/contents/code/screens.js")],
        capture_output=True, text=True, check=True).stdout
    assert "FAIL" not in out and out.count("ok") >= 16, out
