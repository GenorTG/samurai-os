"""The dashboard's focus rules that a text check can hold; behaviour is in tests/gui/tst_widget_focus.qml."""
from pathlib import Path

UI = Path(__file__).resolve().parents[2] / "dashboard/plasmoid/contents"


def read(name):
    return (UI / name).read_text()


def test_terminal_and_embedded_app_keep_escape_and_wheel():
    for name in ("ui/NativeTerminal.qml", "ui/AppSurface.qml"):
        text = read(name)
        assert "property bool wheelRaw: true" in text and "property bool escOwn: true" in text


def test_every_dialog_blocks_focus():
    import re

    text = read("ui/Dashboard.qml")
    ids = re.findall(r"OverlayCard \{\s*\n\s*id: (\w+)", text)
    line = next(l for l in text.splitlines() if "property bool dialogOpen:" in l)
    assert ids and all(f"{i}.shown" in line for i in ids)


def test_hover_settings_reach_the_desktop():
    for name in ("code/theme.sh", "ui/Dashboard.qml", "ui/DesktopPalette.qml"):
        assert "hoverFocus" in read(name) and "hoverDelay" in read(name)


def test_ring_is_not_a_repainted_canvas():
    assert "Canvas" not in read("ui/FocusRing.qml")


def test_a_focused_widget_keeps_its_full_orange_ring():
    qml = read("ui/DashboardPane.qml")
    assert "ring.progress = root.focused ? 1 : 0" in qml
    assert "ring.progress = 0 }" not in qml
