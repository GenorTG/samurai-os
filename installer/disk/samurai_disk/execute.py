"""The only code that changes a disk. It runs a plan that passed :mod:`checks`, in an order
where every destructive step names its target and the table is read back before anything is
formatted (ADR-0012)."""
from __future__ import annotations

import contextlib
import json
import os
import pathlib
import shlex
from dataclasses import dataclass, field
from typing import Iterator

from .checks import OWNER_FILE, CheckResult, read_table
from .plan import New, Plan, Resize, Volume
from .run import CommandError, Runner

# AES-XTS 512-bit, argon2id, 2 s unlock cost: stated, not left to compiled-in defaults
LUKS_OPTIONS = ["--type", "luks2", "--batch-mode", "--cipher", "aes-xts-plain64", "--key-size",
                "512", "--hash", "sha256", "--pbkdf", "argon2id", "--iter-time", "2000"]
BTRFS_OPTIONS = "compress=zstd:1,noatime,discard=async"
# the ESP is root-only; vfat has no per-file modes, so the mount masks are the permission
ESP_OPTIONS = "fmask=0077,dmask=0077"
# spec 06 flat layout: (subvolume, mount point, directory mode)
SUBVOLUMES = (
    ("@", "/", 0), ("@home", "/home", 0), ("@root", "/root", 0o750), ("@srv", "/srv", 0),
    ("@cache", "/var/cache", 0), ("@log", "/var/log", 0), ("@tmp", "/var/tmp", 0o1777),
    ("@docker", "/var/lib/docker", 0), ("@containers", "/var/lib/containers", 0),
    ("@vm", "/var/lib/libvirt/images", 0), ("@snapshots", "/.snapshots", 0o750),
)
SWAP_SUBVOLUME = ("@swap", "/swap", 0o700)
KEY_DIR = "etc/cryptsetup-keys.d"
BTRFS_MARGIN = 16 * 1024 * 1024
# at the btrfs top level: what a migration has renamed, so a cut-off one can be undone
MIGRATE_STATE = ".samurai-migrate.json"
ZRAM_MASK = "etc/systemd/zram-generator.conf.d/50-samurai.conf"
ZRAM_TUNE = "etc/systemd/zram-generator.conf.d/60-samurai-install.conf"
SWAPPINESS_CONF = "etc/sysctl.d/99-samurai-install.conf"


class ApplyError(RuntimeError):
    pass


@dataclass
class Secrets:
    passphrase: bytes = b""
    keyfile: str = ""          # VM tests only: replaces the passphrase everywhere


@dataclass
class State:
    """What the new system must know about the layout."""
    facts: dict[str, str] = field(default_factory=dict)
    fstab: list[str] = field(default_factory=list)
    crypttab: list[str] = field(default_factory=list)
    keys: list[tuple[str, str]] = field(default_factory=list)   # (file in rundir, name)
    disable_zram: bool = False
    zram_size_gib: int = 0
    zram_algorithm: str = ""
    swappiness: int = 0


def read_migrate_state(top: pathlib.Path) -> dict:
    try:
        state = json.loads((top / MIGRATE_STATE).read_text())
    except (OSError, ValueError):
        return {}
    return state if isinstance(state, dict) else {}


def finished_migrate_state(state: dict) -> dict:
    """The state after ``migrate-done``: the renames/created lists belong to that run only."""
    return {**state, "done": True, "renames": [], "created": []}


def write_migrate_state(top: pathlib.Path, state: dict) -> None:
    temp = top / (MIGRATE_STATE + ".tmp")
    with temp.open("w") as handle:
        json.dump(state, handle)
        handle.flush()
        os.fsync(handle.fileno())
    os.replace(temp, top / MIGRATE_STATE)


def _unused_name(top: pathlib.Path, name: str) -> str:
    number, candidate = 1, name
    while (top / candidate).exists():
        number += 1
        candidate = f"{name}-{number}"
    return candidate


def recover_migration(top: pathlib.Path, runner: Runner, dry_run: bool = False) -> dict[str, str]:
    """Undo the renames of a migration that did not finish (``top``: the btrfs top level).
    Nothing is deleted: a half-installed subvolume is moved to ``@samurai-failed*``."""
    state = read_migrate_state(top)
    renames = [] if state.get("done") else state.get("renames", [])
    old = next((aside for name, aside in renames if name == "@" and (top / aside).is_dir()), "@")
    interrupted = not state.get("done") and any((top / aside).is_dir() for _, aside in renames)
    result = {"SAMURAI_MIGRATE_INTERRUPTED": "1" if interrupted else "0",
              "SAMURAI_OLD_ROOT": old}
    if dry_run or state.get("done") or not state:
        return result

    def aside_new(name: str) -> None:
        if (top / name).is_dir():
            failed = _unused_name(top, "@samurai-failed" + ("" if name == "@" else "_" + name[1:]))
            runner.run(["mv", "-T", str(top / name), str(top / failed)])

    renamed = {name for name, _ in renames}
    for name in state.get("created", []):
        if name not in renamed:         # did not exist before the migration
            aside_new(name)
    for name, aside in renames:
        if (top / aside).is_dir():      # else it was never renamed: still the original
            aside_new(name)
            runner.run(["mv", "-T", str(top / aside), str(top / name)])
    original = top / "@" / "etc/fstab.pre-migrate"
    if interrupted and original.is_file():
        (top / "@" / "etc/fstab").write_text(original.read_text())
    write_migrate_state(top, {**state, "renames": [], "created": []})
    runner.run(["sync"])
    return {**result, "SAMURAI_OLD_ROOT": "@"}


class Executor:
    def __init__(self, plan: Plan, checked: CheckResult, runner: Runner, secrets: Secrets,
                 rundir: pathlib.Path, target: str = "/mnt"):
        self.plan, self.checked, self.runner = plan, checked, runner
        self.secrets, self.rundir, self.target = secrets, rundir, pathlib.Path(target)
        self.disk = plan.disk.path
        self.nodes: dict[str, str] = {}        # partuuid -> device
        self.devices: dict[str, str] = {}      # partuuid -> device holding the file system
        self.state = State()

    # ------------------------------------------------------------ partition table
    @property
    def sector(self) -> int:
        return int(self.checked.table.get("sectorsize", self.plan.disk.sector_size))

    def _sfdisk(self, *args: str, stdin: str = "") -> None:
        self.runner.run(["sfdisk", "--no-reread", "--lock", "--wipe", "never",
                         "--wipe-partitions", "never", *args],
                        stdin=stdin.encode() if stdin else None)

    def _reread(self) -> None:
        self.runner.run(["udevadm", "settle", "--timeout=30"])
        for attempt in range(10):
            try:
                self.runner.run(["partprobe", self.disk])
                break
            except CommandError:
                if attempt == 9:
                    raise
                self.runner.run(["sleep", "1"])
        self.runner.run(["udevadm", "settle", "--timeout=30"])

    def _line(self, new: New) -> str:
        return (f"start={new.start // self.sector}, size={new.size // self.sector}, "
                f"type={new.parttype}, uuid={new.partuuid}, name=\"{new.name}\"")

    def backup_table(self) -> None:
        if not self.plan.disk.table_type:
            return
        dump = self.runner.capture(["sfdisk", "--dump", self.disk])
        path = self.rundir / "partition-table.sfdisk"
        path.write_text(dump)
        self.runner.log(f"old partition table of {self.disk} saved to {path} "
                        f"(restore: sfdisk {shlex.quote(self.disk)} < partition-table.sfdisk)")

    def erase(self) -> None:
        for part in self.plan.disk.partitions:
            # no --force: wipefs then refuses a device something still uses
            self.runner.run(["wipefs", "--all", part.path])
        self.runner.run(["wipefs", "--all", "--force", self.disk])
        script = "label: gpt\n\n" + "".join(self._line(n) + "\n" for n in self.plan.create)
        # a new table on a disk the plan erases: the one place signatures are wiped
        self.runner.run(["sfdisk", "--no-reread", "--lock", "--wipe", "always",
                         "--wipe-partitions", "always", self.disk], stdin=script.encode())
        self._reread()

    def _resize_entry(self, item: Resize) -> None:
        # -N changes only the fields given: start, type, name and UUID stay
        self._sfdisk("-N", str(item.part.number), self.disk,
                     stdin=f"size={item.size // self.sector}\n")
        self._reread()

    def _shrink(self, item: Resize) -> None:
        node = item.part.path
        if item.part.fstype == "btrfs":
            self._shrink_btrfs(item)
            return
        if item.part.fstype == "ext4":
            self.runner.run(["e2fsck", "-f", "-p", node], ok=(0, 1))
            self.runner.run(["resize2fs", node, f"{item.size // 1024}K"])
        else:
            self.runner.run(["ntfsresize", "--size", str(item.size), node], stdin=b"y\n")
        self._resize_entry(item)               # the entry only after its file system

    @contextlib.contextmanager
    def _mounted(self, device: str, options: str = "") -> Iterator[pathlib.Path]:
        self._mount(device, "/", options)
        try:
            yield self.target
        finally:
            self.runner.run(["umount", str(self.target)])

    def _shrink_btrfs(self, item: Resize) -> None:
        """File system first (with a margin), then the partition entry, then grow the file
        system to fill it. Stopped anywhere, the file system is never larger than its
        partition, so the old system still starts."""
        node = item.part.path
        with self._mounted(node) as top:
            self.runner.run(["btrfs", "filesystem", "resize",
                             str(item.size - BTRFS_MARGIN), str(top)])
            self.runner.run(["sync"])
        self._resize_entry(item)
        with self._mounted(node) as top:
            self.runner.run(["btrfs", "filesystem", "resize", "max", str(top)])
        self.runner.run(["btrfs", "check", "--readonly", node])

    def _grow(self, item: Resize) -> None:
        node = item.part.path
        self._resize_entry(item)               # room first, then the file system
        if item.part.fstype == "ext4":
            self.runner.run(["e2fsck", "-f", "-p", node], ok=(0, 1))
            self.runner.run(["resize2fs", node])
        else:
            self.runner.run(["ntfsresize", node], stdin=b"y\n")

    def edit_table(self) -> None:
        plan = self.plan
        for item in plan.shrink:
            self._shrink(item)
        if plan.delete:
            self._sfdisk("--delete", self.disk, *[str(p.number) for p in plan.delete])
            self._reread()
        for item in plan.grow:
            self._grow(item)
        if plan.create:
            self._sfdisk("--append", self.disk,
                         stdin="".join(self._line(n) + "\n" for n in plan.create))
            self._reread()
        for item in plan.retype:
            self._sfdisk("--part-type", self.disk, str(item.part.number), item.parttype)
            if item.name != item.part.partlabel:
                self._sfdisk("--part-label", self.disk, str(item.part.number), item.name)
        if plan.retype:
            self._reread()

    def _no_auto(self, table: dict) -> None:
        """Encrypted swap must not be picked up by systemd's partition auto-discovery."""
        wanted = {v.partuuid for v in self.plan.volumes if v.mount == "swap" and v.encrypt}
        for entry in table.get("partitions", []):
            if str(entry.get("uuid", "")).lower() in wanted:
                number = str(entry["node"]).rstrip()
                number = number[len(number.rstrip("0123456789")):]
                self._sfdisk("--part-attrs", self.disk, number, "GUID:63")
        if wanted:
            self._reread()

    def verify_table(self) -> None:
        """Every entry is exactly what the plan says; untouched ones are as before."""
        table = read_table(self.runner, self.disk)
        sector = int(table.get("sectorsize", self.sector))
        after = {str(p["uuid"]).lower(): p for p in table.get("partitions", [])}
        before = {} if self.plan.wipe or self.plan.new_table else {
            str(p["uuid"]).lower(): dict(p) for p in self.checked.table.get("partitions", [])}
        for part in self.plan.delete:
            before.pop(part.partuuid, None)
        for item in [*self.plan.shrink, *self.plan.grow]:
            before[item.part.partuuid]["size"] = item.size // sector
        for item in self.plan.retype:
            before[item.part.partuuid]["type"] = item.parttype
            if item.name != item.part.partlabel:
                before[item.part.partuuid]["name"] = item.name
        expected = set(before) | {n.partuuid for n in self.plan.create}
        problems = []
        if set(after) != expected:
            problems.append(f"entries differ: unexpected {sorted(set(after) - expected)}, "
                            f"missing {sorted(expected - set(after))}")
        swaps = {v.partuuid for v in self.plan.volumes if v.mount == "swap" and v.encrypt}
        for uuid, entry in before.items():
            now = after.get(uuid)
            if now is None:
                continue
            for key in ("start", "size", "type", "name", "attrs"):
                if key == "attrs" and uuid in swaps:
                    continue
                old, new = entry.get(key), now.get(key)
                if str(old).lower() != str(new).lower():
                    problems.append(f"{now.get('node')}: {key} is {new!r}, expected {old!r}")
        for new in self.plan.create:
            now = after.get(new.partuuid)
            if now and (int(now["start"]) * sector, int(now["size"]) * sector,
                        str(now["type"]).lower()) != (new.start, new.size, new.parttype):
                problems.append(f"{now.get('node')}: not the partition that was planned")
        if problems:
            raise ApplyError("the partition table is not what was planned; stopping before "
                             "anything is formatted: " + "; ".join(problems))
        self.nodes = {uuid: str(p["node"]) for uuid, p in after.items()}

    def resolve_nodes(self) -> None:
        """Devices of partitions on other disks, confirmed by their UUID right now."""
        for volume in self.plan.volumes:
            if volume.partuuid in self.nodes:
                continue
            node = self.runner.capture(
                ["blkid", "--list-one", "--match-token", f"PARTUUID={volume.partuuid}",
                 "--output", "device"]).strip()
            if not node:
                raise ApplyError(f"the partition {volume.partuuid} disappeared")
            self.nodes[volume.partuuid] = node

    # ------------------------------------------------------------ file systems
    def _key_args(self) -> tuple[list[str], bytes | None]:
        if self.secrets.keyfile:
            return ["--key-file", self.secrets.keyfile], None
        return ["--key-file", "-"], self.secrets.passphrase

    def _uuid(self, device: str) -> str:
        value = self.runner.capture(["blkid", "-s", "UUID", "-o", "value", device]).strip()
        if not value:
            raise ApplyError(f"cannot read the UUID of {device}")
        return value

    def _encrypt(self, volume: Volume, node: str) -> str:
        options = list(LUKS_OPTIONS)
        if self.runner.capture(["blockdev", "--getpbsz", node]).strip() == "4096":
            options += ["--sector-size", "4096"]
        key, stdin = self._key_args()
        self.runner.run(["cryptsetup", "luksFormat", *options, *key, node], stdin=stdin)
        self.runner.run(["cryptsetup", "open", "--allow-discards", *key, node, volume.mapper],
                        stdin=stdin)
        if volume.mount not in ("/", "swap"):
            self._data_key(volume, node)
        return f"/dev/mapper/{volume.mapper}"

    def _data_key(self, volume: Volume, node: str) -> None:
        """A second key for a data volume, stored on the encrypted root, so one passphrase
        opens the system. The passphrase keeps working for recovery."""
        name = f"{volume.mapper}.key"
        path = self.rundir / name
        fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
        with os.fdopen(fd, "wb") as handle:
            handle.write(os.urandom(4096))
        key, stdin = self._key_args()
        self.runner.run(["cryptsetup", "luksAddKey", "--pbkdf", "argon2id", "--batch-mode",
                         *key, node, str(path)], stdin=stdin)
        luks = self.runner.capture(["cryptsetup", "luksUUID", node]).strip()
        self.state.keys.append((name, name))
        self.state.crypttab.append(
            f"{volume.mapper} UUID={luks} /{KEY_DIR}/{name} luks,discard")

    def _mkfs(self, filesystem: str, device: str, volume: Volume) -> None:
        label = "samurai" if volume.mount == "/" else \
            (volume.mount.strip("/").replace("/", "-") or "data")[:11]
        commands = {
            "fat32": ["mkfs.fat", "-F32", "-n", "ESP", device],
            "btrfs": ["mkfs.btrfs", "-f", "-L", label, device],
            "ext4": ["mkfs.ext4", "-F", "-q", "-L", label, device],
            "xfs": ["mkfs.xfs", "-f", "-q", "-L", label, device],
            "swap": ["mkswap", "-L", "samurai-swap", device],
        }
        self.runner.run(commands[filesystem])

    def format_volumes(self) -> None:
        self.runner.log("creating file systems")    # an installer progress marker
        for volume in self.plan.volumes:
            node = self.nodes[volume.partuuid]
            device = node
            if volume.format:
                self.runner.run(["wipefs", "--all", node])
                if volume.random_key:
                    continue        # crypttab makes a new swap area at every start
                if volume.encrypt:
                    device = self._encrypt(volume, node)
                self._mkfs(volume.filesystem, device, volume)
            self.devices[volume.partuuid] = device
        self.runner.run(["udevadm", "settle", "--timeout=30"])

    # ------------------------------------------------------------ mounting
    def _at(self, mount: str) -> pathlib.Path:
        return self.target / mount.lstrip("/")

    def _mount(self, device: str, mount: str, options: str, mode: int = 0) -> None:
        directory = self._at(mount)
        self.runner.run(["mkdir", "-p", str(directory)])
        argv = ["mount"]
        if options:
            argv += ["-o", options]
        self.runner.run([*argv, device, str(directory)])
        # pacman never changes the mode of a directory that already exists
        if mode:
            self.runner.run(["chmod", format(mode, "o"), str(directory)])

    def _subvolumes(self, taken: set[str]) -> list[tuple[str, str, int]]:
        wanted = list(SUBVOLUMES) + ([SWAP_SUBVOLUME] if self.plan.swap_file_gib else [])
        # a separate partition at (or above) a path replaces the subvolume there
        return [s for s in wanted if s[1] == "/" or not any(
            s[1] == t or s[1].startswith(t + "/") for t in taken)]

    def _migrate_subvolumes(self, root_device: str) -> list[tuple[str, str, int]]:
        """Rename the old system's subvolumes aside, create Samurai's, keep the chosen ones."""
        request = self.plan.request
        kept = dict(request.keep_subvolumes)                 # subvol -> mount
        kept_mounts = set(kept.values())
        wanted = [s for s in self._subvolumes(set()) if s[1] not in kept_mounts]
        top = self.target
        self._mount(root_device, "/", "subvolid=5")
        try:
            present = {p.name for p in top.iterdir()}
            renames = []
            for name, _, _ in wanted:
                if name in present and name not in kept:
                    aside = request.old_prefix + ("" if name == "@" else "_" + name[1:])
                    if aside in present:
                        raise ApplyError(f"{aside} already exists: an earlier migration left it; "
                                         "rename or delete it first")
                    renames.append((name, aside))
            for sub in kept:
                if sub not in present:
                    raise ApplyError(f"the subvolume {sub} to keep is not on this partition")
            # written before the first rename: a cut-off run can be undone
            write_migrate_state(top, {**read_migrate_state(top), "done": False,
                                      "renames": renames,
                                      "created": [name for name, _, _ in wanted]})
            self.runner.run(["sync"])
            for name, aside in renames:
                self.runner.run(["mv", "-T", str(top / name), str(top / aside)])
            self.state.facts["SAMURAI_MIGRATE_OLD_ROOT"] = dict(renames).get("@", "")
            self.state.facts["SAMURAI_MIGRATE_RENAMES"] = ",".join(f"{a}={b}" for a, b in renames)
            for name, _, _ in wanted:
                self.runner.run(["btrfs", "subvolume", "create", str(top / name)])
        finally:
            self.runner.run(["umount", str(top)])
        return [*wanted, *((sub, mount, 0) for sub, mount in kept.items())]

    def migrate_snapshots(self) -> None:
        """Before ANY change: read-only snapshots of the old root and the kept subvolumes."""
        root = self.plan.root
        assert root is not None
        node = f"/dev/disk/by-partuuid/{root.partuuid}"
        top = self.target
        self._mount(node, "/", "subvolid=5")
        try:
            present = {p.name for p in top.iterdir()}
            wanted = ["@", *(sub for sub, _ in self.plan.request.keep_subvolumes)]
            state = read_migrate_state(top)
            ours = [] if state.get("done") else state.get("snapshots", [])
            names = ["@migrate-safety" + ("" if sub == "@" else "_" + sub[1:]) for sub in wanted]
            for name in names:
                if name in present and name not in ours:
                    raise ApplyError(f"{name} already exists (an earlier attempt?): check it, "
                                     "then delete it before migrating again")
            # a finished earlier migration leaves nothing behind that this run could inherit
            base = {} if state.get("done") else state
            write_migrate_state(top, {**base, "done": False, "snapshots": names})
            for sub in wanted:
                if sub not in present:
                    raise ApplyError(f"the subvolume {sub} is not on this partition")
                name = "@migrate-safety" + ("" if sub == "@" else "_" + sub[1:])
                if name in present:     # ours, of a cut-off attempt: kept under another name
                    self.runner.run(["mv", "-T", str(top / name),
                                     str(top / _unused_name(top, name))])
                self.runner.run(["btrfs", "subvolume", "snapshot", "-r", str(top / sub),
                                 str(top / name)])
                self.state.facts.setdefault("SAMURAI_MIGRATE_SNAPSHOTS", "")
                self.state.facts["SAMURAI_MIGRATE_SNAPSHOTS"] += ("," if self.state.facts[
                    "SAMURAI_MIGRATE_SNAPSHOTS"] else "") + name
        finally:
            self.runner.run(["umount", str(top)])

    def mount_all(self) -> None:
        root = self.plan.root
        assert root is not None
        root_device = self.devices[root.partuuid]
        others = [v for v in self.plan.volumes if v.mount not in ("", "/", "swap")]
        taken = {v.mount for v in others}
        mounts: list[tuple[str, str, str, int]] = []      # (mount, device, options, mode)
        if self.plan.request.layout == "migrate":
            for name, mount, mode in self._migrate_subvolumes(root_device):
                options = "noatime,discard=async" if name == "@vm" else BTRFS_OPTIONS
                mounts.append((mount, root_device, f"subvol={name},{options}", mode))
        elif root.filesystem == "btrfs":
            subvolumes = self._subvolumes(taken)
            self._mount(root_device, "/", "")
            for name, _, _ in subvolumes:
                self.runner.run(["btrfs", "subvolume", "create", f"{self.target}/{name}"])
            self.runner.run(["umount", str(self.target)])
            for name, mount, mode in subvolumes:
                options = "noatime,discard=async" if name == "@vm" else BTRFS_OPTIONS
                mounts.append((mount, root_device, f"subvol={name},{options}", mode))
        else:
            mounts.append(("/", root_device, "noatime", 0))
        for volume in others:
            options = {"/boot": ESP_OPTIONS}.get(volume.mount) or (
                BTRFS_OPTIONS if volume.filesystem == "btrfs" else "noatime")
            mounts.append((volume.mount, self.devices[volume.partuuid], options, 0))
        # parents before children; "/" first
        mounts.sort(key=lambda m: (m[0] != "/", m[0].rstrip("/").count("/"), m[0]))
        for mount, device, options, mode in mounts:
            self._mount(device, mount, options, mode)
        if root.filesystem == "btrfs":
            if "/var/lib/libvirt/images" not in taken:
                # no-CoW for VM images is a per-directory attribute, not a mount option
                # (btrfs applies nodatacow filesystem-wide, first mount wins)
                self.runner.run(["chattr", "+C", f"{self.target}/var/lib/libvirt/images"])
        else:
            for mount, mode in (("/var/tmp", 0o1777), ("/root", 0o750)):
                self.runner.run(["mkdir", "-p", str(self._at(mount))])
                self.runner.run(["chmod", format(mode, "o"), str(self._at(mount))])

    def claim_boot(self) -> None:
        """On a shared boot partition: clear a replaced install's files, leave our marker."""
        root = self.plan.root
        assert root is not None
        if not self.plan.shared_esp:
            return
        boot = self._at("/boot")
        for relative in self.checked.stale_files:
            self.runner.run(["rm", "-rf", "--", str(boot / relative)])
        marker = boot / OWNER_FILE
        marker.parent.mkdir(parents=True, exist_ok=True)
        marker.write_text(f"# Samurai OS shares this boot partition (ADR-0012)\n"
                          f"root={root.partuuid}\n")

    # ------------------------------------------------------------ swap
    def swap(self) -> None:
        request, root = self.plan.request, self.plan.root
        assert root is not None
        self.state.disable_zram = request.swap == "none" or not request.zram
        self.state.zram_size_gib = request.zram_size_gib
        self.state.zram_algorithm = request.zram_algorithm
        self.state.swappiness = request.swappiness
        if self.plan.swap_file_gib:
            size = f"{self.plan.swap_file_gib}"
            if root.filesystem == "btrfs":
                path = "/swap/swapfile"
                self.runner.run(["btrfs", "filesystem", "mkswapfile", "--size", f"{size}g",
                                 "--uuid", "clear", str(self._at(path))])
            else:
                path = "/swapfile"
                self.runner.run(["mkswap", "--uuid", "clear", "--size", f"{size}G", "--file",
                                 str(self._at(path))])
            self.state.fstab.append(f"{path} none swap defaults 0 0")
        for volume in (v for v in self.plan.volumes if v.mount == "swap"):
            node = self.nodes[volume.partuuid]
            if volume.random_key:
                self.state.crypttab.append(
                    f"{volume.mapper} PARTUUID={volume.partuuid} /dev/urandom "
                    "swap,cipher=aes-xts-plain64,size=512,discard")
                self.state.fstab.append(f"/dev/mapper/{volume.mapper} none swap defaults 0 0")
            elif volume.encrypt:
                # opened by the initramfs (rd.luks.uuid) so a hibernation image is readable
                luks = self.runner.capture(["cryptsetup", "luksUUID", node]).strip()
                self.state.facts["SAMURAI_RESUME_LUKS_UUID"] = luks
                self.state.fstab.append(f"/dev/mapper/luks-{luks} none swap defaults 0 0")
            else:
                self.state.fstab.append(f"UUID={self._uuid(node)} none swap defaults 0 0")

    # ------------------------------------------------------------ facts
    def facts(self) -> None:
        root, boot = self.plan.root, self.plan.boot
        assert root is not None and boot is not None
        esp_node = self.nodes[boot.partuuid]
        parent = self.runner.capture(["lsblk", "-dno", "PKNAME", esp_node]).strip()
        number = esp_node[len(esp_node.rstrip("0123456789")):]
        windows = self.checked.windows_esps
        self.state.facts.update({
            "SAMURAI_ROOT_UUID": self._uuid(self.devices[root.partuuid]),
            "SAMURAI_ROOT_FSTYPE": root.filesystem,
            "SAMURAI_ROOT_PARTITION": self.nodes[root.partuuid],
            "SAMURAI_LUKS_UUID": self.runner.capture(
                ["cryptsetup", "luksUUID", self.nodes[root.partuuid]]).strip()
            if root.encrypt else "",
            "SAMURAI_ENCRYPT": "1" if root.encrypt else "0",
            "SAMURAI_ESP_UUID": self._uuid(esp_node),
            "SAMURAI_ESP_DISK": f"/dev/{parent}",
            "SAMURAI_ESP_PARTNUM": number,
            "SAMURAI_ESP_PARTUUID": boot.partuuid,
            "SAMURAI_ESP_SHARED": "1" if self.plan.shared_esp else "0",
            "SAMURAI_WINDOWS_ESP": windows[0] if windows else "",
            "SAMURAI_HIBERNATE": "1" if self.plan.request.hibernate else "0",
        })
        self.state.facts.setdefault("SAMURAI_RESUME_LUKS_UUID", "")

    def apply(self) -> State:
        if self.plan.request.layout == "migrate":
            self.migrate_snapshots()
        self.backup_table()
        if self.plan.wipe or self.plan.new_table:
            self.erase()
        else:
            self.edit_table()
        table = read_table(self.runner, self.disk)
        if self.plan.changes_table:
            self._no_auto(table)
        self.verify_table()
        self.resolve_nodes()
        self.format_volumes()
        self.mount_all()
        self.claim_boot()
        self.swap()
        self.facts()
        return self.state


def _write_config(path: pathlib.Path, text: str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text("# chosen in the Samurai OS installer\n" + text)
    path.chmod(0o644)


def finalize(state: State, rundir: pathlib.Path, target: pathlib.Path) -> None:
    """After pacstrap and genfstab: the files that belong to the layout. (Written earlier,
    the ``filesystem`` package would find them in its way.)"""
    if state.fstab:
        with (target / "etc/fstab").open("a") as handle:
            handle.write("# swap (Samurai OS installer)\n" + "\n".join(state.fstab) + "\n")
    if state.keys:
        directory = target / KEY_DIR
        directory.mkdir(mode=0o700, parents=True, exist_ok=True)
        for source, name in state.keys:
            data = (rundir / source).read_bytes()
            fd = os.open(directory / name, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
            with os.fdopen(fd, "wb") as handle:
                handle.write(data)
            (rundir / source).unlink()
    if state.crypttab:
        with (target / "etc/crypttab").open("a") as handle:
            handle.write("# data and swap volumes (Samurai OS installer)\n"
                         + "\n".join(state.crypttab) + "\n")
    if state.disable_zram:
        mask = target / ZRAM_MASK
        mask.parent.mkdir(parents=True, exist_ok=True)
        mask.write_text("# switched off in the install profile: no compressed memory swap\n")
        mask.chmod(0o644)
    tune = []
    if state.zram_size_gib:
        tune.append(f"zram-size = {state.zram_size_gib * 1024}")     # MiB
    if state.zram_algorithm:
        tune.append(f"compression-algorithm = {state.zram_algorithm}")
    if tune:
        _write_config(target / ZRAM_TUNE, "[zram0]\n" + "\n".join(tune) + "\n")
    if state.swappiness:
        _write_config(target / SWAPPINESS_CONF, f"vm.swappiness = {state.swappiness}\n")
    backup = rundir / "partition-table.sfdisk"
    if backup.is_file():
        logs = target / "var/log/samurai"
        logs.mkdir(parents=True, exist_ok=True)
        (logs / "partition-table-before-install.sfdisk").write_text(backup.read_text())

