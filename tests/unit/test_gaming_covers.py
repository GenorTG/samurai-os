"""gaming.sh finds posters where current Steam and Heroic keep them."""
from __future__ import annotations

import json
import os
import subprocess

from conftest import REPO

SCRIPT = REPO / "dashboard/plasmoid/contents/code/gaming.sh"


def test_games_have_names_and_posters(tmp_path):
    steam = tmp_path / ".local/share/Steam"
    apps = steam / "steamapps"
    apps.mkdir(parents=True)
    for appid, name in (("10", "New Layout"), ("20", "Old Layout"), ("30", "Legacy Steam Runtime")):
        (apps / f"appmanifest_{appid}.acf").write_text(f'"appid"\t\t"{appid}"\n"name"\t\t"{name}"\n')
    new = steam / "appcache/librarycache/10/abc/library_capsule.jpg"
    old = steam / "appcache/librarycache/20/library_600x900.jpg"
    for art in (new, old):
        art.parent.mkdir(parents=True)
        art.write_bytes(b"x")
    heroic = tmp_path / ".config/heroic"
    (heroic / "gog_store").mkdir(parents=True)
    (heroic / "store_cache").mkdir()
    (heroic / "gog_store/installed.json").write_text(json.dumps({"installed": [{"appName": "99"}]}))
    (heroic / "store_cache/gog_library.json").write_text(json.dumps(
        {"games": [{"app_name": "99", "title": "A GOG Game", "art_square": "https://example.test/a.jpg"}]}))
    env = {"HOME": str(tmp_path), "PATH": os.environ["PATH"]}
    out = subprocess.run(["sh", str(SCRIPT), "games"], env=env, capture_output=True, text=True, check=True).stdout
    rows = {r.split("|")[2]: r.split("|")[5] for r in out.splitlines()}
    assert rows == {"New Layout": str(new), "Old Layout": str(old), "A GOG Game": "https://example.test/a.jpg"}


def test_hand_added_heroic_games_show_and_new_ones_come_first(tmp_path):
    apps = tmp_path / ".local/share/Steam/steamapps"
    apps.mkdir(parents=True)
    for n in range(14):
        (apps / f"appmanifest_{n + 1}.acf").write_text(
            f'"appid"\t\t"{n + 1}"\n"name"\t\t"Old {n}"\n"LastPlayed"\t\t"{1000 + n}"\n')
    heroic = tmp_path / ".config/heroic"
    (heroic / "sideload_apps").mkdir(parents=True)
    (heroic / "GamesConfig").mkdir()
    (heroic / "sideload_apps/library.json").write_text(json.dumps({"games": [
        {"app_name": "abc", "title": "Just Added", "is_installed": True}]}))
    (heroic / "GamesConfig/abc.json").write_text("{}")
    env = {"HOME": str(tmp_path), "PATH": os.environ["PATH"]}
    out = subprocess.run(["sh", str(SCRIPT), "games"], env=env, capture_output=True, text=True, check=True).stdout
    rows = out.splitlines()
    assert rows[0] == "sideload|abc|Just Added|0.0|0|"
    assert len(rows) == 15 and rows[1].split("|")[2] == "Old 13"


def _mode_env(tmp_path, run_ok):
    """Stubs: qdbus6 keeps the profile in a file, systemd-run records its args (or fails)."""
    bindir = tmp_path / "bin"
    bindir.mkdir()
    prof = tmp_path / "profile"
    prof.write_text("power-saver")
    (bindir / "qdbus6").write_text(
        f'#!/bin/sh\ncase "$3" in currentProfile) cat {prof};; setProfile) printf %s "$4" > {prof};; esac\n')
    (bindir / "systemd-run").write_text(
        f'#!/bin/sh\necho "$@" > {tmp_path}/run.args\n' + ("" if run_ok else "exit 1\n"))
    (bindir / "systemctl").write_text("#!/bin/sh\nexit 3\n")
    for f in bindir.iterdir():
        f.chmod(0o755)
    env = {"HOME": str(tmp_path), "PATH": f"{bindir}:{os.environ['PATH']}"}
    return env, prof


def test_mode_on_rolls_back_when_the_unit_cannot_start(tmp_path):
    env, prof = _mode_env(tmp_path, run_ok=False)
    r = subprocess.run(["sh", str(SCRIPT), "mode", "on"], env=env, capture_output=True, text=True)
    assert r.returncode == 1
    assert prof.read_text() == "power-saver"


def test_mode_unit_restores_the_profile_itself(tmp_path):
    env, prof = _mode_env(tmp_path, run_ok=True)
    assert subprocess.run(["sh", str(SCRIPT), "mode", "on"], env=env, capture_output=True, text=True).returncode == 0
    assert prof.read_text() == "performance"
    args = (tmp_path / "run.args").read_text()
    assert "ExecStopPost=" in args and "mode restore-power" in args
    # the unit dies on its own: its ExecStopPost is all that runs
    subprocess.run(["sh", str(SCRIPT), "mode", "restore-power"], env=env, check=True)
    assert prof.read_text() == "power-saver"
