"""updates/samurai-channel: the beta section goes above [samurai] and comes out cleanly."""
import json
import os
import pathlib
import subprocess

SCRIPT = pathlib.Path(__file__).resolve().parents[2] / "updates" / "samurai-channel"
CONF = "[options]\nColor\n\n[core]\nInclude = /etc/pacman.d/mirrorlist\n\n[samurai]\nSigLevel = Required\nInclude = /etc/pacman.d/samurai-mirrorlist\n"


def run(conf, *args):
    env = {**os.environ, "SAMURAI_PACMAN_CONF": str(conf)}
    return subprocess.run(["bash", str(SCRIPT), *args], env=env, capture_output=True, text=True, check=True).stdout


def test_switching_is_reversible_and_idempotent(tmp_path):
    conf = tmp_path / "pacman.conf"
    conf.write_text(CONF)
    assert json.loads(run(conf, "status", "--json"))["channel"] == "stable"
    run(conf, "beta", "--no-update")
    run(conf, "beta", "--no-update")
    text = conf.read_text()
    assert text.count("[samurai-testing]") == 1
    assert text.index("[core]") < text.index("[samurai-testing]") < text.index("[samurai]\n")
    assert json.loads(run(conf, "status", "--json"))["channel"] == "beta"
    run(conf, "stable", "--no-update")
    assert conf.read_text() == CONF
