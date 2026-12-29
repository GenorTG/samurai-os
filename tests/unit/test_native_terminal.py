"""NativeTerminal.qml: no silent dead pane, no stale end-probe reply."""
from conftest import REPO

QML = (REPO / "dashboard/plasmoid/contents/ui/NativeTerminal.qml").read_text()


def test_used_up_retries_show_a_restart_note():
    assert "if (root.restarts >= 3) root.failed = true" in QML
    assert "visible: root.failed" in QML and "onClicked: root.restartNow()" in QML


def test_a_late_end_probe_reply_cannot_end_a_live_session():
    assert "if (root.started || root.probeGeneration !== root.generation) return" in QML
    assert "root.probeGeneration = root.generation" in QML
    assert "root.generation++" in QML


def test_braces_balance():
    body = QML.split("*/", 1)[1]
    assert body.count("{") == body.count("}")
    assert body.count("(") == body.count(")")
