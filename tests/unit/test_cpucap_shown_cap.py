"""The CPU cap badge shows the chosen cap, never the (heat-clamped) clock."""
import shutil
import subprocess
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[2]


@pytest.mark.skipif(shutil.which("node") is None, reason="node not installed")
def test_shown_cap_cases():
    out = subprocess.run(
        ["node", str(ROOT / "tests/unit/cpucap_shown_cap.mjs"),
         str(ROOT / "dashboard/plasmoid/contents/code/cpucap-logic.js")],
        capture_output=True, text=True, check=True).stdout
    assert "FAIL" not in out and out.count("ok") >= 8, out
