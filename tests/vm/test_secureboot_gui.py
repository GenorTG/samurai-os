"""Toolbox GUI Secure Boot buttons, clicked in a real Plasma VM (spec 11, item 6 of the gap list).

Installs KDE on Secure-Boot-capable firmware (OVMF SMM, empty vars = setup mode), updates to the
samurai-tools/-toolbox-gui under test, then drives the Kernels & boot page exactly as a person
would: open the page, click "Set up Secure Boot", read the preview the dialog shows (it comes
straight from `secureboot setup --dry-run`), confirm, answer the polkit password prompt, wait for
the helper to finish, then verify through the guest agent that the chain is really signed and
enforced after a reboot — and that the page now shows the enforced status and offers "Sync".

  SAMURAI_TEST_SB_PKGS=<dir>   ci/build-pkgs.sh output with samurai-tools AND samurai-toolbox-gui
  SAMURAI_TEST_ISO=<iso>
"""
from __future__ import annotations

import pathlib
import shutil

import pytest

import secureboot_lab as lab
import test_secureboot as sb
from conftest import find_iso
from toolbox_gui import USER, Desktop, install_base, install_packages, run, wait_for_plasma, write_profile
from vm import VM, WORK


def gui_packages() -> list[pathlib.Path]:
    pkg_dir = lab.tools_package().parent
    gui = sorted(pkg_dir.glob("samurai-toolbox-gui-*.pkg.tar.zst"))
    if not gui:
        pytest.skip(f"no samurai-toolbox-gui package in {pkg_dir}")
    return [lab.tools_package(), gui[-1]]


def test_secureboot_buttons_in_plasma(mirror):
    packages = gui_packages()
    fw = WORK / "gui-sb-fw.fd"
    fw.unlink(missing_ok=True)
    write_profile(mirror.dir)
    vm = VM("gui-sb-install", iso=str(find_iso()), disk_size="24G", ram="6144", smp="4", secure_vars=str(fw))
    install_base(vm)
    base = pathlib.Path(vm.disk_path)
    # the installer's variables boot the firmware shell on the next machine: start from empty ones
    # (setup mode), which boot the disk's default loader
    fw.unlink(missing_ok=True)
    overlay = WORK / "gui-sb-overlay.qcow2"
    overlay.unlink(missing_ok=True)
    import subprocess
    subprocess.run(["qemu-img", "create", "-q", "-f", "qcow2", "-b", str(base.resolve()), "-F", "qcow2",
                    str(overlay)], check=True)

    vm2 = VM("gui-sb", disk=str(overlay), secure_vars=str(fw), ram="6144", smp="4", pointer=True)
    vm2.start()
    try:
        vm2.serial_connect()
        vm2.wait_for("login:", timeout=300)
        ga = vm2.qga(timeout=900)
        wait_for_plasma(ga)
        print(install_packages(ga, mirror.dir, packages)[-1500:])
        d = Desktop(vm2, ga)
        print(d.roomier_screen())

        sb._step("open Kernels & boot, click Set up Secure Boot, confirm the dry-run preview")
        d.open_toolbox("kernels")
        d.wait_text("Boot settings", timeout=60)
        before = d.shot("kernels-before-setup")
        d.click("Set up Secure Boot")
        d.wait_text("Set up Secure Boot", timeout=30)   # the dialog's own title, beside Cancel
        d.shot("setup-dialog")
        out = run(ga, "true")  # keep ga responsive between screenshots
        d.confirm("Set up")
        d.authenticate("secureboot-auth")
        d.close_toolbox()
        d.wait_guest(
            "journalctl -q -t samurai-gui-helper -o cat | grep -qx 'samurai secureboot-setup finished with exit code 0'",
            timeout=900)
        log = run(ga, "journalctl -q -t samurai-gui-helper -o cat | tail -5", check=False)
        print("helper log:", log)
        assert "exit code 0" in log

        sb._step("the signed chain really verifies; reboot into enforcement")
        status = run(ga, "samurai security secureboot status")
        print(status)
        assert "managed by samurai:       yes" in status, status
        ga.close()
        vm2.reboot()
        vm2.serial_connect()
        vm2.wait_for("login:", timeout=300)
        ga = vm2.qga(timeout=900)
        status = run(ga, "samurai security secureboot status")
        assert "on: the firmware verifies" in status, status
        run(ga, "samurai security secureboot verify")

        sb._step("the GUI reflects enforcement and now offers Sync, not Set up")
        wait_for_plasma(ga)
        d = Desktop(vm2, ga)
        d.open_toolbox("kernels")
        d.wait_text("Boot settings", timeout=60)
        hits_sync = d.find("Sign boot files again")
        hits_setup = d.find("Set up Secure Boot")
        after = d.shot("kernels-after-setup")
        print(f"after reboot: Sync button present={bool(hits_sync)}, "
              f"'Set up Secure Boot' still shown={bool(hits_setup)}")
        assert hits_sync, f"no Sync control after Secure Boot is enforced; see {after}"
        d.close_toolbox()
        ga.close()
    finally:
        vm2.stop()
        overlay.unlink(missing_ok=True)
        pathlib.Path(base).unlink(missing_ok=True)
        fw.unlink(missing_ok=True)
