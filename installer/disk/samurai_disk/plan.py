"""Intent + inventory -> explicit operations (ADR-0012). Changes nothing.

Erase and alongside are shorthands: both become the same partition requests as manual mode,
then one set of rules turns those into operations. The graphical wizard, the terminal wizard
and the root engine all plan here, so what is reviewed is what runs.
"""
from __future__ import annotations

import uuid
from dataclasses import dataclass, field
from typing import Callable

from . import request as req
from .inventory import (ESP_TYPE, GIB, HOME_TYPE, LINUX_TYPE, MIB, MSR_TYPE, ROOT_TYPE, SWAP_TYPE,
                        TYPE_NAMES, Disk, Inventory, Partition, format_size)

ESP_NEW_MIB = 2048         # spec 06: kernels of every installed version live on the ESP
ESP_MIN_MIB = 1024
ROOT_MIN_GIB = 12
ROOT_RECOMMENDED_GIB = 40
SHARED_ESP_BOOTLOADERS = ("limine", "grub")
RESIZABLE = ("ext4", "ntfs")


class PlanError(ValueError):
    """The request cannot be carried out on this machine; the message says why."""


@dataclass(frozen=True)
class Context:
    kernels: tuple[str, ...] = ("linux",)
    bootloader: str = "limine"
    memory_mib: int = 0        # 0 = unknown


@dataclass(frozen=True)
class Resize:
    part: Partition
    size: int                  # new size in bytes


@dataclass(frozen=True)
class New:
    partuuid: str
    start: int
    size: int
    parttype: str
    name: str


@dataclass(frozen=True)
class Retype:
    part: Partition
    parttype: str
    name: str


@dataclass(frozen=True)
class Volume:
    """A partition the new system formats or mounts."""
    partuuid: str
    mount: str                 # "" = formatted but not mounted
    filesystem: str            # what it holds afterwards ("unformatted" = left alone)
    format: bool
    encrypt: bool = False
    random_key: bool = False   # swap with a new key at every start (no hibernation)
    new: bool = False
    size: int = 0

    @property
    def mapper(self) -> str:
        if not self.encrypt:
            return ""
        slug = "root" if self.mount == "/" else self.mount.strip("/").replace("/", "-")
        return f"samurai-{slug}"


@dataclass
class Plan:
    request: req.DiskRequest
    disk: Disk
    wipe: bool = False
    new_table: bool = False    # a blank disk: a partition table is created first
    shrink: list[Resize] = field(default_factory=list)
    delete: list[Partition] = field(default_factory=list)
    grow: list[Resize] = field(default_factory=list)
    create: list[New] = field(default_factory=list)
    retype: list[Retype] = field(default_factory=list)
    volumes: list[Volume] = field(default_factory=list)
    shared_esp: bool = False
    swap_file_gib: int = 0
    lost: list[Partition] = field(default_factory=list)  # their present contents are gone
    destroys: list[str] = field(default_factory=list)   # data that is lost, for people
    changes: list[str] = field(default_factory=list)    # everything else that is written
    keeps: list[str] = field(default_factory=list)
    warnings: list[str] = field(default_factory=list)
    disabled: list[str] = field(default_factory=list)   # features this choice switches off
    incomplete: str = ""       # drafts only: what is still missing

    @property
    def root(self) -> Volume | None:
        return next((v for v in self.volumes if v.mount == "/"), None)

    @property
    def boot(self) -> Volume | None:
        return next((v for v in self.volumes if v.mount == "/boot"), None)

    @property
    def needs_passphrase(self) -> bool:
        return not self.request.auto_unlock_keyfile and any(
            v.encrypt and not v.random_key for v in self.volumes)

    @property
    def changes_table(self) -> bool:
        return bool(self.wipe or self.new_table or self.shrink or self.delete or self.grow or self.create
                    or self.retype)

    def destroyed_uuids(self) -> set[str]:
        """Partitions whose present contents do not survive."""
        return {p.partuuid for p in self.lost}

    def text(self) -> str:
        """The confirmation summary, the same in both installers."""
        lines = [f"Target disk: {self.disk.path}  {format_size(self.disk.size)}  "
                 f"{self.disk.model or 'unknown model'}"]
        for title, rows in (("DATA THAT WILL BE LOST", self.destroys),
                            ("Other changes", self.changes), ("Not touched", self.keeps),
                            ("Warnings", self.warnings),
                            ("Switched off by these choices", self.disabled)):
            if rows:
                lines.append(f"{title}:")
                lines.extend(f"  - {row}" for row in rows)
        if not self.destroys:
            lines.insert(1, "No existing partition is deleted or formatted.")
        return "\n".join(lines)


def _align_up(value: int) -> int:
    return (value + MIB - 1) // MIB * MIB


def _align_down(value: int) -> int:
    return value // MIB * MIB


def usable_range(disk: Disk) -> tuple[int, int]:
    """First and last byte offset partitions may use: 1 MiB stays free at both ends for
    the partition table (the engine also checks the table's own limits)."""
    return MIB, _align_down(disk.size - MIB)


def free_regions(disk: Disk, spans: list[tuple[int, int]]) -> list[tuple[int, int]]:
    """Aligned (start, size) gaps between the (start, end) spans."""
    first, last = usable_range(disk)
    regions, cursor = [], first
    for start, end in [*sorted(spans), (last, last)]:
        low, high = _align_up(cursor), _align_down(min(start, last))
        if high - low >= MIB:
            regions.append((low, high - low))
        cursor = max(cursor, end)
    return regions


def disk_free_regions(disk: Disk) -> list[tuple[int, int]]:
    if disk.table_type != "gpt" and not blank(disk):
        return []
    return free_regions(disk, [(p.start, p.end) for p in disk.partitions])


def blank(disk: Disk) -> bool:
    """No partition table, partition or file system: a new table loses nothing."""
    return not (disk.table_type or disk.partitions or disk.fstype or disk.holders)


def _check_target(request: req.DiskRequest, inventory: Inventory) -> Disk:
    disk = inventory.disk(request.device)
    if disk is None:
        raise PlanError(f"{request.device} is not a disk of this computer")
    if disk.blocked:
        raise PlanError(disk.blocked)
    if request.table and request.table != disk.fingerprint():
        raise PlanError(f"{disk.path} is not as it was when this layout was reviewed "
                        "(partitions or file systems changed): review it again")
    if request.layout != "erase" and disk.table_type != "gpt" and not blank(disk):
        what = {"dos": "an MBR (legacy) partition table", "": "no partition table"}.get(
            disk.table_type, f"a {disk.table_type} partition table")
        raise PlanError(f"{disk.path} has {what}: {request.layout} installs need GPT. "
                        "Erasing the whole disk creates one")
    return disk


def _lookup(partuuid: str, inventory: Inventory) -> tuple[Disk, Partition]:
    found = inventory.find(partuuid)
    if not found:
        raise PlanError(f"no partition with UUID {partuuid} on this computer")
    if len(found) > 1:
        paths = ", ".join(p.path for _, p in found)
        raise PlanError(f"{paths} share one partition UUID (a cloned disk): detach one")
    disk, partition = found[0]
    if disk.live:
        raise PlanError(f"{partition.path} is on the medium you booted from")
    if disk.readonly:
        raise PlanError(f"{partition.path} is on a read-only disk")
    if partition.busy:
        raise PlanError(partition.busy)
    return disk, partition


def _whole_disk(request: req.DiskRequest, disk: Disk) -> list[req.PartitionRequest]:
    first, last = usable_range(disk)
    esp = ESP_NEW_MIB * MIB
    swap = request.swap_size_gib * GIB if request.swap == "partition" else 0
    root = last - first - esp - swap
    if root < ROOT_MIN_GIB * GIB:
        raise PlanError(f"{disk.path} is too small: the root partition would get "
                        f"{format_size(max(root, 0))}, at least {ROOT_MIN_GIB} GiB is needed")
    return _guided(request, first, esp, root, swap)


def _guided(request: req.DiskRequest, start: int, esp: int, root: int,
            swap: int) -> list[req.PartitionRequest]:
    """ESP, root and swap one after the other from ``start`` (bytes)."""
    out = []
    if esp:
        out.append(req.PartitionRequest("create", mount="/boot", filesystem="fat32",
                                        start_mib=start // MIB, size_mib=esp // MIB))
    out.append(req.PartitionRequest(
        "create", mount="/", filesystem=request.filesystem, start_mib=(start + esp) // MIB,
        size_mib=root // MIB, encrypt=request.encryption))
    if swap:
        out.append(req.PartitionRequest(
            "create", mount="swap", filesystem="swap", start_mib=(start + esp + root) // MIB,
            size_mib=swap // MIB, encrypt=request.encryption))
    return out


def _alongside(request: req.DiskRequest, disk: Disk,
               inventory: Inventory) -> list[req.PartitionRequest]:
    out: list[req.PartitionRequest] = []
    spans = {p.partuuid: (p.start, p.end) for p in disk.partitions}
    if request.shrink:
        owner, part = _lookup(request.shrink, inventory)
        if owner.path != disk.path:
            raise PlanError(f"{part.path} is not on {disk.path}")
        new_size = request.shrink_to_gib * GIB
        if new_size >= part.size:
            raise PlanError(f"{part.path} is {format_size(part.size)}: shrinking it to "
                            f"{request.shrink_to_gib} GiB frees nothing")
        spans[part.partuuid] = (part.start, part.start + new_size)
        out.append(req.PartitionRequest("resize", partuuid=part.partuuid,
                                        size_mib=new_size // MIB))
    regions = free_regions(disk, list(spans.values()))
    if request.start_mib:
        wanted = request.start_mib * MIB
        regions = [r for r in regions if r[0] <= wanted < r[0] + r[1]]
        if not regions:
            raise PlanError("the chosen free region does not exist on this disk")
    elif request.shrink:
        # the space the shrink makes, plus whatever free space follows it
        end = spans[request.shrink][1]
        regions = [r for r in regions if r[0] >= _align_down(end)][:1]
    if not regions:
        raise PlanError(f"{disk.path} has no free space: shrink a partition, delete one in "
                        "manual mode, or erase the disk")
    start, available = max(regions, key=lambda r: r[1])
    if request.size_gib:
        if request.size_gib * GIB > available:
            raise PlanError(f"only {format_size(available)} is free there, "
                            f"{request.size_gib} GiB was asked for")
        available = request.size_gib * GIB
    esp = ESP_NEW_MIB * MIB if request.esp == "new" else 0
    swap = request.swap_size_gib * GIB if request.swap == "partition" else 0
    root = _align_down(available - esp - swap)
    if root < ROOT_MIN_GIB * GIB:
        extra = " plus a new 2 GiB boot partition" if esp else ""
        raise PlanError(f"not enough free space: {format_size(available)} is free, at least "
                        f"{ROOT_MIN_GIB} GiB for the system{extra} is needed")
    if request.esp != "new":
        out.append(req.PartitionRequest("keep", partuuid=request.esp, mount="/boot"))
    return out + _guided(request, start, esp, root, swap)


def _esp_from_root(request: req.DiskRequest, disk: Disk, inventory: Inventory,
                   entries: list[req.PartitionRequest]) -> list[req.PartitionRequest]:
    """Where a migration's new boot partition comes from when there is no swap partition to
    replace. Decided from the disk as it is, so a run that was cut off can be repeated:
    an earlier attempt's partition is formatted again, free space is used as it is, and only
    otherwise is the old system's btrfs partition shrunk from its end."""
    root = next(e for e in entries if e.mount == "/")
    boot = next((e for e in entries if e.mount == "/boot" and e.action == "create"), None)
    if boot is None or not boot.size_mib:
        raise PlanError("disk.esp_from_root needs a new boot partition of a fixed size")
    owner, part = _lookup(root.partuuid, inventory)
    if owner.path != disk.path:
        raise PlanError(f"{part.path} is not on {disk.path}")
    size = boot.size_mib * MIB
    ours = next((p for p in disk.partitions
                 if p.esp and p.partlabel == "esp" and p.size == size
                 and p.start >= part.end and p.start - part.end < MIB), None)
    if ours:
        return [e for e in entries if e is not boot] + [req.PartitionRequest(
            "format", partuuid=ours.partuuid, mount="/boot", filesystem="fat32")]
    spans = [(p.start, p.end) for p in disk.partitions]
    if any(length >= size for _, length in free_regions(disk, spans)):
        return entries
    if part.fstype != "btrfs":
        raise PlanError(f"{part.path} holds {part.fstype or 'no known file system'}: only a "
                        "btrfs partition can give room for the boot partition")
    end = min(part.end, usable_range(disk)[1])
    new_size = _align_down(_align_down(end) - size - part.start)
    if new_size <= 0:
        raise PlanError(f"{part.path} is too small to give room for a boot partition")
    return entries + [req.PartitionRequest("resize", partuuid=part.partuuid,
                                           size_mib=new_size // MIB)]


def _type_for(mount: str) -> str:
    return {"/": ROOT_TYPE, "/boot": ESP_TYPE, "swap": SWAP_TYPE, "/home": HOME_TYPE}.get(
        mount, LINUX_TYPE)


def _name_for(mount: str) -> str:
    if mount == "/boot":
        return "esp"
    if not mount:
        return "data"
    return "samurai-" + ("root" if mount == "/" else mount.strip("/").replace("/", "-"))


class _Builder:
    def __init__(self, plan: Plan, inventory: Inventory, new_uuid: Callable[[], str]):
        self.plan, self.inventory, self.new_uuid = plan, inventory, new_uuid
        # what stays on the target disk: partuuid -> [start, end]
        self.spans = ({} if plan.wipe else
                      {p.partuuid: [p.start, p.end] for p in plan.disk.partitions})

    def on_target(self, partuuid: str) -> Partition:
        disk, part = _lookup(partuuid, self.inventory)
        if disk.path != self.plan.disk.path:
            raise PlanError(f"{part.path} is not on {self.plan.disk.path}: partitions are only "
                            "deleted, resized or created on the target disk")
        return part

    def delete(self, entry: req.PartitionRequest) -> None:
        part = self.on_target(entry.partuuid)
        self.plan.delete.append(part)
        self.plan.lost.append(part)
        del self.spans[part.partuuid]
        self.plan.destroys.append(f"DELETE  {part.describe()}")

    def resize(self, entry: req.PartitionRequest) -> None:
        part = self.on_target(entry.partuuid)
        size = entry.size_mib * MIB
        if part.fstype == "BitLocker":
            raise PlanError(f"{part.path} is encrypted with BitLocker: shrink it from Windows "
                            "(Disk Management), then install into the free space")
        allowed = RESIZABLE
        if (self.plan.request.esp_from_root and part.partuuid in
                {e.partuuid for e in self.plan.request.partitions if e.mount == "/"}
                and size < part.size):
            allowed = (*RESIZABLE, "btrfs")     # only the migration's own shrink
        if part.fstype not in allowed:
            raise PlanError(f"{part.path} holds {part.fstype or 'no known file system'}: only "
                            "ext4 and NTFS can be resized here")
        if size == _align_down(part.size):
            raise PlanError(f"{part.path} already has that size")
        if size < part.size:
            if size < GIB:
                raise PlanError(f"{part.path}: the new size is too small")
            self.plan.shrink.append(Resize(part, size))
            self.spans[part.partuuid][1] = part.start + size
        else:
            self.plan.grow.append(Resize(part, size))
        verb = "SHRINK" if size < part.size else "GROW  "
        self.plan.changes.append(f"{verb}  {part.describe()}  to {format_size(size)} "
                                 "(its files are kept; have a backup)")

    def check_growth(self) -> None:
        """Growing may only take space that is free after every deletion and shrink."""
        _, last = usable_range(self.plan.disk)
        for item in self.plan.grow:
            end = item.part.start + item.size
            others = [span[0] for uid, span in self.spans.items()
                      if uid != item.part.partuuid and span[0] >= item.part.start]
            limit = min([*others, last])
            if end > limit:
                raise PlanError(f"{item.part.path} can grow to at most "
                                f"{format_size(limit - item.part.start)}: the space after it "
                                "is not free")
            self.spans[item.part.partuuid][1] = end

    def create(self, entries: list[req.PartitionRequest]) -> None:
        # fixed sizes first, so that "the rest" never swallows their space
        for entry in sorted(entries, key=lambda e: (e.size_mib == 0, e.start_mib == 0)):
            regions = free_regions(self.plan.disk, [(s, e) for s, e in self.spans.values()])
            wanted = entry.size_mib * MIB
            what = entry.mount or entry.filesystem
            if entry.start_mib:
                start = entry.start_mib * MIB
                region = next((r for r in regions if r[0] <= start < r[0] + r[1]), None)
                if region is None:
                    raise PlanError(f"the new {what} partition would start inside another one")
                room = region[0] + region[1] - start
            elif wanted:
                region = next((r for r in regions if r[1] >= wanted), None)
                start, room = region if region else (0, 0)
            else:
                start, room = max(regions, key=lambda r: r[1], default=(0, 0))
            size = wanted or room
            if size > room or size < MIB:
                raise PlanError(f"not enough free space for the new {what} partition"
                                + (f" ({format_size(wanted)})" if wanted else ""))
            new = New(self.new_uuid(), start, size, _type_for(entry.mount), _name_for(entry.mount))
            self.plan.create.append(new)
            self.spans[new.partuuid] = [start, start + size]
            self.volume(entry, new.partuuid, size, new=True)
            kind = "unformatted" if entry.filesystem == "unformatted" else entry.filesystem
            self.plan.changes.append(
                f"CREATE  {format_size(size)} {kind}{' (encrypted)' if entry.encrypt else ''}"
                + (f" for {entry.mount}" if entry.mount not in ("", "swap") else ""))

    def volume(self, entry: req.PartitionRequest, partuuid: str, size: int, new: bool,
               present: str = "") -> None:
        formats = entry.action in ("create", "format") and entry.filesystem != "unformatted"
        filesystem = entry.filesystem if entry.action in ("create", "format") else present
        random_key = (entry.mount == "swap" and entry.encrypt
                      and not self.plan.request.hibernate)
        self.plan.volumes.append(Volume(
            partuuid=partuuid, mount=entry.mount, filesystem=filesystem, format=formats,
            encrypt=entry.encrypt, random_key=random_key, new=new, size=size))

    def format(self, entry: req.PartitionRequest) -> None:
        disk, part = _lookup(entry.partuuid, self.inventory)
        # the system goes to the reviewed (fingerprinted) disk
        if entry.mount == "/" and disk.path != self.plan.disk.path:
            raise PlanError(f"{part.path} is not on {self.plan.disk.path}: the root partition "
                            "must be on the target disk (choose its disk as the target)")
        self.plan.lost.append(part)
        self.volume(entry, part.partuuid, part.size, new=False)
        if disk.path == self.plan.disk.path:
            wanted = _type_for(entry.mount)
            name = _name_for(entry.mount) if entry.mount == "/" else part.partlabel
            if part.parttype != wanted or part.partlabel != name:
                self.plan.retype.append(Retype(part, wanted, name))
        lock = ", encrypted" if entry.encrypt else ""
        use = f" for {entry.mount}" if entry.mount else ""
        self.plan.destroys.append(f"FORMAT  {part.describe()}  as {entry.filesystem}{lock}{use}")

    def keep(self, entry: req.PartitionRequest) -> None:
        resized = next((r for r in [*self.plan.shrink, *self.plan.grow]
                        if r.part.partuuid == entry.partuuid), None)
        if not entry.mount:
            return
        _, part = _lookup(entry.partuuid, self.inventory)
        fstype = {"vfat": "fat32"}.get(part.fstype, part.fstype)
        if fstype == "crypto_LUKS":
            raise PlanError(f"{part.path} is an encrypted (LUKS) volume: the installer cannot "
                            "mount existing ones. Leave it without a mount point and add it "
                            "after the install, or format it")
        allowed = req.mount_filesystems(entry.mount)
        if fstype not in allowed:
            raise PlanError(f"{part.path} cannot be mounted at {entry.mount} as it is: it holds "
                            f"{part.fstype or 'no file system'}, "
                            f"{' or '.join(allowed)} is needed")
        if entry.mount == "/boot" and not part.esp:
            raise PlanError(f"{part.path} is not an EFI system partition: /boot must be one")
        self.volume(entry, part.partuuid, resized.size if resized else part.size, new=False,
                    present=fstype)
        self.plan.changes.append(f"USE     {part.describe()}  as {entry.mount} "
                                 "(not formatted)")


def _check_result(plan: Plan, context: Context) -> None:
    root, boot = plan.root, plan.boot
    assert root is not None and boot is not None
    if root.size < ROOT_MIN_GIB * GIB:
        raise PlanError(f"the root partition is {format_size(root.size)}: at least "
                        f"{ROOT_MIN_GIB} GiB is needed")
    needed = ROOT_MIN_GIB + plan.swap_file_gib
    if root.size < needed * GIB:
        raise PlanError(f"a {plan.swap_file_gib} GiB swap file needs a root partition of at "
                        f"least {needed} GiB")
    if root.size < ROOT_RECOMMENDED_GIB * GIB:
        plan.warnings.append(f"The root partition is smaller than the recommended "
                             f"{ROOT_RECOMMENDED_GIB} GiB.")
    if boot.size < ESP_MIN_MIB * MIB:
        raise PlanError(f"the boot partition is {format_size(boot.size)}: kernels live there, at "
                        f"least {ESP_MIN_MIB} MiB is needed. Create a new EFI system partition "
                        "and leave the small one alone")
    for volume in plan.volumes:
        if volume.mount == "swap" and volume.size < GIB:
            raise PlanError("a swap partition needs at least 1 GiB")
    if plan.shared_esp and context.bootloader not in SHARED_ESP_BOOTLOADERS:
        raise PlanError(f"{context.bootloader} cannot share an existing boot partition: use "
                        "Limine or GRUB, or create a new EFI system partition")


def _describe_features(plan: Plan, context: Context) -> None:
    request, root = plan.request, plan.root
    assert root is not None
    if root.filesystem != "btrfs":
        plan.disabled.append(f"Snapshots and rollback (the root file system is {root.filesystem}, "
                             "not btrfs): no “samurai snap”, no rollback after a bad update")
    if not request.encryption:
        plan.disabled.append("Disk encryption: anyone holding the disk can read it")
    if request.swap == "none":
        plan.disabled.append("Swap, also compressed memory (zram): programs are killed when "
                             "memory runs out")
    if not request.zram:
        plan.disabled.append("Compressed memory swap (zram): only the disk swap is used")
    if not request.hibernate:
        why = ("no swap partition or file" if request.swap in ("zram", "none")
               else "not switched on")
        plan.disabled.append(f"Hibernation ({why})")
    if plan.shared_esp:
        plan.disabled.append("Secure Boot setup (the boot partition is shared with another system)")
        plan.warnings.append("The existing boot partition is checked before anything is written: "
                             "the install stops if it is too full or holds another Linux's "
                             "kernels.")
    if context.bootloader != "limine":
        plan.disabled.append(f"Secure Boot setup (it is built for Limine installs, not "
                             f"{context.bootloader})")
    if request.hibernate:
        swap_gib = (request.swap_size_gib if request.swap == "file" else
                    next((v.size // GIB for v in plan.volumes if v.mount == "swap"), 0))
        if context.memory_mib and swap_gib * 1024 < context.memory_mib:
            plan.warnings.append(f"The swap area ({swap_gib} GiB) is smaller than the memory "
                                 f"({context.memory_mib / 1024:.0f} GiB): hibernation can fail "
                                 "when much memory is in use.")
        plan.warnings.append("Hibernation depends on the hardware and graphics driver: test it "
                             "before relying on it.")


def _describe_risks(plan: Plan) -> None:
    gone, lost = plan.destroyed_uuids(), plan.lost
    if any(p.fstype in ("ntfs", "BitLocker") or p.parttype == MSR_TYPE for p in lost):
        plan.warnings.append("A Windows partition is deleted, formatted or erased: Windows and "
                             "the files on it will be gone.")
    if any(p.esp for p in lost):
        plan.warnings.append("An EFI system partition is deleted, formatted or erased: systems "
                             "that boot from it stop starting.")
    resized = [*plan.shrink, *plan.grow]
    if any(r.part.fstype == "ntfs" for r in resized):
        plan.warnings.append("Before resizing Windows: shut it down completely (turn Fast "
                             "Startup off, do not hibernate) and have your BitLocker recovery "
                             "key and a backup.")
    if any(p.fstype == "BitLocker" and p.partuuid not in gone for p in plan.disk.partitions):
        plan.warnings.append("This disk has BitLocker volumes: have the recovery key; Windows "
                             "may ask for it after the boot setup changes.")


def _describe_kept_files(plan: Plan) -> None:
    if any(v.mount == "/home" and not v.format for v in plan.volumes):
        plan.warnings.append(
            "The files in the kept /home stay. A folder named like your new user becomes "
            "that user's home as it is, with its old settings.")


def _describe_windows(plan: Plan, inventory: Inventory, context: Context) -> None:
    """Windows stays somewhere on this computer: what dual booting means."""
    gone = plan.destroyed_uuids()
    if not any(p.parttype == MSR_TYPE or p.fstype == "BitLocker"
               for d in inventory.disks if not d.live
               for p in d.partitions if p.partuuid not in gone):
        return
    plan.warnings.append(
        "Windows stays. It is added to the boot menu; if BitLocker asks for the recovery key "
        "there, start Windows from the computer's firmware boot menu instead. Turn Fast "
        "Startup off in Windows before sharing files between the two.")
    if context.bootloader == "limine":
        plan.disabled.append("Secure Boot setup while the boot menu lists Windows (remove "
                             "that entry first; Windows then starts from the firmware menu)")


def build(table: object, inventory: Inventory, context: Context,
          new_uuid: Callable[[], str] = lambda: str(uuid.uuid4()), draft: bool = False) -> Plan:
    """The plan for a profile's ``[disk]`` table, or :class:`PlanError` /
    :class:`request.RequestError`. A ``draft`` (the manual editor) may be incomplete: the
    plan then says what is missing and must not be applied."""
    request = req.parse(table, draft=draft)
    disk = _check_target(request, inventory)
    if request.layout == "erase":
        entries = _whole_disk(request, disk)
    elif request.layout == "alongside":
        entries = _alongside(request, disk, inventory)
    else:
        entries = list(request.partitions)
    reused = ""
    if request.layout == "migrate" and request.esp_from_root:
        entries = _esp_from_root(request, disk, inventory, entries)
        reused = next((e.partuuid for e in entries if e.action == "format"), "")
    plan = Plan(request=request, disk=disk, wipe=request.layout == "erase")
    plan.new_table = not plan.wipe and blank(disk)
    if plan.new_table:
        plan.changes.append(f"CREATE  a new GPT partition table on {disk.path} (it is blank)")
    if plan.wipe:
        plan.destroys.append(f"ERASE   the whole disk {disk.path} "
                             f"({format_size(disk.size)}, {disk.model or 'unknown model'})")
        plan.destroys.extend(f"lost: {p.describe()}" for p in disk.partitions)
        plan.lost.extend(disk.partitions)
        if disk.fstype:
            plan.destroys.append(f"lost: the {disk.fstype} file system on the whole disk")
    builder = _Builder(plan, inventory, new_uuid)

    by_action: dict[str, list[req.PartitionRequest]] = {a: [] for a in req.ACTIONS}
    for entry in entries:
        by_action[entry.action].append(entry)
    for entry in by_action["delete"]:
        builder.delete(entry)
    for entry in by_action["resize"]:
        builder.resize(entry)
    builder.check_growth()
    for entry in by_action["format"]:
        builder.format(entry)
    for entry in [*by_action["keep"], *by_action["resize"]]:
        builder.keep(entry)
    builder.create(by_action["create"])
    if request.layout == "migrate":
        root = plan.root
        if root is None or root.partuuid not in {p.partuuid for p in disk.partitions}:
            raise PlanError("the old system's partition must be on the target disk")
        if root.filesystem != "btrfs":
            raise PlanError("migration keeps a btrfs partition: this root holds "
                            f"{root.filesystem}; reinstall with a migration bundle instead")
        lost = {p.partuuid for p in plan.lost}
        allowed = set(request.may_destroy) | ({reused} if reused else set())
        if lost != allowed:
            unlisted = sorted(lost - allowed)
            raise PlanError("migration refuses to touch partitions the answers do not list: "
                            + (", ".join(p.path for p in plan.lost if p.partuuid in unlisted)
                               or "the listed ones are not changed by this plan"))
        if any(v.format and not v.new and v.partuuid != reused for v in plan.volumes):
            raise PlanError("migration never formats an existing partition")
        if plan.shrink:
            plan.warnings.append(
                "The old system's partition is made smaller at its end, by the size of the new boot partition (file system "
                "first, checked before and after) and a new boot partition is created there; "
                "the old boot partition is not touched. Back up first, keep the power on.")
        plan.changes.append("SNAPSHOT the old root and every kept subvolume read-only first "
                            "(@migrate-safety*, no extra space on btrfs)")
        plan.changes.append(f"RENAME  the old system's subvolumes to {request.old_prefix}* "
                            "(kept, nothing deleted)")
        plan.changes.append("CREATE  Samurai's subvolumes (@, @log, @cache, ...) beside them")

    plan.volumes.sort(key=lambda v: (v.mount != "/", v.mount.count("/"), v.mount))
    plan.create.sort(key=lambda n: n.start)
    plan.swap_file_gib = request.swap_size_gib if request.swap == "file" else 0
    if plan.swap_file_gib:
        plan.changes.append(f"CREATE  a {plan.swap_file_gib} GiB swap file")
    plan.incomplete = req.incomplete(request)
    if not plan.incomplete:
        boot = plan.boot
        assert boot is not None
        plan.shared_esp = not boot.format
        try:
            _check_result(plan, context)
        except PlanError as e:
            if not draft:
                raise
            plan.incomplete = str(e)
        _describe_features(plan, context)
    _describe_risks(plan)
    _describe_windows(plan, inventory, context)
    _describe_kept_files(plan)
    if not plan.wipe:
        touched = ({p.partuuid for p in plan.delete}
                   | {r.part.partuuid for r in [*plan.shrink, *plan.grow]}
                   | {v.partuuid for v in plan.volumes})
        plan.keeps = [p.describe() for p in disk.partitions if p.partuuid not in touched]
    others = [d.path for d in inventory.disks if d.path != disk.path and not d.live
              and not any(p.partuuid in {v.partuuid for v in plan.volumes} for p in d.partitions)]
    if others:
        plan.keeps.append(f"Other disks: {', '.join(others)}")
    plan.keeps.extend(f"subvolume {sub} mounted at {mount}"
                      for sub, mount in request.keep_subvolumes)
    return plan


# ------------------------------------------------------------------ layout preview
def _segment(start: int, size: int, state: str, **extra: object) -> dict:
    return {"start": start, "size": size, "size_text": format_size(size), "state": state,
            "path": "", "partuuid": "", "filesystem": "", "mount": "", "label": "",
            "type": "", **extra}


def _with_free(disk: Disk, parts: list[dict]) -> list[dict]:
    spans = [(s["start"], s["start"] + s["size"]) for s in parts]
    gaps = [_segment(start, size, "free") for start, size in free_regions(disk, spans)]
    return sorted([*parts, *gaps], key=lambda s: s["start"])


def _present(part: Partition) -> dict:
    return _segment(part.start, part.size, "kept", path=part.path, partuuid=part.partuuid,
                    filesystem=part.fstype, label=part.label or part.partlabel,
                    type=TYPE_NAMES.get(part.parttype, ""))


def current_layout(disk: Disk) -> list[dict]:
    return _with_free(disk, [_present(p) for p in disk.partitions])


def planned_layout(plan: Plan) -> list[dict]:
    """The target disk as it will be."""
    volumes = {v.partuuid: v for v in plan.volumes}
    deleted = {p.partuuid for p in plan.delete}
    sizes = {r.part.partuuid: (r.size, "shrunk" if r.size < r.part.size else "grown")
             for r in [*plan.shrink, *plan.grow]}
    parts = []
    for part in ([] if plan.wipe else plan.disk.partitions):
        if part.partuuid in deleted:
            continue
        segment = _present(part)
        if part.partuuid in sizes:
            segment["size"], segment["state"] = sizes[part.partuuid]
            segment["size_text"] = format_size(segment["size"])
        volume = volumes.get(part.partuuid)
        if volume:
            segment["mount"] = volume.mount
            if volume.format:
                segment.update(state="format", filesystem=volume.filesystem)
        parts.append(segment)
    for new in plan.create:
        volume = volumes[new.partuuid]
        parts.append(_segment(new.start, new.size, "new", partuuid=new.partuuid,
                              filesystem=volume.filesystem, mount=volume.mount,
                              label=new.name, type=TYPE_NAMES.get(new.parttype, "")))
    return _with_free(plan.disk, parts)
