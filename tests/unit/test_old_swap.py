"""installer/samurai-old-swap: the old system's swap files are kept unless chosen, and removing
them never leaves the old system with an fstab line for a file that is gone."""
from __future__ import annotations

import importlib.machinery
import importlib.util
import json
import os
import pathlib

from conftest import REPO

FSTAB = """UUID=r / btrfs subvol=/@old-garuda,noatime 0 0
UUID=r /home btrfs subvol=/@home 0 0
UUID=d /mnt/data btrfs nofail 0 0
/swap/swapfile none swap defaults,pri=10 0 0
/mnt/data/swapfile none swap defaults 0 0
/home/u/swap none swap defaults 0 0
UUID=s none swap defaults 0 0
"""


def tool():
    loader = importlib.machinery.SourceFileLoader("os_", str(REPO / "installer" / "samurai-old-swap"))
    spec = importlib.util.spec_from_loader("os_", loader)
    mod = importlib.util.module_from_spec(spec)
    loader.exec_module(mod)
    return mod


def swapfile(path: pathlib.Path, size: int = 1 << 20) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    page = os.sysconf("SC_PAGE_SIZE")
    data = bytearray(os.urandom(size))
    data[page - 10:page] = b"SWAPSPACE2"
    path.write_bytes(bytes(data))


def top_of(tmp: pathlib.Path) -> pathlib.Path:
    swapfile(tmp / "@old-garuda/swap/swapfile")
    swapfile(tmp / "@home/u/swap")
    (tmp / "@old-garuda/etc").mkdir()
    (tmp / "@old-garuda/etc/fstab").write_text(FSTAB)
    (tmp / "@old-garuda/etc/fstab.pre-migrate").write_text(FSTAB.replace("@old-garuda", "@"))
    return tmp


def test_only_swap_files_of_the_old_btrfs_are_listed(tmp_path):
    found = tool().find(top_of(tmp_path), "@old-garuda")
    assert [f["path"] for f in found] == ["/swap/swapfile", "/home/u/swap"]
    assert all(f["bytes"] >= 1 << 20 for f in found), "the drive's file and the partition are not ours"


def test_remove_comments_the_fstab_lines_first_and_touches_nothing_else(tmp_path):
    m, top = tool(), top_of(tmp_path)
    (top / "@home/u/keep").write_text("mine")
    done = m.remove(top, "@old-garuda", ["/swap/swapfile", "/home/u/keep", "/mnt/data/swapfile"])
    assert "removed" in done[0] and "nothing removed" in done[1] and "nothing removed" in done[2]
    assert not (top / "@old-garuda/swap/swapfile").exists()
    assert (top / "@home/u/swap").exists() and (top / "@home/u/keep").read_text() == "mine"
    for name in ("fstab", "fstab.pre-migrate"):
        text = (top / "@old-garuda/etc" / name).read_text()
        assert m.COMMENT + "/swap/swapfile" in text
        assert "\n/home/u/swap none swap" in text and "\nUUID=s none swap" in text


def test_an_active_file_is_kept(tmp_path):
    m, top = tool(), top_of(tmp_path)
    file = top / "@old-garuda/swap/swapfile"
    assert "in use" in m.remove(top, "@old-garuda", ["/swap/swapfile"], f"{file} file")[0]
    assert file.exists()


def test_removal_is_scheduled_for_after_a_good_start(tmp_path, monkeypatch):
    m = tool()
    root = tmp_path / "new"
    m.schedule(root, "/dev/disk/by-uuid/r", "@old-garuda", [{"path": "/swap/swapfile", "bytes": 1}])
    assert json.loads((root / m.REQUEST).read_text())["files"] == ["/swap/swapfile"]
    assert (root / "etc/systemd/system/timers.target.wants" / f"{m.UNIT}.timer").is_symlink()
    assert "OnBootSec" in (root / "etc/systemd/system" / f"{m.UNIT}.timer").read_text()
    monkeypatch.setattr(m, "booted_well", lambda: False)
    assert m.run(root) == 0 and (root / m.REQUEST).exists(), "nothing before a good start"
