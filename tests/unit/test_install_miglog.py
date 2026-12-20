"""samurai-install copies its log to the migration stick on every exit."""
from __future__ import annotations

import pathlib
import re
import subprocess

INSTALL = (pathlib.Path(__file__).resolve().parents[2] / "installer" / "samurai-install").read_text()


def test_log_reaches_the_stick(tmp_path):
    fn = re.search(r"^save_mig_log\(\) \{\n.*?^\}$", INSTALL, re.M | re.S).group(0)
    stick = tmp_path / "stick"
    stick.mkdir()
    (tmp_path / "install.log").write_text("FATAL: x\n")
    script = ("set -eu\nmountpoint() { true; }\nmount() { true; }\nlog() { :; }\n" + fn
              + f"\nLOG={tmp_path}/install.log MIG_DIR={stick} MIG_HOST=box\nsave_mig_log\n")
    subprocess.run(["bash", "-c", script], check=True)
    assert (stick / "samurai-install-box.log").read_text() == "FATAL: x\n"


def test_saved_on_exit_before_a_retry_restarts_the_script():
    body = INSTALL.split("\ncleanup() {", 1)[1].split("trap cleanup EXIT", 1)[0]
    assert body.index("save_mig_log") < body.index("offer_retry")
