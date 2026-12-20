"""Root-only checks that look at the disk and inside file systems. Everything here is
read-only and runs before the first write (ADR-0012 safety contract, line 1)."""
from __future__ import annotations

import json
import os
import pathlib
import re
import shutil
from dataclasses import dataclass, field
from typing import Callable

from .inventory import MIB, Inventory, Partition, format_size
from .plan import Context, Plan, PlanError, Resize
from .run import CommandError, Runner

SHARED_ESP_FREE_MIB = 768
# the marker a Samurai install leaves on a shared boot partition
OWNER_FILE = "EFI/samurai/install-owner"
WINDOWS_LOADER = "EFI/Microsoft/Boot/bootmgfw.efi"
# directories of EFI/ that formatting may take with it: ours and the fallback path
OWN_EFI_DIRS = ("boot", "samurai", "samuraios")


@dataclass
class CheckResult:
    windows_esps: list[str] = field(default_factory=list)     # PARTUUIDs holding Windows' loader
    stale_files: list[str] = field(default_factory=list)      # of a replaced install, on the ESP
    table: dict = field(default_factory=dict)                 # sfdisk's view before any change


def boot_files(context: Context) -> list[str]:
    """Paths (relative to a shared ESP) the install writes outside EFI/samurai."""
    files = []
    for kernel in context.kernels:
        files += [f"vmlinuz-{kernel}", f"initramfs-{kernel}.img",
                  f"initramfs-{kernel}-fallback.img"]
    files += ["amd-ucode.img", "intel-ucode.img"]
    if context.bootloader == "limine":
        # every place Limine searches: another file there would shadow ours or be replaced
        files += ["limine.conf", "limine/limine.conf", "boot/limine.conf",
                  "boot/limine/limine.conf"]
    if context.bootloader == "grub":
        files += ["grub", "EFI/SamuraiOS"]
    return files


def required_tools(plan: Plan) -> list[str]:
    tools = ["sfdisk", "wipefs", "partprobe", "udevadm", "blkid", "mount", "umount"]
    mkfs = {"fat32": "mkfs.fat", "btrfs": "mkfs.btrfs", "ext4": "mkfs.ext4", "xfs": "mkfs.xfs",
            "swap": "mkswap"}
    tools += sorted({mkfs[v.filesystem] for v in plan.volumes if v.format})
    if any(v.filesystem == "btrfs" for v in plan.volumes):
        tools.append("btrfs")
    if any(v.encrypt for v in plan.volumes):
        tools.append("cryptsetup")
    for resize in [*plan.shrink, *plan.grow]:
        if resize.part.fstype == "btrfs":
            tools.append("btrfs")
            continue
        tools += (["e2fsck", "resize2fs", "dumpe2fs"] if resize.part.fstype == "ext4"
                  else ["ntfsresize"])
    if plan.swap_file_gib:
        tools += ["mkswap"]
    return sorted(set(tools))


def read_table(runner: Runner, disk: str) -> dict:
    try:
        return json.loads(runner.capture(["sfdisk", "--json", disk]))["partitiontable"]
    except (ValueError, KeyError) as e:
        raise PlanError(f"cannot read the partition table of {disk}: {e}") from e


def check_table(plan: Plan, runner: Runner) -> dict:
    """sfdisk must agree with the reviewed layout, and every new or grown region must lie
    inside the area the table itself allows."""
    if plan.wipe or plan.new_table:
        return {}
    table = read_table(runner, plan.disk.path)
    if table.get("label") != "gpt":
        raise PlanError(f"{plan.disk.path} is not a GPT disk")
    sector = int(table.get("sectorsize", plan.disk.sector_size))
    # the device name too: entries are changed by number, so the numbers must agree
    present = {str(p.get("uuid", "")).lower():
               (str(p.get("node", "")), int(p["start"]) * sector, int(p["size"]) * sector)
               for p in table.get("partitions", [])}
    known = {p.partuuid: (p.path, p.start, p.size) for p in plan.disk.partitions}
    if present != known:
        raise PlanError(f"the partition table of {plan.disk.path} does not match what the "
                        "system reports: reboot the installer and review the layout again")
    low = int(table["firstlba"]) * sector
    high = (int(table["lastlba"]) + 1) * sector
    spans = [(n.start, n.start + n.size) for n in plan.create]
    spans += [(r.part.start, r.part.start + r.size) for r in plan.grow]
    for start, end in spans:
        if start < low or end > high:
            raise PlanError(
                f"{plan.disk.path}: the partition table only allows {format_size(low)} to "
                f"{format_size(high)} (a disk copied to a larger one keeps the old limit). "
                "Repair the table first (“sgdisk -e” moves its backup to the end)")
    return table


def _exists(root: pathlib.Path, relative: str) -> bool:
    """FAT ignores case, so compare that way even on a case sensitive test tree."""
    current = root
    for part in relative.split("/"):
        try:
            names = {name.lower(): name for name in os.listdir(current)}
        except OSError:
            return False
        if part.lower() not in names:
            return False
        current = current / names[part.lower()]
    return True


def foreign_loaders(root: pathlib.Path) -> list[str]:
    """Names under EFI/ that belong to another system."""
    efi = next((root / n for n in _list(root) if n.lower() == "efi"), None)
    if efi is None:
        return []
    return sorted(n for n in _list(efi) if n.lower() not in OWN_EFI_DIRS and (efi / n).is_dir())


def _list(path: pathlib.Path) -> list[str]:
    try:
        return os.listdir(path)
    except OSError:
        return []


def _owner(root: pathlib.Path) -> str:
    """Root PARTUUID of the Samurai install that last used this boot partition."""
    try:
        text = (root / OWNER_FILE).read_text(errors="replace")
    except OSError:
        return ""
    match = re.search(r"(?m)^root=([0-9a-f-]{36})$", text)
    return match.group(1) if match else ""


def inspect_shared_esp(root: pathlib.Path, free_bytes: int, context: Context, plan: Plan,
                       inventory: Inventory) -> list[str]:
    """Refuse a boot partition we cannot use without touching others; returns the files of a
    replaced Samurai install that may be removed."""
    boot = plan.boot
    assert boot is not None
    conflicts = [f for f in boot_files(context) if _exists(root, f)]
    owner = _owner(root)
    # leftovers are ours only when the install that wrote them is gone or being replaced
    replaced = bool(owner) and (owner in plan.destroyed_uuids() or not inventory.find(owner))
    stale: list[str] = []
    if _exists(root, "EFI/samurai") and owner and not replaced:
        raise PlanError("the boot partition belongs to another Samurai OS install that this "
                        "layout keeps: create a new EFI system partition instead")
    if conflicts:
        if not replaced:
            raise PlanError(
                "the existing boot partition already has " + ", ".join(conflicts[:5])
                + " (another system's files): create a new EFI system partition instead")
        stale = conflicts
    reclaim = sum((root / f).stat().st_size for f in stale if (root / f).is_file())
    if free_bytes + reclaim < SHARED_ESP_FREE_MIB * MIB:
        raise PlanError(f"the existing boot partition has {format_size(free_bytes)} free, "
                        f"{SHARED_ESP_FREE_MIB} MiB is needed: create a new EFI system partition")
    return stale


def _esp_partitions(inventory: Inventory) -> list[Partition]:
    return [p for d in inventory.disks if not d.live for p in d.partitions
            if p.esp and p.fstype == "vfat"]


def check_esps(plan: Plan, context: Context, inventory: Inventory, runner: Runner,
               result: CheckResult) -> None:
    boot = plan.boot
    assert boot is not None
    gone = plan.destroyed_uuids()
    formatted = {v.partuuid for v in plan.volumes if v.format and not v.new}
    for part in _esp_partitions(inventory):
        if part.mounts:
            continue
        needed = part.partuuid in formatted or part.partuuid == boot.partuuid
        try:
            mounted = runner.read_only_mount(part.path, "vfat")
            root = mounted.__enter__()
        except CommandError as e:
            if needed:
                raise PlanError(f"cannot read the boot partition {part.path}: {e}") from e
            runner.log(f"{part.path} cannot be read; it is left alone")
            continue
        try:
            if part.partuuid not in gone and _exists(root, WINDOWS_LOADER):
                result.windows_esps.append(part.partuuid)
            # formatting must never be the quiet way to destroy another system's loader;
            # deleting the partition or erasing the disk says it out loud in the summary
            if part.partuuid in formatted:
                others = foreign_loaders(root)
                if others:
                    raise PlanError(
                        f"{part.path} holds the boot loader of {', '.join(others)}: keep it "
                        "(without formatting), or delete it explicitly if you mean to")
            if plan.shared_esp and part.partuuid == boot.partuuid:
                stat = os.statvfs(root)
                result.stale_files = inspect_shared_esp(
                    root, stat.f_bavail * stat.f_frsize, context, plan, inventory)
        finally:
            mounted.__exit__(None, None, None)


def _ext4_minimum(runner: Runner, node: str) -> int:
    estimate = runner.run(["resize2fs", "-P", node])
    header = runner.run(["dumpe2fs", "-h", node])
    blocks = re.search(r"minimum size of the filesystem:\s*([0-9]+)", estimate)
    block = re.search(r"(?m)^Block size:\s*([0-9]+)", header)
    if not blocks or not block:
        raise PlanError(f"cannot work out how small {node} can become")
    return int(blocks.group(1)) * int(block.group(1))


def windows_hibernated(root: pathlib.Path) -> bool:
    for name in _list(root):
        if name.lower() == "hiberfil.sys":
            with (root / name).open("rb") as handle:
                return handle.read(4).lower() in (b"hibr", b"wake", b"rstr")
    return False


# room that must stay free after a btrfs shrink, beyond the space taken away
BTRFS_SHRINK_SPARE = 10 * 1024 * MIB


def _check_btrfs_shrink(item: Resize, runner: Runner) -> None:
    node, gone = item.part.path, item.part.size - item.size
    runner.run(["btrfs", "check", "--readonly", node])
    with runner.read_only_mount(node, "btrfs") as root:
        show = runner.run(["btrfs", "filesystem", "show", "--raw", str(root)])
        if not re.search(r"Total devices 1\b", show):
            raise PlanError(f"{node} is part of a file system over several devices: it cannot "
                            "be shrunk here")
        runner.run(["btrfs", "device", "stats", "--check", str(root)])
        usage = runner.run(["btrfs", "filesystem", "usage", "-b", str(root)])
    free = re.search(r"Free \(estimated\):\s+[0-9]+\s+\(min: ([0-9]+)\)", usage)
    if not free:
        raise PlanError(f"cannot read how much space is free on {node}")
    if int(free.group(1)) < gone + BTRFS_SHRINK_SPARE:
        raise PlanError(f"{node} has only {format_size(int(free.group(1)))} free: at least "
                        f"{format_size(gone + BTRFS_SHRINK_SPARE)} is needed to shrink it "
                        "safely. Free up space in the old system first; nothing was changed")


def check_resize(item: Resize, runner: Runner) -> None:
    node, shrink = item.part.path, item.size < item.part.size
    margin = 512 * MIB
    try:
        if item.part.fstype == "btrfs":
            _check_btrfs_shrink(item, runner)
            return
        if item.part.fstype == "ext4":
            runner.run(["e2fsck", "-f", "-n", node])
            if shrink and item.size < _ext4_minimum(runner, node) + margin:
                raise PlanError(f"{node} holds too much to become {format_size(item.size)}")
            return
        with runner.read_only_mount(node, "ntfs3") as root:
            if windows_hibernated(root):
                raise PlanError(f"Windows on {node} is hibernated or was shut down with Fast "
                                "Startup: start it, shut it down completely, then try again")
        info = runner.run(["ntfsresize", "--info", node])
        if shrink:
            smallest = re.search(r"resize at ([0-9]+) bytes", info)
            if not smallest:
                raise PlanError(f"cannot work out how small {node} can become")
            if item.size < int(smallest.group(1)) + margin:
                raise PlanError(f"{node} holds too much to become {format_size(item.size)}")
            runner.run(["ntfsresize", "--no-action", "--size", str(item.size), node])
    except CommandError as e:
        raise PlanError(f"{node} cannot be resized safely (check it first: chkdsk in Windows, "
                        f"or e2fsck): {e}") from e


def exclusive(path: str) -> None:
    """The kernel's own answer to "is anything using this device?": an exclusive open
    fails for mounts, swap, device-mapper and RAID holders and for members of a mounted
    multi-device btrfs, which no mount list shows."""
    os.close(os.open(path, os.O_RDONLY | os.O_EXCL))


def check_unused(plan: Plan, inventory: Inventory,
                 probe: Callable[[str], None] = exclusive) -> None:
    uuids = {v.partuuid for v in plan.volumes if not v.new}
    uuids |= {p.partuuid for p in plan.lost}
    uuids |= {r.part.partuuid for r in [*plan.shrink, *plan.grow]}
    paths = sorted({p.path for d in inventory.disks for p in d.partitions
                    if p.partuuid in uuids})
    if plan.changes_table:
        paths.append(plan.disk.path)       # busy if any of its partitions is
    for path in paths:
        try:
            probe(path)
        except OSError as e:
            raise PlanError(f"{path} is in use or cannot be opened ({e.strerror}): close "
                            "what uses it and try again") from e


def check(plan: Plan, context: Context, inventory: Inventory, runner: Runner) -> CheckResult:
    missing = [tool for tool in required_tools(plan) if shutil.which(tool) is None]
    if missing:
        raise PlanError(f"this live system lacks: {', '.join(missing)}")
    check_unused(plan, inventory)
    result = CheckResult(table=check_table(plan, runner))
    check_esps(plan, context, inventory, runner, result)
    for item in [*plan.shrink, *plan.grow]:
        check_resize(item, runner)
    return result
