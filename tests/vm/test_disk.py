"""Disk layouts on real block devices (spec 08 "Disk options", ADR-0012).

One live boot, several virtual disks prepared like real computers (Windows with a small
ESP, another Linux, data partitions). Each scenario runs ``samurai-disk check`` and
``apply`` exactly as the engine does, then proves what changed and that every partition
the layout did not name is byte-identical. Refusals must leave the disk untouched.

``SAMURAI_TEST_ISO`` names a live ISO; ``SAMURAI_TEST_OVERLAY=1`` tests this checkout's
installer on it.
"""
from __future__ import annotations

import json
import pathlib
import subprocess
import sys

import pytest

from conftest import REPO, Mirror, find_iso, overlay
from vm import VM, WORK, _artifact_name

sys.path.insert(0, str(REPO / "installer" / "disk"))
from samurai_disk import inventory as inv  # noqa: E402
from samurai_disk.wizard import toml_table  # noqa: E402

TOOL = "/usr/lib/samurai-installer/disk/samurai-disk"
PASSPHRASE = "disk-test-2026"
DISKS = {"vdb": 32, "vdc": 40, "vdd": 48, "vde": 32, "vdf": 4, "vdg": 32, "vdh": 24}


def uid(number: int) -> str:
    return f"11111111-2222-4333-8444-{number:012d}"


@pytest.fixture(scope="module")
def live():
    WORK.mkdir(parents=True, exist_ok=True)
    extra = []
    for name, size in DISKS.items():
        path = WORK / f"{_artifact_name('disk-' + name)}.qcow2"
        path.unlink(missing_ok=True)
        subprocess.run(["qemu-img", "create", "-q", "-f", "qcow2", str(path), f"{size}G"],
                       check=True)
        extra += ["-drive", f"file={path},if=virtio,format=qcow2"]
    with Mirror() as mirror:
        vm = VM("disk-engine", iso=str(find_iso()), disk_size="1G", ram="4096")
        vm.extra_args = extra
        vm.start()
        try:
            vm.serial_connect()
            vm.login_root(timeout=300)
            overlay(vm, mirror.dir)
            vm.ensure_qga().close()
            yield Guest(vm)
        finally:
            vm.stop()


class Guest:
    def __init__(self, vm: VM):
        self.vm = vm

    def sh(self, command: str, check: bool = True, timeout: float = 600.0) -> tuple[int, str]:
        self.vm.serial_read(max_wait=0.2)
        agent = self.vm.qga(timeout=timeout)
        try:
            code, out = agent.exec(f"{{ {command}\n}} 2>&1", timeout=timeout, check=False)
        finally:
            agent.close()
        if check:
            assert code == 0, f"{command}\nexit {code}\n{out[-4000:]}"
        return code, out

    def out(self, command: str) -> str:
        return self.sh(command)[1]

    def make(self, disk: str, layout: list[tuple[int, str, str, str]],
             label: str = "gpt") -> None:
        """A partition table from (number, size, type, mkfs command or "") rows."""
        script = f"label: {label}\n\n"
        for number, size, kind, _ in layout:
            line = f"size={size}" if size else "size=+"
            if label == "gpt":
                line += f", type={kind}, uuid={uid(int(disk[-1], 36) * 100 + number)}"
            script += line + "\n"
        self.sh(f"printf '%b' {json.dumps(script)} | sfdisk --quiet --wipe always /dev/{disk} "
                "&& udevadm settle && partprobe /dev/" + disk + " && udevadm settle")
        for number, _, _, mkfs in layout:
            if mkfs:
                self.sh(f"{mkfs} /dev/{disk}{number} >/dev/null && udevadm settle")

    def pid(self, disk: str, number: int) -> str:
        return uid(int(disk[-1], 36) * 100 + number)

    def files(self, node: str, fstype: str, files: dict[str, int]) -> None:
        """Random files of the given sizes (KiB) on a partition."""
        commands = [f"mkdir -p /tmp/fill && mount -t {fstype} {node} /tmp/fill"]
        for name, kib in files.items():
            commands.append(f"mkdir -p \"/tmp/fill/$(dirname '{name}')\" && head -c {kib}K "
                            f"/dev/urandom > '/tmp/fill/{name}'")
        commands.append("sync && umount /tmp/fill")
        self.sh(" && ".join(commands))

    def sums(self, node: str, fstype: str, skip: str = "") -> str:
        """Checksums of every file on a partition (mounted read-only)."""
        exclude = f"! -path './{skip}/*' " if skip else ""
        return self.out(
            f"mkdir -p /tmp/look && mount -t {fstype} -o ro{',force' if fstype == 'ntfs3' else ''} "
            f"{node} /tmp/look && (cd /tmp/look && find . -type f ! -path './$*' {exclude}"
            "-exec sha256sum {} + | sort -k2) ; rc=$?; umount /tmp/look; exit $rc")

    def partition_sums(self, *nodes: str) -> str:
        return self.out(f"sync && blockdev --flushbufs {' '.join(nodes[:1])} && "
                        f"sha256sum {' '.join(nodes)}")

    def dump(self, disk: str) -> dict[str, str]:
        """sfdisk's line of every entry, by partition UUID."""
        found = {}
        for line in self.out(f"sfdisk --dump /dev/{disk}").splitlines():
            if "uuid=" in line:
                found[line.split("uuid=")[1].split(",")[0].lower()] = " ".join(line.split())
        return found

    def table(self, disk: str) -> str:
        disks = json.loads(self.out(f"udevadm settle; {TOOL} probe --json"))
        return next(d["table"] for d in disks if d["path"] == f"/dev/{disk}")

    def profile(self, name: str, disk: dict, bootloader: str = "limine") -> str:
        text = toml_table(disk) + f'\n[boot]\nkernels = ["linux"]\nbootloader = "{bootloader}"\n'
        path = f"/tmp/{name}.toml"
        self.sh(f"rm -rf /tmp/run-{name} && mkdir -m 700 /tmp/run-{name} && "
                f"printf '%s' '{text}' > {path}")
        return path

    def check(self, name: str, disk: dict, bootloader: str = "limine") -> tuple[int, str]:
        path = self.profile(name, disk, bootloader)
        return self.sh(f"{TOOL} check {path} --rundir /tmp/run-{name}", check=False)

    def apply(self, name: str, disk: dict) -> tuple[dict[str, str], str]:
        code, out = self.check(name, disk)
        assert code == 0, out
        path, run = f"/tmp/{name}.toml", f"/tmp/run-{name}"
        _, applied = self.sh(
            f"table=$(sed -n 's/^SAMURAI_TABLE=//p' {run}/disk-check.env) && "
            f"printf '%s\\n' '{PASSPHRASE}' | {TOOL} apply {path} --rundir {run} "
            "--target /mnt --expect-table \"$table\"")
        env = dict(line.split("=", 1) for line in self.out(f"cat {run}/disk.env").splitlines())
        return env, out + applied

    def finish(self, name: str) -> tuple[str, str]:
        """finalize on a minimal target tree, then unmount; returns (fstab, crypttab)."""
        run = f"/tmp/run-{name}"
        self.sh(f"mkdir -p /mnt/etc && : > /mnt/etc/fstab && {TOOL} finalize --rundir {run} "
                "--target /mnt")
        fstab = self.out("cat /mnt/etc/fstab")
        crypttab = self.out("cat /mnt/etc/crypttab 2>/dev/null; true")
        self.sh("sync && umount -R /mnt && for m in /dev/mapper/samurai-*; do "
                "[ -e \"$m\" ] && cryptsetup close \"${m##*/}\"; done; udevadm settle")
        return fstab, crypttab

    def mounts(self) -> str:
        return self.out("findmnt -R -rn -o TARGET,FSTYPE,SOURCE,OPTIONS /mnt")


def windows_layout(guest: Guest, disk: str, system: str = "4G") -> None:
    """Windows as its setup leaves it: 100 MiB ESP, reserved, system, plus a data disk."""
    guest.make(disk, [(1, "100M", inv.ESP_TYPE, "mkfs.fat -F32"), (2, "16M", inv.MSR_TYPE, ""),
                      (3, system, inv.WINDOWS_DATA_TYPE, "mkfs.ntfs -Q -F"),
                      (4, "2G", inv.LINUX_TYPE, "mkfs.ext4 -q -F")])
    guest.files(f"/dev/{disk}1", "vfat", {"EFI/Microsoft/Boot/bootmgfw.efi": 900,
                                          "EFI/Boot/bootx64.efi": 900})
    guest.files(f"/dev/{disk}3", "ntfs3", {"Windows/notepad.exe": 20000, "Users/me/photo.jpg":
                                           50000})
    guest.files(f"/dev/{disk}4", "ext4", {"thesis.pdf": 4000})


# ------------------------------------------------------------------ alongside
def test_alongside_windows_leaves_it_byte_identical(live):
    windows_layout(live, "vdb")
    # the wizard plans unprivileged, the engine as root: both must see the same disks
    as_user = live.out(f"su -s /bin/sh nobody -c '{TOOL} probe --json'")
    seen = {d["path"]: d["table"] for d in json.loads(as_user)}
    assert seen["/dev/vdb"] == live.table("vdb"), seen
    nodes = [f"/dev/vdb{n}" for n in (1, 2, 3, 4)]
    before, entries = live.partition_sums(*nodes), live.dump("vdb")
    env, text = live.apply("alongside", {
        "device": "/dev/vdb", "layout": "alongside", "table": live.table("vdb"),
        "swap": "partition", "swap_size_gib": 2, "hibernate": True})
    assert "No existing partition is deleted or formatted." in text
    assert env["SAMURAI_ESP_SHARED"] == "0" and env["SAMURAI_ROOT_FSTYPE"] == "btrfs"
    assert env["SAMURAI_WINDOWS_ESP"] == live.pid("vdb", 1)
    assert env["SAMURAI_LUKS_UUID"] and env["SAMURAI_RESUME_LUKS_UUID"]
    mounts = live.mounts()
    for wanted in ("/mnt btrfs /dev/mapper/samurai-root[/@]", "/mnt/.snapshots btrfs",
                   "/mnt/home btrfs", "/mnt/boot vfat /dev/vdb5"):
        assert wanted in mounts, mounts
    assert "fmask=0077" in mounts
    fstab, crypttab = live.finish("alongside")
    assert f"/dev/mapper/luks-{env['SAMURAI_RESUME_LUKS_UUID']} none swap" in fstab
    assert crypttab == ""
    # the same passphrase opens root and swap (one prompt at boot)
    for number in (6, 7):
        live.sh(f"printf '%s' '{PASSPHRASE}' | cryptsetup open --test-passphrase --key-file - "
                f"/dev/vdb{number}")
    assert live.partition_sums(*nodes) == before
    after = live.dump("vdb")
    assert {k: after[k] for k in entries} == entries and len(after) == len(entries) + 3
    assert "no-auto" in live.out("sfdisk --dump /dev/vdb") or "GUID:63" in live.out(
        "sfdisk --dump /dev/vdb")


def test_alongside_by_shrinking_ntfs_keeps_every_file(live):
    live.make("vdc", [(1, "100M", inv.ESP_TYPE, "mkfs.fat -F32"),
                      (2, "38G", inv.WINDOWS_DATA_TYPE, "mkfs.ntfs -Q -F"),
                      (3, "600M", inv.WINDOWS_RECOVERY_TYPE, "mkfs.ntfs -Q -F")])
    live.files("/dev/vdc1", "vfat", {"EFI/Microsoft/Boot/bootmgfw.efi": 900})
    live.files("/dev/vdc2", "ntfs3", {"Windows/system.bin": 300000, "Users/me/a.txt": 10})
    files = live.sums("/dev/vdc2", "ntfs3")
    untouched = live.partition_sums("/dev/vdc1", "/dev/vdc3")
    entries = live.dump("vdc")
    env, text = live.apply("shrink", {
        "device": "/dev/vdc", "layout": "alongside", "table": live.table("vdc"),
        "shrink": live.pid("vdc", 2), "shrink_to_gib": 8, "filesystem": "ext4",
        "encryption": False, "swap": "file", "swap_size_gib": 2})
    assert "SHRINK" in text
    assert env["SAMURAI_ROOT_FSTYPE"] == "ext4" and env["SAMURAI_ENCRYPT"] == "0"
    live.sh("swapon /mnt/swapfile && swapoff /mnt/swapfile")
    fstab, _ = live.finish("shrink")
    assert "/swapfile none swap" in fstab
    assert live.partition_sums("/dev/vdc1", "/dev/vdc3") == untouched
    after = live.dump("vdc")
    shrunk = live.pid("vdc", 2)
    assert {k: after[k] for k in entries if k != shrunk} == {
        k: v for k, v in entries.items() if k != shrunk}
    assert int(live.out("blockdev --getsize64 /dev/vdc2")) == 8 * inv.GIB
    live.sh("ntfsresize --info --force /dev/vdc2")
    assert live.sums("/dev/vdc2", "ntfs3") == files


# ------------------------------------------------------------------ manual
def test_manual_shared_esp_resize_delete_keep_home(live):
    live.make("vdd", [
        (1, "2G", inv.ESP_TYPE, "mkfs.fat -F32"),
        (2, "10G", inv.LINUX_TYPE, "mkfs.ext4 -q -F"),      # shrunk
        (3, "2G", inv.LINUX_TYPE, "mkfs.ext4 -q -F"),       # kept as /home
        (4, "1G", inv.LINUX_TYPE, "mkfs.ext4 -q -F"),       # grown
        (5, "24G", inv.LINUX_TYPE, "mkfs.ext4 -q -F"),      # deleted
        (6, "1G", inv.LINUX_TYPE, "mkfs.ext4 -q -F")])      # not named: must not change
    live.files("/dev/vdd1", "vfat", {"EFI/ubuntu/grubx64.efi": 1500,
                                     "EFI/BOOT/BOOTX64.EFI": 900})
    for node, name in (("vdd2", "kept.bin"), ("vdd3", "alex/diary.txt"), ("vdd4", "g.bin")):
        live.files(f"/dev/{node}", "ext4", {name: 20000})
    foreign = live.sums("/dev/vdd1", "vfat")
    files = {n: live.sums(f"/dev/vdd{n}", "ext4") for n in (2, 3, 4)}
    precious = live.partition_sums("/dev/vdd6")
    entries = live.dump("vdd")
    env, _ = live.apply("manual", {
        "device": "/dev/vdd", "layout": "manual", "table": live.table("vdd"), "swap": "file",
        "swap_size_gib": 1, "partitions": [
            {"action": "keep", "partuuid": live.pid("vdd", 1), "mount": "/boot"},
            {"action": "resize", "partuuid": live.pid("vdd", 2), "size_mib": 4096},
            {"action": "keep", "partuuid": live.pid("vdd", 3), "mount": "/home"},
            {"action": "delete", "partuuid": live.pid("vdd", 5)},
            {"action": "resize", "partuuid": live.pid("vdd", 4), "size_mib": 2048},
            {"action": "create", "mount": "/", "filesystem": "xfs", "size_mib": 20480,
             "encrypt": True},
        ]})
    assert env["SAMURAI_ESP_SHARED"] == "1" and env["SAMURAI_ESP_PARTNUM"] == "1"
    mounts = live.mounts()
    for wanted in ("/mnt xfs /dev/mapper/samurai-root", "/mnt/home ext4 /dev/vdd3",
                   "/mnt/boot vfat /dev/vdd1"):
        assert wanted in mounts, mounts
    assert "root=" in live.out("cat /mnt/boot/EFI/samurai/install-owner")
    live.sh("swapon /mnt/swapfile && swapoff /mnt/swapfile")
    live.finish("manual")
    assert live.partition_sums("/dev/vdd6") == precious
    after = live.dump("vdd")
    assert live.pid("vdd", 5) not in after
    for number in (1, 3, 6):
        assert after[live.pid("vdd", number)] == entries[live.pid("vdd", number)]
    for number, mib in ((2, 4096), (4, 2048)):
        old, new = entries[live.pid("vdd", number)], after[live.pid("vdd", number)]
        assert old.split("size=")[0] == new.split("size=")[0]          # same start
        assert f"size= {mib * 2048}," in new or f"size={mib * 2048}," in new, new
    for node in (2, 3, 4):
        live.sh(f"e2fsck -f -n /dev/vdd{node}")
        assert live.sums(f"/dev/vdd{node}", "ext4") == files[node]
    assert live.sums("/dev/vdd1", "vfat", skip="EFI/samurai") == foreign


def test_manual_encrypted_home_random_swap_and_second_disk(live):
    live.make("vdf", [(1, "2G", inv.LINUX_TYPE, "mkfs.ext4 -q -F"),
                      (2, "1G", inv.LINUX_TYPE, "mkfs.ext4 -q -F")])
    live.files("/dev/vdf1", "ext4", {"media/film.mkv": 30000})
    kept = live.sums("/dev/vdf1", "ext4")
    other = live.partition_sums("/dev/vdf2")
    env, _ = live.apply("data", {
        "device": "/dev/vde", "layout": "manual", "table": live.table("vde"),
        "swap": "partition", "partitions": [
            {"action": "create", "mount": "/boot", "filesystem": "fat32", "size_mib": 1024},
            {"action": "create", "mount": "swap", "filesystem": "swap", "size_mib": 1024,
             "encrypt": True},
            {"action": "create", "mount": "/home", "filesystem": "btrfs", "size_mib": 4096,
             "encrypt": True},
            {"action": "create", "filesystem": "unformatted", "size_mib": 100},
            {"action": "create", "mount": "/", "filesystem": "btrfs", "size_mib": 0,
             "encrypt": True},
            {"action": "keep", "partuuid": live.pid("vdf", 1), "mount": "/mnt/data"},
        ]})
    mounts = live.mounts()
    for wanted in ("/mnt/home btrfs /dev/mapper/samurai-home", "/mnt/mnt/data ext4 /dev/vdf1"):
        assert wanted in mounts, mounts
    assert "[/@home]" not in mounts
    fstab, crypttab = live.finish("data")
    assert "/dev/mapper/samurai-swap none swap" in fstab
    assert "samurai-swap PARTUUID=" in crypttab and "/dev/urandom swap" in crypttab
    assert "samurai-home UUID=" in crypttab
    assert env["SAMURAI_RESUME_LUKS_UUID"] == ""
    assert live.sums("/dev/vdf1", "ext4") == kept
    assert live.partition_sums("/dev/vdf2") == other


@pytest.mark.parametrize("filesystem, swap", [("ext4", "partition"), ("xfs", "none"),
                                              ("btrfs", "file")])
def test_erase_variants(live, filesystem, swap):
    live.make("vdg", [(1, "1G", inv.LINUX_TYPE, "mkfs.ext4 -q -F")])
    disk = {"device": "/dev/vdg", "layout": "erase", "filesystem": filesystem, "swap": swap}
    if swap != "none":
        disk["swap_size_gib"] = 2
    if swap == "file":
        disk["hibernate"] = True
    env, _ = live.apply(f"erase-{filesystem}", disk)
    assert env["SAMURAI_ROOT_FSTYPE"] == filesystem
    assert f"/mnt {filesystem} /dev/mapper/samurai-root" in live.mounts()
    if swap == "file":
        assert "/mnt/swap btrfs" in live.mounts()
        live.sh("swapon /mnt/swap/swapfile && swapoff /mnt/swap/swapfile && "
                "btrfs inspect-internal map-swapfile -r /mnt/swap/swapfile")
    fstab, crypttab = live.finish(f"erase-{filesystem}")
    assert ("swap" in fstab) == (swap != "none")
    assert ("samurai-swap" in crypttab) == (swap == "partition")
    assert live.out("lsblk -rno FSTYPE /dev/vdg1").split() == ["vfat"]


# ------------------------------------------------------------------ refusals
def refused(live: Guest, name: str, disk: dict, message: str, nodes: list[str],
            bootloader: str = "limine") -> None:
    device = disk["device"]
    state = (f"sfdisk --dump {device}; sha256sum {' '.join(nodes)}; "
             f"head -c 2M {device} | sha256sum")
    before = live.out(f"sync; {state}")
    code, out = live.check(name, disk, bootloader)
    assert code != 0 and message in out, f"{name}: expected {message!r}, got {code}:\n{out}"
    assert live.out(f"sync; {state}") == before, f"{name} changed the disk"


def test_refusals_write_nothing(live):
    live.make("vdh", [(1, "2G", inv.ESP_TYPE, "mkfs.fat -F32"),
                      (2, "3G", inv.WINDOWS_DATA_TYPE, "mkfs.ntfs -Q -F"),
                      (3, "2G", inv.LINUX_TYPE, "mkfs.ext4 -q -F")])
    live.files("/dev/vdh1", "vfat", {"vmlinuz-linux": 100, "EFI/ubuntu/shimx64.efi": 100})
    live.files("/dev/vdh3", "ext4", {"big.bin": 900000})
    nodes = ["/dev/vdh1", "/dev/vdh2", "/dev/vdh3"]
    table = live.table("vdh")
    base = {"device": "/dev/vdh", "layout": "alongside", "table": table}
    refused(live, "stale", {**base, "table": "0" * 32}, "review it again", nodes)
    refused(live, "conflict", {**base, "esp": live.pid("vdh", 1)}, "vmlinuz-linux", nodes)
    refused(live, "sdboot", {**base, "esp": live.pid("vdh", 1)}, "cannot share", nodes,
            bootloader="systemd-boot")
    manual = {"device": "/dev/vdh", "layout": "manual", "table": table}
    root = {"action": "create", "mount": "/", "filesystem": "ext4", "size_mib": 0,
            "encrypt": True}
    esp = {"action": "create", "mount": "/boot", "filesystem": "fat32", "size_mib": 1024}
    refused(live, "format-esp", {**manual, "partitions": [
        {"action": "format", "partuuid": live.pid("vdh", 1), "mount": "/boot",
         "filesystem": "fat32"}, root]}, "boot loader of ubuntu", nodes)
    refused(live, "too-full", {**manual, "partitions": [
        esp, root, {"action": "resize", "partuuid": live.pid("vdh", 3), "size_mib": 1024}]},
        "holds too much", nodes)
    # a mounted partition: the disk is in use
    live.sh("mkdir -p /tmp/busy && mount -o ro,noload /dev/vdh3 /tmp/busy")
    try:
        refused(live, "mounted", {"device": "/dev/vdh", "layout": "erase"}, "in use", nodes[:2])
    finally:
        live.sh("umount /tmp/busy")
    # hibernated Windows is never resized
    live.sh("mkdir -p /tmp/h && mount -t ntfs3 /dev/vdh2 /tmp/h && "
            "{ printf 'hibr'; head -c 4092 /dev/zero; } > /tmp/h/hiberfil.sys && umount /tmp/h")
    refused(live, "hibernated", {**manual, "table": live.table("vdh"), "partitions": [
        esp, root, {"action": "resize", "partuuid": live.pid("vdh", 2), "size_mib": 1536}]},
        "hibernated", nodes)
    # an MBR disk can only be erased
    live.sh("printf 'label: dos\\n\\nsize=1G\\n' | sfdisk --quiet --wipe always /dev/vdf "
            "&& udevadm settle")
    refused(live, "mbr", {"device": "/dev/vdf", "layout": "alongside",
                          "table": live.table("vdf")}, "MBR", ["/dev/vdf1"])
    # the live medium itself is not a target
    code, out = live.check("medium", {"device": "/dev/sr0", "layout": "erase"})
    assert code != 0, out


if __name__ == "__main__":
    sys.exit(pytest.main([str(pathlib.Path(__file__))]))
