# SPDX-FileCopyrightText: 2026 Samurai OS contributors
# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
"""Per-game launch wrappers written into Steam's own LaunchOptions."""
import importlib.util
from pathlib import Path

import pytest

SRC = Path(__file__).resolve().parents[2] / "dashboard/plasmoid/contents/code/steam-launchopts.py"
spec = importlib.util.spec_from_file_location("steam_launchopts", SRC)
slo = importlib.util.module_from_spec(spec)
spec.loader.exec_module(slo)

LOCAL = '''"UserLocalConfigStore"
{
\t"Software"
\t{
\t\t"Valve"
\t\t{
\t\t\t"Steam"
\t\t\t{
\t\t\t\t"apps"
\t\t\t\t{
\t\t\t\t\t"10"
\t\t\t\t\t{
\t\t\t\t\t\t"LaunchOptions"\t\t"PROTON_LOG=1 %command% -novid"
\t\t\t\t\t\t"cloud"\t\t"{\\"x\\":1}"
\t\t\t\t\t}
\t\t\t\t}
\t\t\t}
\t\t}
\t}
}
'''


@pytest.fixture
def steam(tmp_path, monkeypatch):
    cfg = tmp_path / ".local/share/Steam/userdata/1/config"
    cfg.mkdir(parents=True)
    (cfg / "localconfig.vdf").write_text(LOCAL)
    monkeypatch.setattr(slo.Path, "home", staticmethod(lambda: tmp_path))
    monkeypatch.setattr(slo, "steam_running", lambda: False)
    return cfg / "localconfig.vdf"


def test_round_trip_keeps_everything():
    tree = slo.parse(LOCAL)
    assert slo.parse(slo.dump(tree)) == tree


@pytest.mark.parametrize("before,flags,after", [
    ("", {"gamemode": 1}, "gamemoderun %command%"),
    ("PROTON_LOG=1 %command% -novid", {"gamemode": 1, "mangohud": 1}, "PROTON_LOG=1 gamemoderun mangohud %command% -novid"),
    ("gamemoderun %command%", {"gamemode": 0}, ""),
    ("-novid", {"mangohud": 1}, "mangohud %command% -novid"),
    ("gamescope -- %command%", {"gamescope": 0}, ""),
])
def test_rebuild(before, flags, after):
    assert slo.rebuild(before, {**slo.flags_of(before), **flags}) == after


def test_set_existing_and_new_game(steam, capsys):
    assert slo.main(["set", "10", "gamemode=1"]) == 0
    assert slo.main(["set", "20", "mangohud=1"]) == 0
    tree = slo.parse(steam.read_text())
    opts = lambda a: dict((k, v) for k, v in slo.app_node(tree, a, False))["LaunchOptions"]
    assert opts("10") == "PROTON_LOG=1 gamemoderun %command% -novid"
    assert opts("20") == "mangohud %command%"
    assert steam.with_suffix(".vdf.samurai-bak").exists()
    capsys.readouterr()
    assert slo.main(["get", "10"]) == 0
    assert capsys.readouterr().out.startswith("gamemode=1 mangohud=0 gamescope=0 proton=default")


def test_refuses_while_steam_runs(steam, monkeypatch):
    monkeypatch.setattr(slo, "steam_running", lambda: True)
    before = steam.read_text()
    assert slo.main(["set", "10", "gamemode=1"]) == 4
    assert steam.read_text() == before
