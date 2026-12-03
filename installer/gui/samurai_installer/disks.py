"""The wizard's disk choices: pure data handling for the ``[disk]`` table. No Qt, and no
rules of its own — whether a layout is possible is answered by ``samurai-disk preview``."""
from __future__ import annotations

from typing import Any

MODES: tuple[tuple[str, str, str], ...] = (
    ("erase", "Erase the whole disk", "Everything on it is lost. Samurai OS gets the disk."),
    ("alongside", "Install alongside", "Keep what is there: use free space, or make room by "
                                       "shrinking a partition."),
    ("manual", "Manual partitioning", "Choose for every partition: keep, format, delete, resize "
                                      "or create."),
)
ROOT_FILESYSTEMS: tuple[tuple[str, str, str], ...] = (
    ("btrfs", "btrfs (recommended)", "Snapshots before updates and rollback."),
    ("ext4", "ext4", "No snapshots, no rollback."),
    ("xfs", "xfs", "No snapshots, no rollback. Cannot be shrunk later."),
)
SWAPS: tuple[tuple[str, str, str], ...] = (
    ("zram", "Compressed memory only", "Default. No disk space used. No hibernation."),
    ("partition", "Swap partition", "On disk, behind the compressed memory. Allows hibernation."),
    ("file", "Swap file", "On disk, behind the compressed memory. Allows hibernation; resizable later."),
    ("none", "No swap", "Not even compressed memory."),
)
ACTIONS: tuple[tuple[str, str], ...] = (
    ("", "Do not touch"), ("keep", "Use, keep files"), ("format", "Format"),
    ("resize", "Resize"), ("delete", "Delete"),
)
FILESYSTEMS = ("btrfs", "ext4", "xfs", "fat32", "swap", "unformatted")
MOUNTS = ("", "/", "/boot", "swap", "/home", "/opt", "/srv", "/data", "/mnt/data",
          "/var/cache", "/var/log", "/var/lib/docker", "/var/lib/libvirt/images")
GIB_MIB = 1024


def filesystem_for(mount: str, current: str, root: str) -> str:
    """A file system the mount point accepts, keeping the present choice when it does."""
    if mount == "/boot":
        return "fat32"
    if mount == "swap":
        return "swap"
    if current in ("btrfs", "ext4", "xfs") or (current == "unformatted" and not mount):
        return current
    return root


def _formatted(entry: dict, encryption: bool) -> dict:
    """``encrypt`` follows the mount: the system and swap always as the disk does, data
    partitions by default (the user may untick them), the boot partition never."""
    mount = entry.get("mount", "")
    if mount in ("", "/boot") or entry.get("filesystem") == "unformatted":
        entry.pop("encrypt", None)
    elif mount in ("/", "swap"):
        entry["encrypt"] = encryption
    else:
        entry["encrypt"] = bool(entry.get("encrypt", encryption)) and encryption
    return entry


def with_action(entries: list[dict], partuuid: str, action: str, size_mib: int, root: str,
                encryption: bool) -> list[dict]:
    """The entries after the user picks what happens to an existing partition."""
    old = next((e for e in entries if e.get("partuuid") == partuuid), {})
    out = [e for e in entries if e.get("partuuid") != partuuid]
    if not action:
        return out
    entry: dict[str, Any] = {"action": action, "partuuid": partuuid}
    mount = old.get("mount", "")
    if action in ("keep", "resize") and mount:
        entry["mount"] = mount
    if action == "resize":
        entry["size_mib"] = size_mib
    if action == "format":
        entry["filesystem"] = filesystem_for(mount, old.get("filesystem", root), root)
        if mount:
            entry["mount"] = mount
        _formatted(entry, encryption)
    return [*out, entry]


def new_entry(size_gib: int, filesystem: str, mount: str, start_mib: int, root: str,
              encryption: bool) -> dict:
    filesystem = filesystem_for(mount, filesystem, root)
    entry: dict[str, Any] = {"action": "create", "filesystem": filesystem,
                             "size_mib": max(0, size_gib) * GIB_MIB}
    if mount:
        entry["mount"] = mount
    if start_mib:
        entry["start_mib"] = start_mib
    return _formatted(entry, encryption)


def with_field(entry: dict, field: str, value: object, root: str, encryption: bool) -> dict:
    """One edit of an entry; fields the action does not use are refused by ignoring them."""
    entry = dict(entry)
    action = entry.get("action")
    if field == "mount" and action in ("keep", "format", "resize", "create"):
        mount = str(value)
        entry.pop("mount", None)
        entry.pop("encrypt", None)
        if mount:
            entry["mount"] = mount
        if action in ("format", "create"):
            entry["filesystem"] = filesystem_for(mount, entry.get("filesystem", root), root)
            _formatted(entry, encryption)
    elif field == "filesystem" and action in ("format", "create") and value in FILESYSTEMS:
        entry["filesystem"] = value
        mount = entry.get("mount", "")
        if value == "swap":                   # a swap area is always used as swap
            entry["mount"] = "swap"
        elif mount and filesystem_for(mount, str(value), root) != value:
            entry.pop("mount")
        _formatted(entry, encryption)
    elif field == "encrypt" and action in ("format", "create"):
        entry["encrypt"] = bool(value)
        _formatted(entry, encryption)
    elif field == "size_gib" and action in ("resize", "create"):
        entry["size_mib"] = max(0, int(str(value))) * GIB_MIB
    return entry


def disk_table(choices: Any) -> dict:
    """The ``[disk]`` table for the present choices: only the keys the mode uses."""
    layout, swap = choices.layout, choices.swap
    table: dict[str, Any] = {"device": choices.disk, "layout": layout,
                             "encryption": choices.encryption, "auto_unlock_keyfile": False}
    if choices.table:
        table["table"] = choices.table
    entries = []
    if layout == "manual":
        entries = [_formatted(dict(e), choices.encryption)
                   if e["action"] in ("format", "create") else dict(e)
                   for e in choices.partitions]
        if any(e.get("mount") == "swap" for e in entries):
            swap = "partition"
        elif swap == "partition":
            swap = "zram"
    table["swap"] = swap
    if swap != "none":
        # only what differs from the system defaults is written
        zram = choices.zram or swap == "zram"
        if not zram:
            table["zram"] = False
        if zram and choices.zram_size_gib:
            table["zram_size_gib"] = choices.zram_size_gib
        if zram and choices.zram_algorithm != "zstd":
            table["zram_algorithm"] = choices.zram_algorithm
        if choices.swappiness:
            table["swappiness"] = choices.swappiness
    sized = swap == "file" or (swap == "partition" and layout != "manual")
    if sized:
        table["swap_size_gib"] = choices.swap_size_gib
    if swap in ("partition", "file"):
        table["hibernate"] = choices.hibernate
    if layout != "manual":
        table["filesystem"] = choices.filesystem
    if layout == "alongside":
        table["esp"] = choices.esp
        if choices.size_gib:
            table["size_gib"] = choices.size_gib
        if choices.start_mib:
            table["start_mib"] = choices.start_mib
        if choices.shrink:
            table["shrink"] = choices.shrink
            table["shrink_to_gib"] = choices.shrink_to_gib
    if layout == "manual":
        table["partitions"] = entries
    return table
