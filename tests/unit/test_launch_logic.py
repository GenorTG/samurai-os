import pathlib
import shutil
import subprocess

import pytest


@pytest.mark.skipif(shutil.which("node") is None, reason="needs node")
def test_launch_logic():
    script = pathlib.Path(__file__).with_name("launch_logic.mjs")
    subprocess.run(["node", str(script)], check=True)
