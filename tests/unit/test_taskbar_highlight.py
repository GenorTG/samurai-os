"""Exactly one of the taskbar's Desktop button and widget tabs is lit (or none with an app window up):
runs the shipped shown.js and screens.js."""
import json
import pathlib
import shutil
import subprocess

import pytest

REPO = pathlib.Path(__file__).resolve().parents[2]
TASKBAR = REPO / "dashboard/plasmoids/org.samurai.taskbar/contents/ui"
SCREENS = REPO / "dashboard/plasmoid/contents/code/screens.js"


def js(path, expression):
    if not shutil.which("node"):
        pytest.skip("node not installed")
    source = path.read_text().replace(".pragma library", "")
    out = subprocess.run(["node", "-e", f"{source}\nconsole.log(JSON.stringify({expression}))"],
                         capture_output=True, text=True, check=True)
    return json.loads(out.stdout)


@pytest.mark.parametrize("up,meta_d,open_type,lit", [
    (False, False, "", "desktop"),
    (False, False, "console", "console"),
    (True, False, "", ""),
    (True, False, "console", ""),
    (True, True, "", "desktop"),
])
def test_what_is_lit(up, meta_d, open_type, lit):
    assert js(TASKBAR / "shown.js", f"shown({json.dumps(up)}, {json.dumps(meta_d)}, {json.dumps(open_type)})") == lit


def test_minimised_and_proxy_windows_do_not_cover_the_desktop():
    windows = [{"title": "Firefox", "min": True}, {"title": "Samurai Desktop\u2063", "min": False}]
    assert js(TASKBAR / "shown.js", f"anyUp({json.dumps(windows)})") is False
    windows.append({"title": "Dolphin", "min": False})
    assert js(TASKBAR / "shown.js", f"anyUp({json.dumps(windows)})") is True


def test_last_opened_widget_wins_across_screens():
    members = [{"index": 0, "open": "console", "openedAt": 1}, {"index": 1, "open": "clock", "openedAt": 2},
               {"index": -1, "open": "chess", "openedAt": 3}]
    assert js(SCREENS, f"openType({json.dumps(members)})") == "clock"
    assert js(SCREENS, "openType([{index: 0, open: '', openedAt: 9}])") == ""



@pytest.mark.parametrize("shown,lit", [("", True), ("desktop", False), ("messaging", False)])
def test_app_entry_loses_its_highlight_behind_the_desktop(shown, lit):
    assert js(TASKBAR / "shown.js", f"windowLit(true, false, {json.dumps(shown)})") is lit
    assert js(TASKBAR / "shown.js", f"windowLit(true, true, {json.dumps(shown)})") is False
