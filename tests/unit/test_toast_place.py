"""Steam's own toasts stay between the bars; the start mark is drawn to its item's size."""

from importlib.machinery import SourceFileLoader
from importlib.util import module_from_spec, spec_from_loader
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
_loader = SourceFileLoader("toast_place", str(REPO / "dashboard/session/toast-place"))
toast_place = module_from_spec(spec_from_loader("toast_place", _loader))
_loader.exec_module(toast_place)

AREA = (0, 58, 2560, 1324)   # both 58 px bars on a 1440 px screen


def place(toasts):
    return toast_place.place(toasts, AREA, 1440)


def test_stale_full_screen_position_is_lifted_above_the_taskbar():
    assert place({1: (2270, 1370, 283, 70)}) == {1: 1312}


def test_stacked_toasts_do_not_collapse_onto_each_other():
    assert place({1: (2270, 1370, 283, 70), 2: (2270, 1300, 283, 70)}) == {1: 1312, 2: 1242}


def test_a_toast_already_clear_is_left_alone():
    assert place({1: (2270, 1312, 283, 70), 2: (2270, 1200, 283, 70)}) == {1: 1312, 2: 1200}


def test_top_anchored_toasts_stay_below_the_top_bar():
    assert place({1: (2270, 0, 283, 70), 2: (2270, 70, 283, 70)}) == {1: 58, 2: 128}


def test_packaged_and_started_with_the_session():
    pkgbuild = (REPO / "pkgbuilds/samurai-desktop-kde/PKGBUILD").read_text()
    assert "/usr/lib/samurai/toast-place" in pkgbuild
    assert "graphical-session.target.wants/samurai-toast-place.service" in pkgbuild


def test_start_mark_scales_with_its_item():
    mark = (REPO / "dashboard/plasmoids/org.samurai.taskbar/contents/ui/StartMark.qml").read_text()
    assert "c.scale(width / 30, height / 30)" in mark
