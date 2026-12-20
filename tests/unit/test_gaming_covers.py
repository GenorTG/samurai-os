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
