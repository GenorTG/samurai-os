"""The live installer's graphical migration mode (installer/gui/qml/pages/Migrate.qml).

A Garuda-shaped machine prepares its stick (the wizard's CLI calls, test_migrate_chain),
boots it, and the graphical installer opens on the migration screen: the answers, the disk
before/after, kept / renamed / new subvolumes and the safety snapshots.

  SAMURAI_TEST_MIGRATE_GUI=cancel   Cancel at the summary. The machine's disk is an overlay of
                                    the prepared one; `qemu-img compare` must find them identical.
  SAMURAI_TEST_MIGRATE_GUI=confirm  Type the computer's name and press Migrate; then every check
                                    of the CLI chain (verify_migrated) runs on the result.

  SAMURAI_TEST_ISO=<online ISO> SAMURAI_TEST_STATIC_BIN=<musl samurai> \\
  [SAMURAI_TEST_PUSH_INSTALLER=0  (test the ISO's own installer, no branch files copied in)] \\
  SAMURAI_TEST_MIGRATE_GUI=cancel|confirm SAMURAI_VM_RUN_ID=<id> \\
  flock /tmp/samurai-vm.lock python3 -m pytest -q -s test_migrate_installer_gui.py

Screenshots: ~/.openclaw/workspace/samurai-shots/toolbox/migrate-installer-*.png
"""
from __future__ import annotations

import os
import pathlib
import subprocess
import time

import pytest

import test_migrate_chain as chain
from conftest import INSTALL_TIMEOUT
from toolbox_gui import Desktop
from vm import VM, WORK

MODE = os.environ.get("SAMURAI_TEST_MIGRATE_GUI", "")
HOST = "garuda-src"
LIVE_ENV = ("runuser -u live -- env XDG_RUNTIME_DIR=/run/user/$(id -u live) WAYLAND_DISPLAY=wayland-0 "
            "DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/$(id -u live)/bus")


def live_machine(disk: pathlib.Path, stick: pathlib.Path) -> VM:
    # the chain's VM name: the same firmware variables (the Samurai boot entry the install
    # writes) carry over to verify_migrated, like a real machine's NVRAM
    vm = VM("migrate-chain", disk=str(disk), ram="6144", smp="4", graphical=True)
    vm.keep_vars = True
    vm.disk_bootindex = 1
    vm.extra_args += ["-device", "qemu-xhci,id=xhci", "-drive", f"if=none,id=stick,format=raw,file={stick}",
                      "-device", "usb-storage,bus=xhci.0,drive=stick,bootindex=0,removable=on"]
    vm.start()
    vm.serial_connect()
    return vm


def open_installer(vm: VM) -> tuple[object, Desktop]:
    vm.login_root(timeout=400)
    ga = vm.ensure_qga()
    chain.drain(vm)
    if chain.PUSH_BRANCH:
        chain.push_branch_installer(ga, gui=True)
    out = chain.sh(ga, "for i in $(seq 120); do pgrep -u live -x plasmashell >/dev/null && "
                       "! pgrep -u live -x ksplashqml >/dev/null && echo LIVE-UP && break; sleep 2; done; "
                       "blkid -L SAMURAI-MIG", 400)
    assert "LIVE-UP" in out and "/dev/" in out, out
    time.sleep(15)
    chain.sh(ga, f"{LIVE_ENV} systemd-run --user --collect --unit=mig-installer "
                 "/usr/lib/samurai-installer/samurai-installer")
    d = Desktop(vm, ga)
    return ga, d


def summary(d: Desktop) -> None:
    """The migration screen with everything the user must see before typing the name."""
    d.wait_text(f"Move {HOST} to Samurai OS", 120)
    d.wait_text("to migrate it", 300)          # ready: the preview has answered
    d.shot("migrate-installer-10-summary")
    for phrase in ("RENAMED", "Safety snapshots", "migrate-safety", "Your answers", "KEPT"):
        assert d.find(phrase) or d.wait_text(phrase, 30), f"{phrase!r} not on the migration screen"
    # the lower half (answers, left-out packages)
    d.wheel(8, "down")
    d.shot("migrate-installer-11-summary-lower")


@pytest.mark.skipif(not chain.BIN, reason="SAMURAI_TEST_STATIC_BIN not set")
@pytest.mark.skipif(MODE not in ("cancel", "confirm"), reason="set SAMURAI_TEST_MIGRATE_GUI=cancel|confirm")
def test_installer_gui_migration(mirror):
    iso, disk, stick = chain.chain_inputs(mirror)
    before = chain.prep_stick(iso, disk, stick)

    if MODE == "cancel":
        live_disk = WORK / "migrate-installer-cancel.qcow2"
        live_disk.unlink(missing_ok=True)
        subprocess.run(["qemu-img", "create", "-q", "-f", "qcow2", "-b", str(disk.resolve()), "-F", "qcow2",
                        str(live_disk)], check=True)
        vm = live_machine(live_disk, stick)
        try:
            ga, d = open_installer(vm)
            summary(d)
            d.vm.move(1, 799)
            d.click("Cancel", index=-1)
            d.wait_text("Migration cancelled", 60)
            d.shot("migrate-installer-12-cancelled")
            log = chain.sh(ga, "grep -E 'migration|preview|nothing was written' /var/log/samurai/install.log | tail -8; "
                               "findmnt -rno TARGET,SOURCE | grep -E 'vda|old-root' || echo NO-DISK-MOUNTS")
            assert "migration preview shown; nothing was written" in log, log
            assert "NO-DISK-MOUNTS" in log, log
            try:
                ga.exec("sync; systemctl poweroff", check=False, timeout=20)
            except (OSError, TimeoutError, KeyError, RuntimeError):
                pass
            ga.close()
            try:
                vm.proc.wait(timeout=180)
            except subprocess.TimeoutExpired:
                # the live session can hold the poweroff; nothing of the disk is mounted
                # (asserted above), so pulling the plug cannot write to it
                print("live system did not power off in 180 s: stopping the VM", flush=True)
        finally:
            vm.stop()
        cmp = subprocess.run(["qemu-img", "compare", str(disk), str(live_disk)], capture_output=True, text=True)
        print(cmp.stdout, cmp.stderr)
        assert cmp.returncode == 0 and "identical" in cmp.stdout, "cancel wrote to the disk"
        live_disk.unlink(missing_ok=True)
        print("MIGRATE-GUI-CANCEL-OK", flush=True)
        return

    vm = live_machine(disk, stick)
    try:
        ga, d = open_installer(vm)
        summary(d)
        d.wheel(8, "up")
        # a wrong name keeps Migrate disabled; the right one enables it
        vm.type_text(HOST)
        time.sleep(1)
        d.shot("migrate-installer-13-name-typed")
        d.vm.move(1, 799)
        d.click("Migrate", index=-1)
        d.wait_text("Installing", 120)
        d.shot("migrate-installer-14-installing")
        started = chain.sh(ga, "for i in $(seq 90); do grep -q 'starting: --migrate auto --yes --confirm-host' "
                               "/var/log/samurai/install.log && echo ENGINE-STARTED && break; sleep 2; done; "
                               "pgrep -a -f '[s]amurai-install --|[i]nstaller-helper' | cut -c1-150; tail -5 /var/log/samurai/install.log; "
                               "journalctl -b --no-pager -t sudo | tail -5", 300)
        assert "ENGINE-STARTED" in started, started
        out = chain.sh(ga, f"for i in $(seq {INSTALL_TIMEOUT // 10}); do grep -q 'install complete; unmounting' "
                           "/var/log/samurai/install.log && ! pgrep -f '[s]amurai-install --migrate' >/dev/null && "
                           "echo MIGRATED && break; pgrep -f '[s]amurai-install --migrate' >/dev/null || "
                           "{ echo STOPPED; break; }; sleep 10; done; "
                           "grep -E 'migrat|FATAL|WARNING|leftover|FAILED|old-system' /var/log/samurai/install.log | tail -60",
                       INSTALL_TIMEOUT + 120)
        d.shot("migrate-installer-15-finished")
        assert "MIGRATED" in out, out
        # the engine has unmounted the target ("install complete; unmounting"); sync anyway
        chain.sh(ga, "sync; findmnt -rno TARGET,SOURCE | grep -E '^/mnt|vda' || echo NO-TARGET-MOUNTS")
        try:
            ga.exec("systemctl poweroff", check=False, timeout=20)
        except (OSError, TimeoutError, KeyError, RuntimeError):
            pass
        ga.close()
        try:
            vm.proc.wait(timeout=180)
        except subprocess.TimeoutExpired:
            print("live system did not power off in 180 s: stopping the VM", flush=True)
    finally:
        vm.stop()
    chain.verify_migrated(disk, before)
    print("MIGRATE-GUI-CONFIRM-OK", flush=True)
