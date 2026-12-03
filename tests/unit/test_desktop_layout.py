"""Samurai desktop dashboard (spec 14b): config parsing, ssh host list with
no secrets in the output, and the plasma appletsrc desktop-plugin transform."""
from __future__ import annotations

import pathlib
import sys

import pytest

from conftest import REPO, load_script

PKG = REPO / "pkgbuilds" / "samurai-desktop"


@pytest.fixture(scope="module")
def layout():
    return load_script(PKG / "samurai-desktop", "samurai_desktop")


SSH_CONFIG = """
# a real-ish ssh config
Host *
    AddKeysToAgent yes

Host genorbox1
    HostName 192.168.1.10
    User genor
    Port 2222
    IdentityFile ~/.ssh/id_ed25519

Host laptop
    HostName laptop.lan

Host w* 192.168.1.*
    User worker
"""

SAMPLE_APPLETSRC = """[General]

[ScreenMapping]
screenMappings=

[Containments][1]
plugin=org.kde.plasma.folder
lastScreen=0
activityid=x

[Containments][1][Wallpaper][org.kde.image][General]
Image=file:///usr/share/wallpapers/Samurai/

[Containments][2]
plugin=org.kde.panel
location=4

[Containments][2][General]
some=thing
"""


def test_default_config_when_no_files(layout, tmp_path):
    config = layout.load_config(tmp_path / "missing.toml", tmp_path / "missing.toml")
    assert config["tiles"] == layout.DEFAULT_TILES
    assert config["enabled"] is True
    assert "apps" in config["shortcuts"] and "hosts" in config["ssh"]


def test_user_config_overrides_and_unknown_tiles_dropped(layout, tmp_path):
    system = tmp_path / "system.toml"
    user = tmp_path / "user.toml"
    system.write_text('tiles = ["console", "logs"]\n')
    user.write_text('tiles = ["ssh", "bogus", "console"]\n')
    config = layout.load_config(system, user)
    assert config["tiles"] == ["ssh", "console"]


def test_ssh_hosts_extract_connect_facts_only(layout):
    hosts = layout.ssh_hosts(SSH_CONFIG, ["*"])
    aliases = [h["alias"] for h in hosts]
    assert aliases == ["genorbox1", "laptop"]      # wildcard Host lines skipped
    box = hosts[0]
    assert box == {"alias": "genorbox1", "hostname": "192.168.1.10",
                   "user": "genor", "port": "2222"}
    blob = repr(hosts)
    # security review: nothing secret may leave the tile
    assert "IdentityFile" not in blob and "id_ed25519" not in blob
    assert "AddKeysToAgent" not in blob
    for key in layout.ssh_hosts(SSH_CONFIG, ["laptop"]):
        assert key["alias"] == "laptop"
    assert layout.ssh_hosts(SSH_CONFIG, ["nomatch*"]) == []


def test_ssh_config_file_and_includes(layout, tmp_path):
    cfg = tmp_path / "config"
    inc = tmp_path / "servers.d"
    inc.write_text("Host extra\n    HostName extra.lan\n    User root\n")
    cfg.write_text(f"Include {inc}\n{SSH_CONFIG}")
    hosts = layout.load_ssh_hosts(cfg, ["*"])
    assert {h["alias"] for h in hosts} == {"extra", "genorbox1", "laptop"}


def test_desktop_containment_ids_find_icon_desktops_only(layout):
    assert layout.desktop_containment_ids(SAMPLE_APPLETSRC) == ["1"]


def test_rewrite_touches_only_desktop_plugin_line(layout):
    new = layout.rewrite_desktop_plugin(SAMPLE_APPLETSRC, layout.NO_ICONS_PLUGIN)
    assert "plugin=org.kde.desktopcontainment" in new
    # the wallpaper and the panel survive byte for byte
    assert "Image=file:///usr/share/wallpapers/Samurai/" in new
    assert "[Containments][2][General]\nsome=thing" in new
    assert "plugin=org.kde.panel" in new
    # already applied: a second rewrite is a no-op (removal uses the backup)
    assert layout.rewrite_desktop_plugin(new, layout.FOLDER_PLUGIN) == new


def test_tile_script_clears_old_tiles_and_writes_config(layout):
    config = layout.load_config(pathlib.Path("/nonexistent"), pathlib.Path("/nonexistent"))
    script = layout.tile_script(["console", "ssh"], config,
                                [{"alias": "h1", "hostname": "h", "user": "", "port": ""}])
    assert "org.samurai.desktop.console" in script
    assert "org.samurai.desktop.ssh" in script
    assert "remove()" in script                       # idempotent re-apply
    assert 'd.addWidget("org.kde.plasma.calendar")' not in script  # not requested
    assert "h1" in script
    assert 'knownWidgetTypes.indexOf("org.kde.plasma.calendar")' in layout.tile_script(
        ["calendar"], config, [])


def test_package_sources_exist():
    """The PKGBUILD reads files straight from $startdir; integrity lives here."""
    for rel in ["samurai-desktop", "tile-status", "desktop-default.toml", "LICENSE",
                "samurai-desktop.install", "PKGBUILD",
                "terminal-plugin/CMakeLists.txt", "terminal-plugin/terminalitem.cpp",
                "terminal-plugin/terminalitem.h",
                "plasmoids/org.samurai.desktop.console/metadata.json",
                "plasmoids/org.samurai.desktop.console/contents/ui/main.qml",
                "plasmoids/org.samurai.desktop.ssh/metadata.json",
                "plasmoids/org.samurai.desktop.ssh/contents/ui/main.qml",
                "plasmoids/org.samurai.desktop.launchers/metadata.json",
                "plasmoids/org.samurai.desktop.launchers/contents/ui/main.qml",
                "plasmoids/org.samurai.desktop.email/metadata.json",
                "plasmoids/org.samurai.desktop.email/contents/ui/main.qml",
                "plasmoids/org.samurai.desktop.logs/metadata.json",
                "plasmoids/org.samurai.desktop.logs/contents/ui/main.qml"]:
        assert (PKG / rel).is_file(), rel


def test_package_never_stores_secrets():
    """Security review of what the tile reads: only ~/.ssh/config connect facts;
    no password or key material is referenced anywhere in the package."""
    for path in PKG.rglob("*"):
        # the layout script's ssh parser is covered separately; its docstring
        # mentions what it must NOT read, which is not the same as reading it
        if path.name == "samurai-desktop" or path.is_dir():
            continue
        if path.is_file() and path.suffix not in (".pyc", ".pyo"):
            text = path.read_text(encoding="utf-8", errors="replace")
            # strip comments: the tiles SAY what they must not read
            stripped = "\n".join(
                line.split("//")[0] for line in text.splitlines())
            lowered = stripped.lower()
            for banned in ("identityfile", "sshpass", "id_rsa", "id_ed25519",
                           "private key", "password "):
                assert banned not in lowered, f"{path.name}: {banned}"
