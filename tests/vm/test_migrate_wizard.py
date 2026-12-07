"""The prep wizard ("Move to Samurai OS" toolbox page) clicked through on a real Plasma desktop.

Screen + mouse only, like a person: the page scans this system, a choice is changed, the
answers are saved, the latest release is downloaded and verified, and a USB stick is written
after the erase confirmation and the polkit password. Effects are checked through the guest
agent; screenshots land in ~/.openclaw/workspace/samurai-shots/toolbox/wizard-*.png.

  SAMURAI_TEST_TOOLS_PKG=/abs/samurai-tools-<ver>.pkg.tar.zst \\
  SAMURAI_TEST_GUI_PKG=/abs/samurai-toolbox-gui-<ver>.pkg.tar.zst \\
  SAMURAI_TEST_ISO=/abs/online.iso pytest -q -s test_migrate_wizard.py

SAMURAI_TEST_GUI_BASE reuses a disk from `install_base`. Needs the network (GitHub release).
"""
from __future__ import annotations

import os
import pathlib
import subprocess
import time

import pytest

from conftest import find_iso
from toolbox_gui import USER, Desktop, install_base, install_packages, run, wait_for_plasma, write_profile
from vm import VM, WORK

DIR = f"/home/{USER}/samurai-migrate"


def _package(var: str) -> pathlib.Path:
    path = os.environ.get(var, "")
    if not path or not pathlib.Path(path).is_file():
        pytest.skip(f"set {var} to a built package")
    return pathlib.Path(path)


def reach(d: Desktop, phrase: str, tries: int = 12) -> None:
    """Scroll the page down until `phrase` is on screen."""
    d.vm.move(900, 600)
    for _ in range(tries):
        if d.find(phrase):
            return
        d.wheel(3, "down")
        time.sleep(1)
    raise AssertionError(f"{phrase!r} never scrolled into view")


def test_prep_wizard_click_through(mirror):
    packages = [_package("SAMURAI_TEST_TOOLS_PKG"), _package("SAMURAI_TEST_GUI_PKG")]
    base = os.environ.get("SAMURAI_TEST_GUI_BASE", "")
    if not base:
        write_profile(mirror.dir)
        installer = VM("wizard-install", iso=str(find_iso()), disk_size="24G", ram="6144", smp="4")
        install_base(installer)
        base = installer.disk_path
    WORK.mkdir(parents=True, exist_ok=True)
    overlay, stick = WORK / "wizard-overlay.qcow2", WORK / "wizard-stick.img"
    overlay.unlink(missing_ok=True)
    stick.unlink(missing_ok=True)
    subprocess.run(["qemu-img", "create", "-q", "-f", "qcow2", "-b", str(pathlib.Path(base).resolve()),
                    "-F", "qcow2", str(overlay)], check=True)
    subprocess.run(["truncate", "-s", "8G", str(stick)], check=True)
    vm = VM("wizard", disk=str(overlay), ram="6144", smp="4", pointer=True)
    vm.extra_args += ["-device", "qemu-xhci,id=stickbus",
                      "-drive", f"if=none,id=stick,format=raw,file={stick}",
                      "-device", "usb-storage,bus=stickbus.0,drive=stick,removable=on"]
    vm.start()
    try:
        vm.serial_connect()
        vm.wait_for("login:", timeout=300)
        ga = vm.qga(timeout=900)
        wait_for_plasma(ga)
        print(install_packages(ga, mirror.dir, packages)[-600:])
        d = Desktop(vm, ga)
        print(d.roomier_screen())

        # 1. the page opens and scans this system by itself
        d.open_toolbox("migrate")
        d.wait_text("prepares a USB stick", 120)
        d.wait_text("What comes along", 180)
        d.shot("wizard-1-scanned")

        # 3. desktop: Your KDE; 4. encryption stays off
        reach(d, "Your KDE")
        d.click("Your KDE", index=-1)
        reach(d, "Keep the disk unencrypted")
        d.shot("wizard-2-choices")

        # 5. save the answers (runs `samurai migrate answers` as the user)
        reach(d, "Save answers")
        saved = f"grep -qx 'default = \"your-kde\"' {DIR}/answers.toml"
        for attempt in range(2):   # the first click after scrolling can be spent on focus
            d.click("Save answers", index=-1)
            time.sleep(3)
            d.shot(f"wizard-3a-save-click{attempt}")
            try:
                d.wait_guest(saved, 240)   # `migrate answers` scans the system again
                break
            except AssertionError:
                print(d.toolbox_log()[-3000:])
                print(run(ga, f"ls -la {DIR}; pgrep -af 'samurai migrate'", check=False))
        else:
            raise AssertionError("answers were never written")
        d.wait_text("Saved:", 30)
        d.shot("wizard-3-saved")
        print(run(ga, f"cat {DIR}/answers.toml"))

        # 6. download the latest release and verify it
        reach(d, "Download and verify")
        d.click("Download and verify", index=-1)
        d.wait_guest(f"ls {DIR}/*.iso >/dev/null 2>&1 && ! pgrep -x curl >/dev/null && ! pgrep -f 'migrate prep [f]etch' >/dev/null",
                     3600)
        d.vm.move(1, 799)
        reach(d, "Write the stick")
        d.wait_text("Download Samurai OS", 60)   # the task header ends in "Finished"
        assert d.find("Finished"), "download task did not finish"
        d.shot("wizard-4-downloaded")
        iso = run(ga, f"ls {DIR}/*.iso").split()[0]

        # 7. the stick: pick it, confirm the erase, answer the password dialog
        reach(d, "Write the stick")
        dev = run(ga, "lsblk -dno PATH,TRAN | awk '$2==\"usb\"{print $1}'").strip()
        assert dev, "no USB stick in the guest"
        assert d.find(dev.split("/")[-1]) or d.find(dev), f"{dev} not offered"
        d.click("Write the stick", index=-1)
        d.wait_text("Erase and write", 30)
        d.shot("wizard-5-erase-confirm")
        d.confirm("Erase and write")
        d.authenticate("wizard-6-auth")
        d.wait_guest(f"journalctl -q -t samurai-gui-helper -o cat | grep -q 'migrate-usb finished with exit code 0'"
                     f" || journalctl -q -t samurai-gui-helper -o cat | grep -q 'samurai migrate prep usb.*exit code 0'",
                     1800)
        time.sleep(3)
        d.shot("wizard-7-written")
        out = run(ga, f"partprobe {dev} 2>/dev/null; sleep 2; lsblk -lno NAME,LABEL {dev}; "
                      # the first MiB holds the partition tables, which gain SAMURAI-MIG by design
                      f"cmp -i 1048576 -n 268435456 {iso} {dev} && echo ISO-HEAD-OK; "
                      f"mkdir -p /run/mig && mount -L SAMURAI-MIG /run/mig && cat /run/mig/answers.toml; umount /run/mig")
        assert "SAMURAI-MIG" in out and "ISO-HEAD-OK" in out and 'default = "your-kde"' in out, out
        log = d.toolbox_log()
        bad = [l for l in log.splitlines() if ("qrc:" in l or "TypeError" in l or "ReferenceError" in l)
               and "Created graphical object was not placed" not in l]   # as test_toolbox_gui
        assert not bad, bad
        print("WIZARD-OK", flush=True)
        ga.close()
    finally:
        vm.stop()
        overlay.unlink(missing_ok=True)
        stick.unlink(missing_ok=True)
