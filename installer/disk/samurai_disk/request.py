"""The ``[disk]`` table of an install profile (docs/plans/profile-schema.md).

Static checks only: types, allowed values and rules that need no disk. The validator and the
planner both use :func:`parse`, so a profile means the same thing everywhere. Pure stdlib.
"""
from __future__ import annotations

import re
from dataclasses import dataclass

LAYOUTS = ("erase", "alongside", "manual", "migrate")
ROOT_FILESYSTEMS = ("btrfs", "ext4", "xfs")
FILESYSTEMS = ("btrfs", "ext4", "xfs", "fat32", "swap", "unformatted")
SWAP_MODES = ("zram", "partition", "file", "none")
ZRAM_ALGORITHMS = ("zstd", "lz4")
MAX_SWAPPINESS = 200
ACTIONS = ("keep", "format", "delete", "resize", "create")
# mount points manual mode offers; /mnt/<name> besides these
MOUNTS = ("/", "/boot", "swap", "/home", "/opt", "/srv", "/data", "/var/cache", "/var/log",
          "/var/lib/docker", "/var/lib/libvirt/images")
MNT_RE = re.compile(r"^/mnt/[a-z0-9][a-z0-9_-]{0,31}$")
PARTUUID_RE = re.compile(r"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$")
TABLE_RE = re.compile(r"^[0-9a-f]{32}$")
# btrfs subvolume names a migration may keep or rename (top level only, no nesting)
SUBVOL_RE = re.compile(r"^@[A-Za-z0-9_.-]{0,40}$")
KEEP_MOUNT_RE = re.compile(r"^/[A-Za-z0-9_./-]{0,120}$")
MAX_SWAP_GIB = 256
MAX_MIB = 1 << 31          # 2 PiB: bounds every size that reaches sfdisk
MAX_PARTITIONS = 128


class RequestError(ValueError):
    """The profile's [disk] table is not acceptable; the message says why."""


@dataclass(frozen=True)
class PartitionRequest:
    action: str
    partuuid: str = ""
    mount: str = ""
    filesystem: str = ""
    size_mib: int = 0          # create: 0 = the rest of the region; resize: the new size
    start_mib: int = 0         # create: 0 = first free region that fits
    encrypt: bool = False


@dataclass(frozen=True)
class DiskRequest:
    device: str
    layout: str = "erase"
    filesystem: str = "btrfs"  # root file system of erase and alongside
    encryption: bool = True
    auto_unlock_keyfile: bool = False
    swap: str = "zram"
    swap_size_gib: int = 0
    hibernate: bool = False
    zram: bool = True          # compressed memory swap next to disk swap
    zram_size_gib: int = 0     # 0 = the system default (half of the memory)
    zram_algorithm: str = ""   # "" = the system default (zstd)
    swappiness: int = 0        # 0 = the system default
    table: str = ""            # fingerprint of the reviewed disk
    # alongside
    esp: str = "new"           # "new" or the PARTUUID of an existing ESP to share
    size_gib: int = 0          # 0 = the whole free region
    start_mib: int = 0         # 0 = the largest free region
    shrink: str = ""           # PARTUUID to shrink first
    shrink_to_gib: int = 0
    partitions: tuple[PartitionRequest, ...] = ()
    # migrate: the kept btrfs partition holds the old system; its system subvolumes are
    # renamed to old_prefix + suffix, Samurai creates its own, keep_subvolumes stay mounted
    old_prefix: str = ""
    keep_subvolumes: tuple[tuple[str, str], ...] = ()
    # migrate: the ONLY partitions whose contents may be lost (data safety: anything else the
    # plan would delete or format is refused)
    may_destroy: tuple[str, ...] = ()
    # migrate: the boot partition listed as "create" may take its room from the end of the
    # kept btrfs partition (no swap partition to replace): see plan._esp_from_root
    esp_from_root: bool = False


COMMON_KEYS = {"device", "layout", "encryption", "auto_unlock_keyfile", "swap", "swap_size_gib",
               "hibernate", "table",
               "zram", "zram_size_gib", "zram_algorithm", "swappiness"}
LAYOUT_KEYS = {
    "erase": COMMON_KEYS | {"filesystem"},
    "alongside": COMMON_KEYS | {"filesystem", "esp", "size_gib", "start_mib", "shrink",
                                "shrink_to_gib"},
    "manual": COMMON_KEYS | {"partitions"},
    "migrate": COMMON_KEYS | {"partitions", "old_prefix", "keep_subvolumes", "may_destroy",
                              "esp_from_root"},
}
KEYS = set().union(*LAYOUT_KEYS.values())
PARTITION_KEYS = {
    "keep": {"action", "partuuid", "mount"},
    "format": {"action", "partuuid", "mount", "filesystem", "encrypt"},
    "delete": {"action", "partuuid"},
    "resize": {"action", "partuuid", "mount", "size_mib"},
    "create": {"action", "mount", "filesystem", "size_mib", "start_mib", "encrypt"},
}
# which file systems a mount point takes
LINUX_FS = ("btrfs", "ext4", "xfs")


def mount_filesystems(mount: str) -> tuple[str, ...]:
    if mount == "/boot":
        return ("fat32",)
    if mount == "swap":
        return ("swap",)
    return LINUX_FS


def valid_mount(mount: str) -> bool:
    return mount in MOUNTS or bool(MNT_RE.match(mount))


def _value(table: dict, key: str, kind: type, default: object, where: str) -> object:
    value = table.get(key, default)
    # bool is an int in Python: never let one stand for the other
    if type(value) is not kind:
        names = {str: "a string", bool: "true or false", int: "a whole number"}
        raise RequestError(f"{where}.{key} must be {names[kind]} (got {value!r})")
    if kind is str and any(ch in value for ch in "\r\n\0"):
        raise RequestError(f"{where}.{key} must be a single line")
    return value


def _number(table: dict, key: str, where: str, maximum: int) -> int:
    value = _value(table, key, int, 0, where)
    assert isinstance(value, int)
    if not 0 <= value <= maximum:
        raise RequestError(f"{where}.{key} must be between 0 and {maximum}")
    return value


def _partuuid(table: dict, key: str, where: str) -> str:
    value = _value(table, key, str, "", where)
    assert isinstance(value, str)
    if not PARTUUID_RE.match(value):
        raise RequestError(f"{where}.{key} must be a partition UUID in lower case (got {value!r})")
    return value


def parse_partition(table: object, index: int) -> PartitionRequest:
    where = f"disk.partitions[{index}]"
    if not isinstance(table, dict):
        raise RequestError(f"{where} must be a table")
    action = _value(table, "action", str, "", where)
    if action not in ACTIONS:
        raise RequestError(f"{where}.action must be one of {', '.join(ACTIONS)}")
    unknown = sorted(set(table) - PARTITION_KEYS[action])
    if unknown:
        raise RequestError(f"{where}: {unknown[0]!r} is not used with action = {action!r}")
    mount = _value(table, "mount", str, "", where)
    assert isinstance(mount, str) and isinstance(action, str)
    if mount and not valid_mount(mount):
        raise RequestError(f"{where}.mount {mount!r} is not offered (use {', '.join(MOUNTS)} "
                           "or /mnt/<name>)")
    filesystem = _value(table, "filesystem", str, "", where)
    assert isinstance(filesystem, str)
    if action in ("format", "create"):
        if filesystem not in FILESYSTEMS:
            raise RequestError(f"{where}.filesystem must be one of {', '.join(FILESYSTEMS)}")
        if action == "format" and filesystem == "unformatted":
            raise RequestError(f"{where}: use action = \"keep\" to leave a partition as it is")
        if mount and filesystem not in mount_filesystems(mount):
            raise RequestError(f"{where}: {mount} needs "
                               f"{' or '.join(mount_filesystems(mount))}, not {filesystem}")
        if filesystem == "swap" and mount != "swap":
            raise RequestError(f"{where}: a swap area needs mount = \"swap\"")
    partuuid = "" if action == "create" else _partuuid(table, "partuuid", where)
    size_mib = _number(table, "size_mib", where, MAX_MIB)
    if action == "resize" and not size_mib:
        raise RequestError(f"{where}.size_mib is the new size; it cannot be 0")
    encrypt = _value(table, "encrypt", bool, False, where)
    assert isinstance(encrypt, bool)
    if encrypt and (mount == "/boot" or filesystem == "unformatted"):
        raise RequestError(f"{where}: {mount or filesystem} cannot be encrypted")
    return PartitionRequest(action=action, partuuid=partuuid, mount=mount, filesystem=filesystem,
                            size_mib=size_mib, start_mib=_number(table, "start_mib", where, MAX_MIB),
                            encrypt=encrypt)


def parse(table: object, draft: bool = False) -> DiskRequest:
    """The checked request, or :class:`RequestError`. ``device`` itself is checked by the
    caller (the validator owns the device-name rules). ``draft`` accepts a manual layout
    that is still being edited (see :func:`incomplete`)."""
    if not isinstance(table, dict):
        raise RequestError("[disk] must be a table")
    layout = _value(table, "layout", str, "erase", "disk")
    if layout not in LAYOUTS:
        raise RequestError(f"unsupported disk layout: {layout!r} (choose from {', '.join(LAYOUTS)})")
    assert isinstance(layout, str)
    for key in table:
        if key not in KEYS:
            raise RequestError(f"unknown key: [disk] {key!r}")
        if key not in LAYOUT_KEYS[layout]:
            raise RequestError(f"disk.{key} is not used with layout = {layout!r}")

    filesystem = _value(table, "filesystem", str, "btrfs", "disk")
    if filesystem not in ROOT_FILESYSTEMS:
        raise RequestError(f"unsupported filesystem: {filesystem!r} "
                           f"(root can be {', '.join(ROOT_FILESYSTEMS)})")
    encryption = _value(table, "encryption", bool, True, "disk")
    autokey = _value(table, "auto_unlock_keyfile", bool, False, "disk")
    if autokey and not encryption:
        raise RequestError("auto_unlock_keyfile requires encryption")
    swap = _value(table, "swap", str, "zram", "disk")
    if swap not in SWAP_MODES:
        raise RequestError(f"disk.swap must be one of {', '.join(SWAP_MODES)}")
    swap_size = _number(table, "swap_size_gib", "disk", MAX_SWAP_GIB)
    hibernate = _value(table, "hibernate", bool, False, "disk")
    partitions: tuple[PartitionRequest, ...] = ()
    old_prefix, keep_subvolumes, may_destroy = "", (), ()
    if layout in ("manual", "migrate"):
        raw = table.get("partitions", [])
        if not isinstance(raw, list) or len(raw) > MAX_PARTITIONS or not (raw or draft):
            raise RequestError(f"layout = \"{layout}\" needs [[disk.partitions]] entries")
        partitions = tuple(parse_partition(entry, i) for i, entry in enumerate(raw))
        _check_manual(partitions, bool(encryption))
    if layout == "migrate":
        old_prefix, keep_subvolumes = _migrate_keys(table, partitions, bool(encryption))
        raw = table.get("may_destroy", [])
        if not isinstance(raw, list) or not all(isinstance(x, str) and PARTUUID_RE.match(x) for x in raw):
            raise RequestError("disk.may_destroy must be a list of partition UUIDs")
        may_destroy = tuple(raw)
    esp_from_root = _value(table, "esp_from_root", bool, False, "disk")
    if swap == "partition" and layout != "manual" and not swap_size:
        raise RequestError("disk.swap_size_gib is needed for swap = \"partition\"")
    if swap == "file" and not swap_size:
        raise RequestError("disk.swap_size_gib is needed for swap = \"file\"")
    if swap in ("zram", "none") and swap_size:
        raise RequestError(f"disk.swap_size_gib is not used with swap = {swap!r}")
    if layout == "manual" and swap == "partition" and swap_size:
        raise RequestError("manual layout: the swap partition's own size counts, "
                           "remove disk.swap_size_gib")
    if hibernate and swap not in ("partition", "file"):
        raise RequestError("hibernation needs swap = \"partition\" or \"file\" "
                           "(compressed memory is gone after power off)")

    zram = _value(table, "zram", bool, True, "disk")
    zram_size = _number(table, "zram_size_gib", "disk", MAX_SWAP_GIB)
    algorithm = _value(table, "zram_algorithm", str, "", "disk")
    swappiness = _number(table, "swappiness", "disk", MAX_SWAPPINESS)
    if algorithm and algorithm not in ZRAM_ALGORITHMS:
        raise RequestError(f"disk.zram_algorithm must be one of {', '.join(ZRAM_ALGORITHMS)}")
    if not zram and swap not in ("partition", "file"):
        raise RequestError("disk.zram = false needs swap = \"partition\" or \"file\" "
                           "(for no swap at all use swap = \"none\")")
    if (zram_size or algorithm) and (not zram or swap == "none"):
        raise RequestError("disk.zram_size_gib and disk.zram_algorithm need compressed memory swap")
    if swappiness and swap == "none":
        raise RequestError("disk.swappiness is not used with swap = \"none\"")

    table_id = _value(table, "table", str, "", "disk")
    assert isinstance(table_id, str)
    if table_id and not TABLE_RE.match(table_id):
        raise RequestError("disk.table must be the 32-digit fingerprint of `samurai-disk probe`")
    if layout != "erase" and not table_id:
        raise RequestError(f"layout = {layout!r} needs disk.table: the fingerprint of the disk "
                           "you reviewed (`samurai-disk probe`)")

    esp = _value(table, "esp", str, "new", "disk")
    assert isinstance(esp, str)
    if esp != "new" and not PARTUUID_RE.match(esp):
        raise RequestError("disk.esp must be \"new\" or the partition UUID of an existing ESP")
    shrink = table.get("shrink", "")
    if shrink != "":
        shrink = _partuuid(table, "shrink", "disk")
    shrink_to = _number(table, "shrink_to_gib", "disk", MAX_MIB // 1024)
    if bool(shrink) != bool(shrink_to):
        raise RequestError("disk.shrink and disk.shrink_to_gib go together")

    assert isinstance(filesystem, str) and isinstance(swap, str)
    request = DiskRequest(
        device=str(_value(table, "device", str, "", "disk")), layout=layout, filesystem=filesystem,
        encryption=bool(encryption), auto_unlock_keyfile=bool(autokey), swap=swap,
        swap_size_gib=swap_size, hibernate=bool(hibernate), table=table_id, esp=esp,
        zram=bool(zram), zram_size_gib=zram_size, zram_algorithm=str(algorithm),
        swappiness=swappiness,
        size_gib=_number(table, "size_gib", "disk", MAX_MIB // 1024),
        start_mib=_number(table, "start_mib", "disk", MAX_MIB), shrink=str(shrink),
        shrink_to_gib=shrink_to, partitions=partitions, old_prefix=old_prefix,
        keep_subvolumes=keep_subvolumes, may_destroy=may_destroy,
        esp_from_root=bool(esp_from_root))
    if not draft and incomplete(request):
        raise RequestError(incomplete(request))
    return request


def _check_manual(partitions: tuple[PartitionRequest, ...], encryption: bool) -> None:
    """Rules that hold for a half-edited layout too (a draft in the graphical editor)."""
    named = [p.partuuid for p in partitions if p.partuuid]
    if len(named) != len(set(named)):
        raise RequestError("a partition is listed twice")
    mounts = [p.mount for p in partitions if p.mount]
    for mount in sorted(set(mounts)):
        if mounts.count(mount) > 1:
            raise RequestError(f"two partitions are mounted at {mount}")
    for p in partitions:
        if p.encrypt and not encryption:
            raise RequestError("encrypting other partitions needs an encrypted root "
                               "(their keys are stored on it)")
        if p.encrypt and not p.mount:
            raise RequestError("an encrypted partition needs a mount point")
        if p.mount == "/boot" and p.action == "resize":
            raise RequestError("the boot partition cannot be resized")


def _migrate_keys(table: dict, partitions: tuple[PartitionRequest, ...],
                  encryption: bool) -> tuple[str, tuple[tuple[str, str], ...]]:
    if encryption:
        raise RequestError("layout = \"migrate\" keeps the existing btrfs partition as it is: "
                           "set disk.encryption = false (encrypting it in place is a separate "
                           "step, docs/MIGRATION.md)")
    roots = [p for p in partitions if p.mount == "/"]
    if len(roots) != 1 or roots[0].action != "keep":
        raise RequestError("layout = \"migrate\" needs the old system's btrfs partition as "
                           "action = \"keep\", mount = \"/\"")
    prefix = _value(table, "old_prefix", str, "", "disk")
    assert isinstance(prefix, str)
    if not SUBVOL_RE.match(prefix) or prefix == "@":
        raise RequestError("disk.old_prefix must be a new subvolume name such as \"@old-garuda\"")
    raw = table.get("keep_subvolumes", [])
    if not isinstance(raw, list):
        raise RequestError("disk.keep_subvolumes must be a list of {subvol, mount} tables")
    keep: list[tuple[str, str]] = []
    for i, entry in enumerate(raw):
        where = f"disk.keep_subvolumes[{i}]"
        if not isinstance(entry, dict) or set(entry) != {"subvol", "mount"}:
            raise RequestError(f"{where} needs exactly subvol and mount")
        sub = _value(entry, "subvol", str, "", where)
        mount = _value(entry, "mount", str, "", where)
        assert isinstance(sub, str) and isinstance(mount, str)
        sub = sub.lstrip("/")
        if not SUBVOL_RE.match(sub) or sub == "@" or sub.startswith(prefix):
            raise RequestError(f"{where}.subvol {sub!r} is not a keepable subvolume")
        if not KEEP_MOUNT_RE.match(mount) or mount in ("/", "/boot") or ".." in mount:
            raise RequestError(f"{where}.mount {mount!r} is not allowed")
        keep.append((sub, mount))
    mounts = [m for _, m in keep]
    if len(set(mounts)) != len(mounts) or len({s for s, _ in keep}) != len(keep):
        raise RequestError("disk.keep_subvolumes lists a subvolume or mount twice")
    return prefix, tuple(keep)


def incomplete(request: DiskRequest) -> str:
    """What a manual layout still lacks before it can be installed ("" = nothing)."""
    if request.layout not in ("manual", "migrate"):
        return ""
    mounts = {p.mount: p for p in request.partitions if p.mount}
    for required, what in (("/", "root"), ("/boot", "EFI boot")):
        if required not in mounts:
            return f"{request.layout} layout needs a partition mounted at {required} (the {what} partition)"
    root = mounts["/"]
    if request.layout == "migrate":
        return ""
    if root.action not in ("format", "create"):
        return ("the root partition (/) must be formatted: the installer never installs over "
                "files that are already there")
    if root.encrypt != request.encryption:
        return "disk.encryption and the encrypt flag of the root partition disagree"
    if "swap" in mounts and request.swap != "partition":
        return 'a swap partition is listed: set disk.swap = "partition"'
    if request.swap == "partition" and "swap" not in mounts:
        return 'disk.swap = "partition" needs a partition with mount = "swap"'
    swap = mounts.get("swap")
    if swap and request.encryption and (swap.action not in ("format", "create") or not swap.encrypt):
        return ("with an encrypted root the swap partition must be formatted and encrypted "
                "(memory holds your keys and files)")
    return ""
