"""plasmashell crashed in QQuickItemGrabResult::render while terminals were built (findings 147, 151)."""
import re
from pathlib import Path

DASH = Path(__file__).resolve().parents[2] / "dashboard"


def test_only_the_guarded_desktop_snapshot_grabs():
    grabs = [str(p.relative_to(DASH)) for p in DASH.rglob("*.qml")
             for _ in re.finditer(r"grabToImage\(", p.read_text())]
    assert grabs == ["plasmoid/contents/ui/Dashboard.qml"]
    body = (DASH / "plasmoid/contents/ui/Dashboard.qml").read_text()
    body = body[body.index("function snapshot()"):body.index("grabToImage(")]
    for guard in ("snapReady", "win.visible", "root.visible", "snapAsked"):
        assert guard in body


def test_terminal_reads_the_scale_from_its_window():
    text = (DASH / "plasmoid/contents/ui/NativeTerminal.qml").read_text()
    assert "root.Window.window.devicePixelRatio" in text
