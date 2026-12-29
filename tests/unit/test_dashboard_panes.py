"""Dashboard.qml pane bookkeeping: indexes that outlive a removal must follow the list."""
import re

from conftest import REPO

QML = (REPO / "dashboard/plasmoid/contents/ui/Dashboard.qml").read_text()


def _fn(name):
    m = re.search(rf"(?ms)^    function {name}\(.*?^    }}", QML)
    assert m, name
    return m.group(0)


def test_remove_pane_shifts_every_stored_index():
    body = _fn("removePane")
    for field in ("expanded", "lastExpanded", "settingsIndex"):
        assert f"root.{field} = root.shiftedAfterRemoval(root.{field}, index)" in body
    assert "index >= root.panes.length" in body
    assert "i === removed ? -1 : (i > removed ? i - 1 : i)" in _fn("shiftedAfterRemoval")


def test_close_of_the_expanded_widget_removes_that_widget():
    assert "removePane(root.zoomIndexSafe())" not in QML     # lastExpanded goes stale after a reorder
    assert "const i = root.expanded; root.expanded = -1; root.removePane(i)" in QML


def test_move_to_screen_removes_by_identity_after_sending():
    body = _fn("moveToScreen")
    assert body.index("Screens.sendTo") < body.index("removePane")
    assert "root.panes.indexOf(pane)" in body


def test_reorder_forgets_the_last_expanded_index():
    assert "root.lastExpanded = -1" in _fn("movePane")
