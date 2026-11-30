"""One installed KDE system (release profile without the large software sections, CachyOS kernel
only) shared as a qcow2 base by GUI scenarios; each scenario boots its own overlay, logged into
Plasma, with the packages of the ISO's online install (the stable repository).

SAMURAI_TEST_GAPS_BASE=/abs/disk.qcow2 names the base; it is installed when missing and the
caller deletes it.
"""
from __future__ import annotations

import contextlib
import os
import pathlib
import re
import subprocess

from conftest import find_iso
from toolbox_gui import Desktop, install_base, run, wait_for_plasma, write_profile
from vm import VM, WORK


def _profile(mirror_dir: pathlib.Path) -> None:
    write_profile(mirror_dir)
    path = mirror_dir / "profile-gui.toml"
    text, count = re.subn(r"(?ms)^\[(?:gaming|development|network)\]\n.*?(?=^\[|\Z)", "", path.read_text())
    assert count == 3, count
    text = text.replace('kernels = ["linux-cachyos", "linux-zen"]', 'kernels = ["linux-cachyos"]')
    assert 'kernels = ["linux-cachyos"]' in text
    path.write_text(text)


def base_disk(mirror) -> pathlib.Path:
    base = pathlib.Path(os.environ.get("SAMURAI_TEST_GAPS_BASE", str(WORK / "gaps-base.qcow2")))
    if not base.is_file():
        _profile(mirror.dir)
        WORK.mkdir(parents=True, exist_ok=True)
        partial = base.with_suffix(".partial.qcow2")
        partial.unlink(missing_ok=True)
        subprocess.run(["qemu-img", "create", "-q", "-f", "qcow2", str(partial), "32G"], check=True)
        installer = VM("gaps-base-install", iso=str(find_iso()), disk=str(partial), ram="6144")
        install_base(installer)
        partial.rename(base)
    return base


@contextlib.contextmanager
def desktop(mirror, name: str):
    base = base_disk(mirror)
    overlay = WORK / f"{name}-overlay.qcow2"
    overlay.unlink(missing_ok=True)
    subprocess.run(["qemu-img", "create", "-q", "-f", "qcow2", "-b", str(base.resolve()), "-F", "qcow2",
                    str(overlay)], check=True)
    vm = VM(name, disk=str(overlay), ram="6144", pointer=True)
    vm.start()
    try:
        vm.serial_connect()
        vm.wait_for("login:", timeout=300)
        ga = vm.qga(timeout=900)
        wait_for_plasma(ga)
        d = Desktop(vm, ga)
        print(d.roomier_screen())
        print(run(ga, "pacman -Q samurai-tools samurai-toolbox-gui; uname -r"))
        yield d
        d.ga.close()
    finally:
        vm.stop()
        overlay.unlink(missing_ok=True)


def helper_ran(d: Desktop, verb: str, timeout: float = 600) -> str:
    """Wait for the helper to finish `verb` (any exit code) and return its log line."""
    d.wait_guest(f"journalctl -q -t samurai-gui-helper -o cat | grep -q '^samurai {verb} finished with exit code'",
                 timeout)
    return run(d.ga, f"journalctl -q -t samurai-gui-helper -o cat | grep '^samurai {verb} finished' | tail -1").strip()


def press_beside(d: Desktop, row_text: str, button: str, below: int = 60) -> None:
    """Click the `button` nearest to the row titled `row_text`."""
    row = d.wait_text(row_text, 90)[0]
    spots = [p for p in d.wait_text(button) if -30 <= p[1] - row[1] <= below]
    assert spots, f"no {button!r} button beside {row_text!r}"
    d.click_at(*min(spots, key=lambda p: abs(p[1] - row[1])))
