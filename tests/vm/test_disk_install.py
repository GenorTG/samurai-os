"""Full installs of the new disk layouts, booted afterwards (spec 08, ADR-0012).

* alongside a Windows-shaped system: the new system starts through its firmware entry,
  Windows' partitions are byte-identical after install and first boot, and hibernation
  resumes from the swap file.
* manual: ext4 root on a shared boot partition, a kept /home, an encrypted data partition
  and swap; then ``samurai rescue`` from the live medium picks the right partitions and
  leaves the other system's boot files alone.

``SAMURAI_TEST_ISO`` names a live ISO (the online one installs from the mirrors);
``SAMURAI_TEST_OVERLAY=1`` tests this checkout's installer on it.
"""
from __future__ import annotations

import pathlib
import re
import time

from conftest import INSTALL_TIMEOUT, MIRROR_URL, find_iso, overlay
from test_disk import Guest, toml_table, windows_layout
from samurai_disk import inventory as inv
from vm import VM

AUTOKEY_PROFILE = "profile-test.toml"      # written by the mirror fixture


def live_boot(vm: VM, mirror) -> Guest:
    vm.start()
    vm.serial_connect()
    vm.login_root(timeout=300)
    overlay(vm, mirror.dir)
    vm.ensure_qga().close()
    return Guest(vm)


def install(vm: VM, mirror, name: str, disk: dict) -> str:
    """Write the test profile with this [disk] table and run the real installer."""
    base = (mirror.dir / AUTOKEY_PROFILE).read_text()
    table = toml_table({**disk, "auto_unlock_keyfile": disk.get("encryption", True)})
    profile, count = re.subn(r"(?ms)^\[disk\]\n.*?(?=^\[(?!\[))", lambda _m: table + "\n", base)
    assert count == 1
    (mirror.dir / f"{name}.toml").write_text(profile)
    out = vm.serial_cmd(
        f"curl -fsSL {MIRROR_URL}/{name}.toml -o /tmp/{name}.toml && "
        f"SAMURAI_TEST_AUTOKEY=1 SAMURAI_SERIAL_CONSOLE=1 samurai-install --profile /tmp/{name}.toml "
        "--yes 2>&1 | tail -c 3000; echo INSTALL-\"RC\"=${pipestatus[1]}",
        "INSTALL-RC=", timeout=INSTALL_TIMEOUT)
    assert "INSTALL-RC=0" in out, out[-3000:]
    return out


def installed_boot(vm: VM) -> Guest:
    """Reboot from the disk (same firmware variables: the new boot entry is what starts)."""
    vm.eject_iso()
    vm.reboot()
    vm.wait_for("login:", timeout=420)
    return Guest(vm)


def restart(vm: VM) -> None:
    """A new QEMU process on the same disk and firmware variables."""
    for path in (vm.serial_sock, vm.qmp_sock, vm.qga_sock):
        pathlib.Path(path).unlink(missing_ok=True)
    vm._serial = None
    vm.start()
    vm.serial_connect()


def wait_agent(guest: Guest, timeout: float = 420.0) -> None:
    deadline = time.time() + timeout
    while True:
        try:
            guest.sh("true", timeout=10)
            return
        except Exception:
            if time.time() > deadline:
                raise
            time.sleep(5)


def test_alongside_windows_boots_and_hibernates(mirror):
    vm = VM("disk-alongside", iso=str(find_iso()), disk_size="48G", ram="4096")
    try:
        live = live_boot(vm, mirror)
        windows_layout(live, "vda")
        windows = [f"/dev/vda{n}" for n in (1, 2, 3, 4)]
        before = live.partition_sums(*windows)
        entries = live.dump("vda")
        install(vm, mirror, "alongside", {
            "device": "/dev/vda", "layout": "alongside", "table": live.table("vda"),
            "encryption": True, "swap": "file", "swap_size_gib": 5, "hibernate": True})
        assert live.partition_sums(*windows) == before, "Windows changed during the install"
        after = live.dump("vda")
        assert {k: after[k] for k in entries} == entries

        vm.keep_vars = True
        system = installed_boot(vm)
        wait_agent(system)
        facts = system.out(
            "findmnt -no SOURCE /; findmnt -no SOURCE /boot; swapon --show=NAME --noheadings; "
            "cat /boot/limine/limine.conf; efibootmgr; systemctl --failed --no-legend; "
            "echo FAILED-END")
        print(facts)
        assert "[/@]" in facts and "/dev/vda5" in facts and "/swap/swapfile" in facts
        guid = live.pid("vda", 1)
        assert f"path: guid({guid}):/EFI/Microsoft/Boot/bootmgfw.efi" in facts
        current = re.search(r"BootCurrent: ([0-9A-F]{4})", facts)
        assert current and re.search(rf"Boot{current.group(1)}\*? SamuraiOS", facts), facts
        assert facts.split("efibootmgr")[-1].split("FAILED-END")[0].count(".service") == 0
        assert system.partition_sums(*windows) == before, "Windows changed at the first boot"

        # hibernate: memory goes to the swap file; the next start continues, it does not boot
        boot_id = system.out("cat /proc/sys/kernel/random/boot_id").strip()
        system.sh("echo resumed-from-disk > /run/hibernate-marker && "
                  "systemd-run --on-active=5 systemctl hibernate")
        deadline = time.time() + 300
        while vm.proc is not None and vm.proc.poll() is None:
            vm.serial_read(max_wait=2.0)
            assert time.time() < deadline, "the machine never powered off to hibernate"
        vm.proc = None
        vm.iso = None
        restart(vm)
        wait_agent(system)
        resumed = system.out("cat /proc/sys/kernel/random/boot_id /run/hibernate-marker")
        assert resumed.split() == [boot_id, "resumed-from-disk"], resumed
        assert system.partition_sums(*windows) == before
    except BaseException:
        try:
            vm.screendump("disk-alongside-failure")
        except Exception:
            pass
        raise
    finally:
        vm.stop()


def test_manual_shared_esp_ext4_then_rescue(mirror):
    vm = VM("disk-manual", iso=str(find_iso()), disk_size="48G", ram="4096")
    try:
        live = live_boot(vm, mirror)
        live.make("vda", [(1, "2G", inv.ESP_TYPE, "mkfs.fat -F32"),
                          (2, "4G", inv.LINUX_TYPE, "mkfs.ext4 -q -F"),
                          (3, "1G", inv.LINUX_TYPE, "mkfs.ext4 -q -F")])
        # another system on the same boot partition: its files must survive everything
        live.files("/dev/vda1", "vfat", {"EFI/ubuntu/grubx64.efi": 1500,
                                         "EFI/BOOT/BOOTX64.EFI": 900})
        live.files("/dev/vda2", "ext4", {"samurai/notes.txt": 40, "other/data.bin": 8000})
        # the home of an earlier system: its owner's id must become the new user's
        live.sh("mount /dev/vda2 /tmp/fill && chown -R 1005:1005 /tmp/fill/samurai && "
                "umount /tmp/fill")
        foreign = live.sums("/dev/vda1", "vfat")
        precious = live.partition_sums("/dev/vda3")
        install(vm, mirror, "manual", {
            "device": "/dev/vda", "layout": "manual", "table": live.table("vda"),
            "encryption": True, "swap": "partition", "partitions": [
                {"action": "keep", "partuuid": live.pid("vda", 1), "mount": "/boot"},
                {"action": "keep", "partuuid": live.pid("vda", 2), "mount": "/home"},
                {"action": "create", "mount": "swap", "filesystem": "swap", "size_mib": 2048,
                 "encrypt": True},
                {"action": "create", "mount": "/mnt/data", "filesystem": "ext4",
                 "size_mib": 4096, "encrypt": True},
                {"action": "create", "mount": "/", "filesystem": "ext4", "size_mib": 0,
                 "encrypt": True},
            ]})
        assert live.partition_sums("/dev/vda3") == precious
        theirs = live.sums("/dev/vda1", "vfat")
        for line in foreign.splitlines():
            assert line in theirs, f"another system's boot file changed: {line}"

        vm.keep_vars = True
        system = installed_boot(vm)       # EFI/BOOT is not ours: only our entry can start it
        wait_agent(system)
        facts = system.out(
            "findmnt -rn -o TARGET,FSTYPE,SOURCE -t ext4,vfat; echo; swapon --show=NAME,TYPE "
            "--noheadings; cat /etc/crypttab /etc/samurai/no-snapshots; "
            "test -e /etc/snapper/configs/root && echo HAS-SNAPPER; cat /home/samurai/notes.txt "
            "| wc -c; echo UID=$(id -u samurai) OWNER=$(stat -c %u /home/samurai); "
            "efibootmgr; cat /proc/cmdline; echo; echo FAILED:; "
            "systemctl --failed --no-legend")
        print(facts)
        for wanted in ("/ ext4 /dev/mapper/luks-", "/home ext4 /dev/vda2", "/boot vfat /dev/vda1",
                       "/mnt/data ext4 /dev/mapper/samurai-mnt-data", "/dev/urandom",
                       "root file system: ext4", "SamuraiOS", "40960", "UID=1005 OWNER=1005"):
            assert wanted in facts, f"{wanted!r} missing:\n{facts}"
        assert "HAS-SNAPPER" not in facts and "rootflags" not in facts
        assert re.search(r"/dev/dm-[0-9]+\s+partition", facts), "the encrypted swap is not on"
        assert facts.split("FAILED:")[1].strip() == "", facts
        assert system.partition_sums("/dev/vda3") == precious
        vm.stop()

        # the live medium again, with fresh firmware variables (our entry is gone)
        vm.keep_vars = False
        vm.iso = str(find_iso())
        for path in (vm.serial_sock, vm.qmp_sock, vm.qga_sock):
            pathlib.Path(path).unlink(missing_ok=True)
        vm._serial = None
        live = live_boot(vm, mirror)
        loader = live.sums("/dev/vda1", "vfat", skip="EFI/samurai")
        out = live.out("samurai-rescue mount && findmnt -rn -o TARGET,SOURCE /mnt /mnt/boot "
                       "/mnt/home")
        print(out)
        assert "/mnt /dev/mapper/samurai-root" in out and "/mnt/boot /dev/vda1" in out
        assert "/mnt/home /dev/vda2" in out
        repaired = live.out("samurai-rescue bootloader && efibootmgr -v && "
                            "ls /mnt/boot/EFI/samurai")
        print(repaired)
        assert "SamuraiOS" in repaired and "limine_x64.efi" in repaired
        code, refusal = live.sh("samurai-rescue rollback 1", check=False)
        assert code != 0 and "not btrfs" in refusal, refusal
        live.sh("samurai-rescue unmount")
        for line in loader.splitlines():
            if "EFI/samurai" not in line and "limine.conf" not in line:
                assert line in live.sums("/dev/vda1", "vfat"), line
        assert live.partition_sums("/dev/vda3") == precious
    except BaseException:
        try:
            vm.screendump("disk-manual-failure")
        except Exception:
            pass
        raise
    finally:
        vm.stop()
