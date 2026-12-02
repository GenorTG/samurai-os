"""What the machine's disks hold, from ``lsblk`` (readable without root), and a fingerprint
that binds a reviewed plan to exactly that state."""
from __future__ import annotations

import hashlib
import json
import re
import subprocess
from dataclasses import dataclass

MIB = 1024 ** 2
GIB = 1024 ** 3
SECTOR = 512               # lsblk and sysfs count partition starts in 512-byte units
LIVE_MOUNT = "/run/archiso/bootmnt"
LSBLK_COLUMNS = ("NAME,PATH,SIZE,TYPE,MODEL,SERIAL,WWN,TRAN,RM,RO,PTTYPE,PTUUID,LOG-SEC,START,"
                 "PARTTYPE,PARTUUID,PARTLABEL,FSTYPE,LABEL,UUID,MOUNTPOINTS")

ESP_TYPE = "c12a7328-f81f-11d2-ba4b-00a0c93ec93b"
ROOT_TYPE = "4f68bce3-e8cd-4db1-96e7-fbcaf984b709"      # Linux root (x86-64)
HOME_TYPE = "933ac7e1-2eb4-4f13-b844-0e14e2aef915"
SWAP_TYPE = "0657fd6d-a4ab-43c4-84e5-0933c84b4f4f"
LINUX_TYPE = "0fc63daf-8483-4772-8e79-3d69d8477de4"
MSR_TYPE = "e3c9e316-0b5c-4db8-817d-f92df00215ae"
WINDOWS_DATA_TYPE = "ebd0a0a2-b9e5-4433-87c0-68b6b72699c7"
WINDOWS_RECOVERY_TYPE = "de94bba4-06d1-4d40-a16a-bfd50179d6ac"
TYPE_NAMES = {
    ESP_TYPE: "EFI system", ROOT_TYPE: "Linux root", HOME_TYPE: "Linux home",
    SWAP_TYPE: "Linux swap", LINUX_TYPE: "Linux data", MSR_TYPE: "Microsoft reserved",
    WINDOWS_DATA_TYPE: "Windows data", WINDOWS_RECOVERY_TYPE: "Windows recovery",
}
IGNORED_DISKS = ("zram", "fd", "ram", "nbd", "loop", "sr")


@dataclass(frozen=True)
class Partition:
    path: str
    number: int
    start: int                 # bytes
    size: int                  # bytes
    partuuid: str = ""
    parttype: str = ""         # GPT type GUID, lower case
    partlabel: str = ""
    fstype: str = ""
    label: str = ""
    uuid: str = ""
    mounts: tuple[str, ...] = ()
    holders: tuple[str, ...] = ()   # open mappings on top (LUKS, LVM, RAID)

    @property
    def end(self) -> int:
        return self.start + self.size

    @property
    def esp(self) -> bool:
        return self.parttype == ESP_TYPE

    @property
    def busy(self) -> str:
        if self.mounts:
            return f"{self.path} is in use (mounted: {', '.join(self.mounts[:3])})"
        if self.holders:
            return f"{self.path} is in use (opened as {', '.join(self.holders[:3])})"
        return ""

    def describe(self) -> str:
        """One line a person can recognise the partition by."""
        what = {"crypto_LUKS": "encrypted (LUKS)", "BitLocker": "BitLocker", "vfat": "FAT",
                "ntfs": "NTFS", "": "unformatted"}.get(self.fstype, self.fstype)
        text = f"{self.path}  {format_size(self.size)}  {what}"
        name = self.label or self.partlabel
        if name:
            text += f"  “{name}”"
        if self.parttype in TYPE_NAMES:
            text += f"  [{TYPE_NAMES[self.parttype]}]"
        return text


@dataclass(frozen=True)
class Disk:
    path: str
    size: int
    model: str = ""
    serial: str = ""
    transport: str = ""
    removable: bool = False
    readonly: bool = False
    table_type: str = ""       # "gpt", "dos" or "" (blank or a bare file system)
    table_uuid: str = ""
    sector_size: int = 512
    fstype: str = ""           # a file system on the whole disk
    mounts: tuple[str, ...] = ()
    holders: tuple[str, ...] = ()
    live: bool = False         # the medium this live system booted from
    partitions: tuple[Partition, ...] = ()

    @property
    def blocked(self) -> str:
        """Why this disk's table may not be changed ("" = it may)."""
        if self.live:
            return f"{self.path} is the medium you booted from"
        if self.readonly:
            return f"{self.path} is read-only"
        if self.mounts or self.holders:
            return f"{self.path} is in use ({', '.join([*self.mounts, *self.holders][:3])})"
        for partition in self.partitions:
            if partition.busy:
                return partition.busy
        return ""

    def fingerprint(self) -> str:
        """Changes whenever anything a reviewed plan relies on changes. The device name is
        left out on purpose: names move between boots."""
        facts = [self.size, self.serial, self.table_type, self.table_uuid, self.fstype,
                 sorted([p.partuuid, p.start, p.size, p.parttype, p.fstype, p.uuid]
                        for p in self.partitions)]
        return hashlib.sha256(json.dumps(facts, separators=(",", ":")).encode()).hexdigest()[:32]


@dataclass(frozen=True)
class Inventory:
    disks: tuple[Disk, ...] = ()

    def disk(self, path: str) -> Disk | None:
        return next((d for d in self.disks if d.path == path), None)

    def find(self, partuuid: str) -> list[tuple[Disk, Partition]]:
        """Every partition with this UUID (more than one means cloned disks)."""
        return [(d, p) for d in self.disks for p in d.partitions if p.partuuid == partuuid]


def format_size(size: int) -> str:
    value = float(size)
    for unit in ("B", "KiB", "MiB", "GiB"):
        if value < 1024:
            return f"{value:.0f} {unit}" if unit in ("B", "KiB", "MiB") else f"{value:.1f} {unit}"
        value /= 1024
    return f"{value:.1f} TiB"


def _walk(node: dict) -> list[dict]:
    out = [node]
    for child in node.get("children", []) or []:
        out.extend(_walk(child))
    return out


def _mounts(node: dict) -> tuple[str, ...]:
    return tuple(m for m in (node.get("mountpoints") or []) if m)


def _text(node: dict, key: str) -> str:
    return str(node.get(key) or "").strip()


def _partition(node: dict) -> Partition:
    below = _walk(node)[1:]
    path = _text(node, "path")
    number = re.search(r"([0-9]+)$", path)
    return Partition(
        path=path, number=int(number.group(1)) if number else 0,
        start=int(node.get("start") or 0) * SECTOR, size=int(node.get("size") or 0),
        partuuid=_text(node, "partuuid").lower(), parttype=_text(node, "parttype").lower(),
        partlabel=_text(node, "partlabel"), fstype=_text(node, "fstype"),
        label=_text(node, "label"), uuid=_text(node, "uuid"),
        mounts=tuple(m for member in [node, *below] for m in _mounts(member)),
        holders=tuple(_text(member, "path") for member in below))


def parse(lsblk_json: str, live_source: str = "") -> Inventory:
    """The inventory in ``lsblk -J -b -o LSBLK_COLUMNS``. Unreadable input means no disks."""
    try:
        tree = json.loads(lsblk_json)["blockdevices"]
    except (ValueError, KeyError, TypeError):
        return Inventory()
    disks = []
    for node in tree:
        if node.get("type") != "disk" or _text(node, "name").startswith(IGNORED_DISKS):
            continue
        size = int(node.get("size") or 0)
        if size <= 0:
            continue
        children = node.get("children", []) or []
        partitions = tuple(sorted((_partition(c) for c in children if c.get("type") == "part"),
                                  key=lambda p: p.start))
        paths = {_text(member, "path") for member in _walk(node)}
        disks.append(Disk(
            path=_text(node, "path"), size=size, model=_text(node, "model"),
            serial=_text(node, "wwn") or _text(node, "serial"), transport=_text(node, "tran"),
            removable=bool(node.get("rm")), readonly=bool(node.get("ro")),
            table_type=_text(node, "pttype"), table_uuid=_text(node, "ptuuid").lower(),
            sector_size=int(node.get("log-sec") or 512), fstype=_text(node, "fstype"),
            mounts=_mounts(node),
            holders=tuple(_text(c, "path") for c in children if c.get("type") != "part"),
            live=bool(live_source) and live_source in paths, partitions=partitions))
    return Inventory(tuple(disks))


def _run(argv: list[str]) -> str:
    try:
        return subprocess.run(argv, capture_output=True, text=True, timeout=60, check=True).stdout
    except (OSError, subprocess.SubprocessError):
        return ""


def probe_json() -> tuple[str, str]:
    """(lsblk JSON, device of the live medium) of this machine."""
    _run(["udevadm", "settle", "--timeout=30"])
    live = _run(["findmnt", "-no", "SOURCE", LIVE_MOUNT]).strip()
    return _run(["lsblk", "-J", "-b", "-o", LSBLK_COLUMNS]), live


def probe() -> Inventory:
    return parse(*probe_json())
