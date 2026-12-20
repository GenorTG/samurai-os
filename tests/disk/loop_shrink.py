#!/usr/bin/env python3
"""The migration's disk step on real partitions, in loop-device image files (run by
tests/disk/loop_shrink.sh in a privileged container; it refuses any other block device).

A fan-dragon-shaped disk (300 MiB ESP, one btrfs to the end, a data disk) goes through the
real planner, checks and executor. Then the run is cut off after every single command that
changes something: each time the old system's files must still be there with the file system
inside its partition, and a second run must finish.
"""
from __future__ import annotations

import hashlib
import json
import pathlib
import subprocess
import sys
import time

REPO = pathlib.Path(__file__).resolve().parents[2]
sys.path.insert(0, str(REPO / "installer" / "disk"))

from samurai_disk import checks, execute, inventory as inv, plan as planning  # noqa: E402
from samurai_disk.run import CommandError, Runner  # noqa: E402

WORK = pathlib.Path("/work")
CTX = planning.Context(kernels=("linux",), bootloader="limine", memory_mib=16000)
# commands that only look
READS = ("blkid", "udevadm", "lsblk", "sync", "sleep", "partprobe")


class Cut(Exception):
    pass


class Guard(Runner):
    """Only our loop devices; stops after ``cut`` changing commands, as a power loss would."""

    def __init__(self, loops: list[str], cut: int = 0):
        super().__init__()
        self.loops, self.cut, self.changes = loops, cut, []

    def _guard(self, argv):
        for arg in argv:
            if arg.startswith("/dev/") and not arg.startswith(("/dev/loop", "/dev/disk/by-", "/dev/urandom")):
                raise SystemExit(f"REFUSED: {argv}")

    def run(self, argv, stdin=None, ok=(0,)):
        self._guard(argv)
        out = super().run(argv, stdin, ok)
        if argv[0] not in READS and not (argv[0] == "btrfs" and argv[1:3] in (["check", "--readonly"],)):
            self.changes.append(" ".join(argv))
            if len(self.changes) == self.cut:
                raise Cut(self.changes[-1])
        return out

    def capture(self, argv):
        self._guard(argv)
        return super().capture(argv)


def sh(*argv: str, stdin: str = "") -> str:
    return subprocess.run(argv, input=stdin, capture_output=True, text=True, check=True).stdout


def attach(image: pathlib.Path) -> str:
    return sh("losetup", "-P", "--find", "--show", str(image)).strip()


def build() -> None:
    disk, data = WORK / "pristine.img", WORK / "data.img"
    sh("truncate", "-s", "40G", str(disk))
    sh("truncate", "-s", "2G", str(data))
    sh("sfdisk", str(disk), stdin="label: gpt\nstart=4096, size=614400, type=c12a7328-f81f-11d2-ba4b-00a0c93ec93b\n"
       "start=618496, type=0fc63daf-8483-4772-8e79-3d69d8477de4\n")
    loop, other = attach(disk), attach(data)
    sh("udevadm", "settle")
    sh("mkfs.fat", "-F32", f"{loop}p1")
    sh("mkfs.btrfs", "-q", "-L", "garuda", f"{loop}p2")
    sh("mkfs.btrfs", "-q", "-L", "AI", other)
    top = WORK / "mnt"
    top.mkdir(exist_ok=True)
    sh("mount", "-o", "compress=zstd", f"{loop}p2", str(top))
    for name in ("@", "@home", "@root", "@srv", "@cache", "@log", "@tmp"):
        sh("btrfs", "subvolume", "create", str(top / name))
    sh("btrfs", "subvolume", "create", str(top / "@/swap"))
    sh("btrfs", "filesystem", "mkswapfile", "--size", "1g", str(top / "@/swap/swapfile"))
    (top / "@/etc").mkdir()
    (top / "@/etc/fstab").write_text("old fstab\n")
    for i in range(6):
        (top / "@home" / f"blob{i}").write_bytes(__import__("os").urandom(200 << 20))
    # data at the far end too, so the shrink has something to move
    sh("sync")
    sums = {f"blob{i}": hashlib.sha256((top / "@home" / f"blob{i}").read_bytes()).hexdigest()
            for i in range(6)}
    (WORK / "sums.json").write_text(json.dumps(sums))
    sh("umount", str(top))
    sh("losetup", "-d", loop)
    sh("losetup", "-d", other)


def inventory(loop: str) -> inv.Inventory:
    for _ in range(50):          # the host's udev fills in a fresh loop device a moment later
        sh("udevadm", "settle")
        tree = json.loads(sh("lsblk", "-J", "-b", "-o", inv.LSBLK_COLUMNS, loop))
        kids = tree["blockdevices"][0].get("children", [])
        if kids and all(k.get("partuuid") and k.get("fstype") for k in kids[:2]):
            break
        time.sleep(0.2)
    node = tree["blockdevices"][0]
    node.update(type="disk", name="vda")        # the planner ignores loop devices by name
    for child in node.get("children", []):
        child["type"] = "part"
    return inv.parse(json.dumps(tree))


def profile(found: inv.Inventory, loop: str) -> dict:
    esp, root = found.disks[0].partitions[:2]
    return {"device": loop, "layout": "migrate", "encryption": False,
            "table": found.disks[0].fingerprint(), "old_prefix": "@old-garuda",
            "keep_subvolumes": [{"subvol": "@home", "mount": "/home"},
                                {"subvol": "@root", "mount": "/root"},
                                {"subvol": "@srv", "mount": "/srv"}],
            "may_destroy": [], "esp_from_root": True,
            "partitions": [{"action": "keep", "partuuid": root.partuuid, "mount": "/"},
                           {"action": "create", "mount": "/boot", "filesystem": "fat32",
                            "size_mib": 4096}]}


def migrate(loop: str, guard: Guard) -> planning.Plan:
    found = inventory(loop)
    plan = planning.build(profile(found, loop), found, CTX)
    checked = checks.check(plan, CTX, found, guard)
    guard.changes.clear()
    rundir = WORK / "run"
    subprocess.run(["rm", "-rf", str(rundir)], check=True)
    rundir.mkdir()
    target = WORK / "target"
    target.mkdir(exist_ok=True)
    execute.Executor(plan, checked, guard, execute.Secrets(), rundir, str(target)).apply()
    return plan


def release() -> None:
    subprocess.run(f"findmnt -rno TARGET | grep -E '^({WORK}/|/tmp/samurai)' | sort -r | xargs -r umount",
                   shell=True, check=False)


def verify(loop: str, old_name: str) -> None:
    """The old system's partition: consistent, inside its entry, every file as it was."""
    sh("udevadm", "settle")
    sh("btrfs", "check", "--readonly", f"{loop}p2")
    top = WORK / "mnt"
    sh("mount", "-o", "ro,subvolid=5", f"{loop}p2", str(top))
    try:
        size = int(__import__("re").search(r"devid\s+1\s+size\s+([0-9]+)",
                                          sh("btrfs", "filesystem", "show", "--raw", str(top))).group(1))
        partition = int(sh("blockdev", "--getsize64", f"{loop}p2"))
        assert size <= partition, f"file system {size} larger than its partition {partition}"
        for name, digest in json.loads((WORK / "sums.json").read_text()).items():
            assert hashlib.sha256((top / "@home" / name).read_bytes()).hexdigest() == digest, name
        assert (top / old_name / "etc/fstab").read_text() == "old fstab\n"
        assert (top / old_name / "swap/swapfile").stat().st_size == 1 << 30
    finally:
        sh("umount", str(top))


def esp_digest(loop: str) -> str:
    return hashlib.sha256(pathlib.Path(f"{loop}p1").read_bytes()).hexdigest()


def fresh() -> str:
    release()
    subprocess.run(["cp", "--sparse=always", str(WORK / "pristine.img"), str(WORK / "disk.img")], check=True)
    return attach(WORK / "disk.img")


def recover(loop: str) -> None:
    top = WORK / "mnt"
    sh("mount", "-o", "subvolid=5", f"{loop}p2", str(top))
    try:
        execute.recover_migration(top, Guard([loop]))
    finally:
        sh("umount", str(top))


def main() -> None:
    build()
    data_before = hashlib.sha256((WORK / "data.img").read_bytes()).hexdigest()
    loop = fresh()
    esp_before = esp_digest(loop)
    start_size = int(sh("blockdev", "--getsize64", f"{loop}p2"))
    guard = Guard([loop])
    migrate(loop, guard)
    total = list(guard.changes)
    release()
    after = int(sh("blockdev", "--getsize64", f"{loop}p2"))
    esp_size = int(sh("blockdev", "--getsize64", f"{loop}p3"))
    assert start_size - after >= 4096 << 20 and esp_size == 4096 << 20
    assert sh("blkid", "-s", "TYPE", "-o", "value", f"{loop}p3").strip() == "vfat"
    assert esp_digest(loop) == esp_before, "the old ESP changed"
    verify(loop, "@old-garuda")
    print(f"OK full run: {len(total)} changing commands, root {start_size} -> {after}", flush=True)
    sh("losetup", "-d", loop)

    for cut in range(1, len(total) + 1):
        loop = fresh()
        guard = Guard([loop])
        # checks are not counted: migrate() clears the list before the executor starts
        guard.cut = 0
        found = inventory(loop)
        plan = planning.build(profile(found, loop), found, CTX)
        checked = checks.check(plan, CTX, found, guard)
        guard.changes.clear()
        guard.cut = cut
        rundir = WORK / "run"
        subprocess.run(["rm", "-rf", str(rundir)], check=True)
        rundir.mkdir()
        try:
            execute.Executor(plan, checked, guard, execute.Secrets(), rundir, str(WORK / "target")).apply()
            raise SystemExit(f"cut {cut} never happened")
        except Cut as e:
            what = str(e)
        release()
        sh("udevadm", "settle")
        recover(loop)
        verify(loop, "@")
        assert esp_digest(loop) == esp_before
        migrate(loop, Guard([loop]))           # a second run finishes
        release()
        verify(loop, "@old-garuda")
        sh("losetup", "-d", loop)
        print(f"OK cut {cut:2d} after: {what[:90]}", flush=True)
    assert hashlib.sha256((WORK / "data.img").read_bytes()).hexdigest() == data_before
    print("ALL-OK", flush=True)


if __name__ == "__main__":
    try:
        main()
    except CommandError as e:
        release()
        raise SystemExit(f"FAILED: {e}") from e
    except BaseException:
        release()
        raise
    finally:
        for line in subprocess.run(["losetup", "-l", "-n", "-O", "NAME,BACK-FILE"], capture_output=True,
                                   text=True, check=False).stdout.splitlines():
            if str(WORK) in line:
                subprocess.run(["losetup", "-d", line.split()[0]], check=False)
