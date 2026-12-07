"""Sleep works on an installed system: no sleep target is masked, and a real suspend to RAM
(S3) followed by a wake-up brings the machine back with the guest agent answering.

2026-12-07: the test laptop had sleep/suspend/hibernate/hybrid-sleep.target masked. The
install was clean (the masks were 21 h younger than the install, written by a QA helper over
ssh), but nothing checked it. This keeps any installer, package or default from doing it.

  SAMURAI_TEST_ISO=<offline iso>
  SAMURAI_TEST_BASE_DISK=<qcow2>  optional: reuse an installed base (tests/vm/base_disk.py)
"""
from __future__ import annotations

import os
import pathlib
import time

import base_disk
from vm import VM, WORK

TARGETS = ("sleep.target", "suspend.target", "hibernate.target", "hybrid-sleep.target",
           "suspend-then-hibernate.target")


def status(vm: VM) -> str:
    return vm.qmp_command("query-status").get("return", {}).get("status", "")


def wait_status(vm: VM, want: str, timeout: float) -> None:
    end = time.time() + timeout
    while time.time() < end:
        if status(vm) == want:
            return
        time.sleep(1)
    raise AssertionError(f"VM never reached {want!r} (now {status(vm)!r})")


def test_sleep_is_not_masked_and_suspend_resumes(mirror):
    given = os.environ.get("SAMURAI_TEST_BASE_DISK")
    base = pathlib.Path(given) if given else WORK / "suspend-base.qcow2"
    if not base.is_file():
        base_disk.install(mirror, base, "suspend-base")
    disk = base_disk.overlay(base, "suspend")
    vm = VM("suspend", disk=str(disk), ram="4096", smp="4")
    # q35 hides S3 from the guest unless asked; OVMF supports it
    vm.extra_args += ["-global", "ICH9-LPC.disable_s3=0"]
    vm.start()
    try:
        vm.serial_connect()
        vm.wait_for("login:", timeout=420)
        ga = vm.ensure_qga()

        # --- nothing masks sleep ---------------------------------------------------------
        _, out = ga.exec("systemctl list-unit-files --no-legend " + " ".join(TARGETS)
                         + "; find /etc/systemd/system -maxdepth 1 -lname /dev/null -printf '%f\\n'")
        print(out, flush=True)
        for target in TARGETS:
            line = next((l for l in out.splitlines() if l.startswith(target)), "")
            assert line and "masked" not in line, f"{target}: {line!r}"
        assert not any(l.strip() in TARGETS for l in out.splitlines()), out
        _, mem = ga.exec("cat /sys/power/state /sys/power/mem_sleep")
        assert "mem" in mem, mem

        # --- a real suspend and wake-up ----------------------------------------------------
        _, before = ga.exec("cat /proc/sys/kernel/random/boot_id")
        ga.exec("systemd-run --no-block --on-active=2 systemctl suspend")
        ga.close()
        wait_status(vm, "suspended", 90)
        time.sleep(3)
        reply = vm.qmp_command("system_wakeup")
        assert "error" not in reply, reply
        wait_status(vm, "running", 60)
        # the guest reopens the agent's virtio port after resume: reconnect until it answers
        after, end = "", time.time() + 180
        while not after and time.time() < end:
            try:
                ga = vm.qga(timeout=15)
                _, after = ga.exec("cat /proc/sys/kernel/random/boot_id", timeout=15)
            except (OSError, TimeoutError, RuntimeError, ValueError):
                try:
                    ga.close()
                except (OSError, UnboundLocalError):
                    pass
                time.sleep(5)
        assert after, "no guest agent answer within 180 s of the wake-up"
        assert after.strip() == before.strip(), "the machine rebooted instead of resuming"
        _, log = ga.exec("journalctl -b --no-pager -o cat -u systemd-suspend.service "
                         "| tail -n 5; journalctl -b -k --no-pager -o cat | grep -E "
                         "'PM: suspend (entry|exit)' | tail -n 4")
        print(log, flush=True)
        assert "PM: suspend exit" in log, log
        ga.close()
    finally:
        vm.stop()
        disk.unlink(missing_ok=True)
