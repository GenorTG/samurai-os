"""Pinned launchers of the taskbar: pins.js helpers (node), and the wiring in the QML."""
import json
import pathlib
import shutil
import subprocess

import pytest

REPO = pathlib.Path(__file__).resolve().parents[2]
UI = REPO / "dashboard/plasmoids/org.samurai.taskbar/contents/ui"
PKGBUILD = (REPO / "pkgbuilds/samurai-desktop-kde/PKGBUILD").read_text()


def js(expression):
    if not shutil.which("node"):
        pytest.skip("node not installed")
    source = (UI / "pins.js").read_text().replace(".pragma library", "")
    out = subprocess.run(["node", "-e", f"{source}\nconsole.log(JSON.stringify({expression}))"],
                         capture_output=True, text=True, check=True)
    return json.loads(out.stdout)


@pytest.mark.parametrize("path,url", [
    ("/usr/share/applications/org.kde.dolphin.desktop", "applications:org.kde.dolphin.desktop"),
    ("/home/u/.local/share/applications/code.desktop", "applications:code.desktop"),
    ("/var/lib/flatpak/exports/share/applications/com.spotify.Client.desktop",
     "applications:com.spotify.Client.desktop"),
    ("/opt/x/app.desktop", "file:///opt/x/app.desktop"),
    ("applications:a.desktop", "applications:a.desktop"),
    ("", ""),
])
def test_url_from_path(path, url):
    assert js(f"urlFromPath({json.dumps(path)})") == url


@pytest.mark.parametrize("url,app,want", [
    ("file:///home/u/Downloads", "org.kde.dolphin", "applications:org.kde.dolphin.desktop"),
    ("", "code.desktop", "applications:code.desktop"),
    ("applications:a.desktop?iconData=x", "b", "applications:a.desktop"),
    ("file:///opt/x/app", "", "file:///opt/x/app"),
])
def test_a_window_pins_its_app_not_what_it_has_open(url, app, want):
    assert js(f"appUrl({json.dumps(url)}, {json.dumps(app)})") == want

def test_normalize_drops_duplicates_icon_query_and_junk():
    assert js('normalize(["applications:a.desktop","applications:a.desktop?iconData=x","","applications:b.desktop"])') \
        == ["applications:a.desktop", "applications:b.desktop"]
    assert js("normalize(null)") == []


def test_body_keeps_order_and_replaces_pins():
    got = js('JSON.parse(body(\'{"order":"x"}\', {order:"activity", pins:["applications:a.desktop"]}))')
    assert got == {"order": "activity", "pins": ["applications:a.desktop"]}
    assert js('JSON.parse(body("not json", {pins:[]}))') == {"pins": []}


def test_has_and_from_config():
    assert js('has(["applications:a.desktop"], "applications:a.desktop?x=1")') is True
    assert js('fromConfig(\'{"pins":["applications:a.desktop"]}\')') == ["applications:a.desktop"]
    assert js('fromConfig("")') == []


def test_wiring():
    main = (UI / "main.qml").read_text()
    for needle in ("onLauncherListChanged", "requestAddLauncher", "requestRemoveLauncher",
                   "requestNewInstance", "launcherList = Pins.normalize", "pinsLoaded",
                   "Pin to taskbar", "Unpin from taskbar", "model.IsWindow"):
        assert needle in main, needle
    # the saved pins must be loaded before the first save, or an early save wipes them
    assert "if (root.pinsLoaded) root.saveConfig()" in main
    menu = (UI / "StartMenu.qml").read_text()
    assert "pinToggled" in menu and "Pin to taskbar" in menu


def test_pins_js_is_installed():
    # the whole ui/ directory is copied, but say so if that ever changes
    assert "cp -r \"$repo_root/dashboard/plasmoids/org.samurai.taskbar/.\"" in PKGBUILD
    assert (UI / "pins.js").exists()
