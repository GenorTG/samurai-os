"""Messaging unread badge and label-sized widget buttons in the taskbar; title counts from embedded windows."""
import re
import subprocess
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
TASKBAR = (REPO / "dashboard/plasmoids/org.samurai.taskbar/contents/ui/main.qml").read_text()
COMP = (REPO / "dashboard/plasmoid/contents/ui/AppCompositor.qml").read_text()


def test_widget_buttons_are_sized_to_their_label_and_only_messaging_reserves_a_badge_slot():
    assert "Layout.preferredWidth: pal.gb(150)" not in TASKBAR
    assert "wtabLabel.implicitWidth" in TASKBAR
    assert re.search(r'hasBadge: wtab\.modelData\.type === "messaging"', TASKBAR)
    assert re.search(r"badgeSlot: wtab\.hasBadge \? pal\.gb\(\d+\) : 0", TASKBAR)


def test_badge_is_a_full_height_cutout_at_the_right_end_following_the_corner_mode():
    i = TASKBAR.index("id: unreadBadge")
    blk = TASKBAR[i:i + 900]
    assert "anchors.right: parent.right" in blk and "anchors.top: parent.top" in blk and "anchors.bottom: parent.bottom" in blk
    assert "radius: pal.r(" in blk and "color: root.cAccent" in blk
    # the badge hides when zero but the slot stays in the width
    assert "visible: wtab.hasBadge && (root.unread > 0 || root.wantsAttention)" in blk


def test_title_counts_published_without_titles_or_command_names():
    assert "Tag.stage(\"embedcounts\"" in COMP
    assert "executable" not in COMP.lower() and "connectSource" not in COMP
    assert "console." not in COMP
    # only the leading number leaves the function
    assert "JSON.stringify({ counts: titleCounts() })" in COMP


def test_leading_count_regex_takes_only_a_leading_number():
    m = re.search(r"const m = (/.*/)\.exec", COMP).group(1).replace("\\\\", "\\")
    js = f"const re={m};for (const t of ['(3) #x | Discord','[12] Slack','Inbox (4)','Discord','(0) a','(50000) b'])" \
         "console.log(JSON.stringify(re.exec(t)?re.exec(t)[1]:null))"
    out = subprocess.run(["node", "-e", js], capture_output=True, text=True, check=True).stdout.split()
    assert out == ['"3"', '"12"', "null", "null", '"0"', "null"]


def test_vesktop_native_notifications_forced_only_from_the_default():
    sh = (REPO / "dashboard/plasmoid/contents/code/embed-run.sh").read_text()
    assert 'useNative // empty' in sh and "= not-focused" in sh and '.notifications.useNative = "always"' in sh
