"""The disk questions of the terminal installer. Produces the profile's ``[disk]`` table
and shows the same plan text as the graphical summary. Changes nothing."""
from __future__ import annotations

import json
import re
from typing import Callable

from .inventory import GIB, MIB, Disk, Inventory, Partition, format_size
from .plan import (ESP_MIN_MIB, Context, Plan, PlanError, build, disk_free_regions)
from .request import FILESYSTEMS, ROOT_FILESYSTEMS, SWAP_MODES, RequestError, valid_mount

Ask = Callable[[str], str]


def toml_table(table: dict) -> str:
    """``[disk]`` and its ``[[disk.partitions]]`` as TOML (JSON strings are valid TOML)."""
    def value(item: object) -> str:
        if isinstance(item, bool):
            return "true" if item else "false"
        return str(item) if isinstance(item, int) else json.dumps(item)

    lines = ["[disk]"]
    lines += [f"{k} = {value(v)}" for k, v in table.items() if k != "partitions"]
    for entry in table.get("partitions", []):
        lines += ["", "[[disk.partitions]]"] + [f"{k} = {value(v)}" for k, v in entry.items()]
    return "\n".join(lines) + "\n"


class Wizard:
    def __init__(self, inventory: Inventory, context: Context, ask: Ask = input,
                 say: Callable[[str], None] = print):
        self.inventory, self.context, self.ask, self.say = inventory, context, ask, say

    # ------------------------------------------------------------ input helpers
    def choose(self, prompt: str, values: tuple[str, ...], labels: tuple[str, ...]) -> str:
        for index, label in enumerate(labels, 1):
            self.say(f"    {index}) {label}")
        answer = self.ask(f"  {prompt} [1]: ").strip() or "1"
        if not answer.isdigit() or not 1 <= int(answer) <= len(values):
            raise PlanError(f"invalid choice: {answer}")
        return values[int(answer) - 1]

    def yes(self, prompt: str, default: bool) -> bool:
        answer = self.ask(f"  {prompt} [{'Y/n' if default else 'y/N'}]: ").strip().lower()
        if answer not in ("", "y", "n"):
            raise PlanError(f"answer y or n (got: {answer})")
        return default if not answer else answer == "y"

    def number(self, prompt: str, default: int) -> int:
        answer = self.ask(f"  {prompt} [{default}]: ").strip() or str(default)
        if not re.fullmatch(r"[0-9]{1,7}", answer):
            raise PlanError(f"not a number: {answer}")
        return int(answer)

    # ------------------------------------------------------------ questions
    def disk(self) -> Disk:
        self.say("\n  Available disks:")
        disks = [d for d in self.inventory.disks if not d.live]
        if not disks:
            raise PlanError("no disks found")
        for index, disk in enumerate(disks, 1):
            note = f"   ({disk.blocked})" if disk.blocked else ""
            self.say(f"    {index}) {disk.path}  {format_size(disk.size)}  {disk.model}{note}")
            for part in disk.partitions:
                self.say(f"         {part.describe()}")
        answer = self.ask(f"  Disk [1-{len(disks)}]: ").strip()
        if not answer.isdigit() or not 1 <= int(answer) <= len(disks):
            raise PlanError("invalid disk choice")
        disk = disks[int(answer) - 1]
        if disk.blocked:
            raise PlanError(disk.blocked)
        return disk

    def common(self, table: dict) -> None:
        table["encryption"] = self.yes("LUKS2 disk encryption", True)
        table["auto_unlock_keyfile"] = False

    def swap(self, table: dict, partition_listed: bool = False) -> None:
        if partition_listed:
            table["swap"] = "partition"
        else:
            self.say("  Swap:")
            modes = ["zram", "partition", "file", "none"]
            labels = ["compressed memory only (default)", "swap partition", "swap file",
                      "no swap at all"]
            if table["layout"] == "manual":
                del modes[1], labels[1]       # a swap partition is added in the editor
            assert set(modes) <= set(SWAP_MODES)
            table["swap"] = self.choose("Swap choice", tuple(modes), tuple(labels))
            if table["swap"] in ("partition", "file"):
                memory = max(1, (self.context.memory_mib + 1023) // 1024)
                table["swap_size_gib"] = self.number("Swap size in GiB", memory)
        if table["swap"] in ("partition", "file"):
            table["hibernate"] = self.yes("Hibernation (suspend to disk)", False)

    def guided(self, table: dict) -> None:
        self.say("  Root file system:")
        table["filesystem"] = self.choose(
            "File system", ROOT_FILESYSTEMS,
            ("btrfs (default: snapshots and rollback)", "ext4 (no snapshots or rollback)",
             "xfs (no snapshots or rollback)"))
        self.common(table)
        self.swap(table)

    def alongside(self, disk: Disk, table: dict) -> None:
        self.say("  Free space:")
        regions = disk_free_regions(disk)
        for start, size in regions:
            self.say(f"    {format_size(size)} at {format_size(start)}")
        if not regions:
            self.say("    none")
        resizable = [p for p in disk.partitions if p.fstype in ("ext4", "ntfs")]
        if resizable and self.yes("Shrink a partition to make room", not regions):
            part = self.partition(resizable, "Partition to shrink")
            table["shrink"] = part.partuuid
            table["shrink_to_gib"] = self.number("Its new size in GiB", part.size // GIB // 2)
        size = self.number("GiB to use for Samurai OS (0 = all of that free space)", 0)
        if size:
            table["size_gib"] = size
        shared = [p for d in self.inventory.disks if not d.live for p in d.partitions
                  if p.esp and p.fstype == "vfat" and p.size >= ESP_MIN_MIB * MIB]
        table["esp"] = "new"
        if shared and self.context.bootloader in ("limine", "grub"):
            self.say("  Boot partition:")
            table["esp"] = self.choose(
                "Boot partition", ("new", *[p.partuuid for p in shared]),
                ("a new 2 GiB EFI partition (default)",
                 *[f"share {p.describe()}" for p in shared]))
        self.guided(table)

    def partition(self, parts: list[Partition], prompt: str) -> Partition:
        for index, part in enumerate(parts, 1):
            self.say(f"    {index}) {part.describe()}")
        answer = self.ask(f"  {prompt} [1-{len(parts)}]: ").strip()
        if not answer.isdigit() or not 1 <= int(answer) <= len(parts):
            raise PlanError("invalid partition choice")
        return parts[int(answer) - 1]

    # ------------------------------------------------------------ manual editor
    HELP = ("  Commands (nothing is written until you confirm the summary):\n"
            "    add SIZE FS [MOUNT]     new partition (SIZE like 2G, 500M or rest)\n"
            "    format N FS [MOUNT]     format partition N\n"
            "    use N MOUNT             mount partition N without formatting it\n"
            "    resize N SIZE           shrink or grow ext4/NTFS\n"
            "    delete N                delete partition N\n"
            "    keep N                  forget the change to partition N\n"
            "    reset | done | help\n"
            f"  FS: {' '.join(FILESYSTEMS)}\n"
            "  MOUNT: / /boot swap /home /opt /srv /data /mnt/<name> /var/cache /var/log\n"
            "         /var/lib/docker /var/lib/libvirt/images")

    @staticmethod
    def size_mib(text: str) -> int:
        if text == "rest":
            return 0
        match = re.fullmatch(r"([0-9]{1,7})([MG])", text.upper())
        if not match or not int(match.group(1)):
            raise PlanError(f"size must look like 500M, 20G or rest (got {text})")
        return int(match.group(1)) * (1024 if match.group(2) == "G" else 1)

    def command(self, words: list[str], parts: list[Partition], entries: list[dict],
                encryption: bool) -> None:
        verb, args = words[0], words[1:]

        def target() -> Partition:
            if not args or not args[0].isdigit() or not 1 <= int(args[0]) <= len(parts):
                raise PlanError("which partition? give its number")
            return parts[int(args[0]) - 1]

        def replace(entry: dict | None, partuuid: str) -> None:
            entries[:] = [e for e in entries if e.get("partuuid") != partuuid]
            if entry:
                entries.append(entry)

        def formatted(entry: dict, filesystem: str, mount: str) -> dict:
            entry["filesystem"] = filesystem
            if filesystem == "swap" and not mount:
                mount = "swap"
            if mount:
                if not valid_mount(mount):
                    raise PlanError(f"{mount} is not an offered mount point")
                entry["mount"] = mount
                if encryption and mount != "/boot":
                    entry["encrypt"] = True
            return entry

        if verb == "add" and len(args) in (2, 3):
            entries.append(formatted({"action": "create", "size_mib": self.size_mib(args[0])},
                                     args[1], args[2] if len(args) == 3 else ""))
        elif verb == "format" and len(args) in (2, 3):
            part = target()
            replace(formatted({"action": "format", "partuuid": part.partuuid}, args[1],
                              args[2] if len(args) == 3 else ""), part.partuuid)
        elif verb == "use" and len(args) == 2:
            part = target()
            replace({"action": "keep", "partuuid": part.partuuid, "mount": args[1]},
                    part.partuuid)
        elif verb == "resize" and len(args) == 2:
            part = target()
            replace({"action": "resize", "partuuid": part.partuuid,
                     "size_mib": self.size_mib(args[1])}, part.partuuid)
        elif verb in ("delete", "keep") and len(args) == 1:
            part = target()
            replace({"action": "delete", "partuuid": part.partuuid} if verb == "delete" else None,
                    part.partuuid)
        else:
            raise PlanError("unknown command (help lists them)")

    def manual(self, disk: Disk, table: dict) -> None:
        self.common(table)
        entries: list[dict] = []
        parts = [p for d in self.inventory.disks if not d.live for p in d.partitions]
        self.say(self.HELP)
        while True:
            self.say(f"\n  Partitions ({disk.path} is the target disk):")
            by_uuid = {e.get("partuuid"): e for e in entries}
            for index, part in enumerate(parts, 1):
                entry = by_uuid.get(part.partuuid)
                change = (" ".join(str(entry[k]) for k in ("action", "filesystem", "mount",
                                                           "size_mib") if k in entry)
                          if entry else "")
                self.say(f"    {index}) {part.describe()}" + (f"   -> {change}" if change else ""))
            for entry in (e for e in entries if e["action"] == "create"):
                size = format_size(entry["size_mib"] * MIB) if entry["size_mib"] else "the rest"
                self.say(f"    +  new {size} {entry['filesystem']} {entry.get('mount', '')}")
            for start, size in disk_free_regions(disk):
                self.say(f"    free now: {format_size(size)} at {format_size(start)}")
            words = self.ask("  disk> ").split()
            if not words:
                continue
            if words[0] == "help":
                self.say(self.HELP)
            elif words[0] == "reset":
                entries.clear()
            elif words[0] == "done":
                table["partitions"] = entries
                swap_listed = any(e.get("mount") == "swap" for e in entries)
                trial = dict(table)
                try:
                    # say what is missing before asking anything else
                    build({**table, "swap": "partition" if swap_listed else "zram"},
                          self.inventory, self.context)
                    self.swap(trial, partition_listed=swap_listed)
                    build(trial, self.inventory, self.context)
                except (PlanError, RequestError) as e:
                    self.say(f"  ! {e}")
                    continue
                table.update(trial)
                return
            else:
                before = [dict(e) for e in entries]
                try:
                    self.command(words, parts, entries, table["encryption"])
                    build({**table, "swap": "partition" if any(
                        e.get("mount") == "swap" for e in entries) else "zram",
                        "partitions": entries}, self.inventory, self.context, draft=True)
                except (PlanError, RequestError) as e:
                    entries[:] = before
                    self.say(f"  ! {e}")

    # ------------------------------------------------------------ whole flow
    def run(self) -> tuple[dict, Plan]:
        disk = self.disk()
        self.say("\n  Install mode:")
        layout = self.choose("Mode", ("erase", "alongside", "manual"), (
            "erase the whole disk (everything on it is lost)",
            "alongside what is there (free space, or shrink a partition)",
            "manual partitioning"))
        table: dict = {"device": disk.path, "layout": layout, "table": disk.fingerprint()}
        if layout == "erase":
            self.guided(table)
        elif layout == "alongside":
            self.alongside(disk, table)
        else:
            self.manual(disk, table)
        plan = build(table, self.inventory, self.context)
        self.say("")
        self.say(plan.text())
        return table, plan


def run(inventory: Inventory, context: Context, ask: Ask = input,
        say: Callable[[str], None] = print) -> str:
    table, _ = Wizard(inventory, context, ask, say).run()
    return toml_table(table)
