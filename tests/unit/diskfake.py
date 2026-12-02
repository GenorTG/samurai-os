"""Made-up machines for the disk planner and executor tests: lsblk answers, and real GPT
tables inside plain image files that ``sfdisk`` can edit without root."""
from __future__ import annotations

import json
import pathlib
import sys

from conftest import REPO

sys.path.insert(0, str(REPO / "installer" / "disk"))

from samurai_disk import inventory as inv  # noqa: E402

GiB, MiB = inv.GIB, inv.MIB


def uid(number: int) -> str:
    return f"00000000-0000-4000-8000-{number:012d}"


def part(number: int, start_mib: int, size_mib: int, disk: str = "vda", parttype: str = "",
         fstype: str = "", label: str = "", partuuid: int = 0, **extra) -> dict:
    sep = "p" if disk[-1].isdigit() else ""
    return {"name": f"{disk}{sep}{number}", "path": f"/dev/{disk}{sep}{number}", "type": "part",
            "start": start_mib * MiB // 512, "size": size_mib * MiB,
            "partuuid": uid(partuuid or number), "parttype": parttype or inv.LINUX_TYPE,
            "fstype": fstype or None, "label": label or None,
            "uuid": f"fs-{disk}{number}" if fstype else None, "mountpoints": [None], **extra}


def disk(name: str = "vda", size_gib: int = 200, parts: list[dict] | None = None,
         pttype: str | None = "gpt", **extra) -> dict:
    return {"name": name, "path": f"/dev/{name}", "type": "disk", "size": size_gib * GiB,
            "model": "Test disk", "serial": f"serial-{name}", "pttype": pttype,
            "ptuuid": f"table-{name}", "log-sec": 512, "ro": False, "rm": False,
            "mountpoints": [None], "children": parts or [], **extra}


def machine(*disks: dict, live: str = "") -> inv.Inventory:
    return inv.parse(json.dumps({"blockdevices": list(disks)}), live)


def windows_parts() -> list[dict]:
    """A computer with Windows: small ESP, reserved, system, recovery, then free space."""
    return [part(1, 1, 100, parttype=inv.ESP_TYPE, fstype="vfat", label="SYSTEM"),
            part(2, 101, 16, parttype=inv.MSR_TYPE),
            part(3, 117, 90 * 1024, parttype=inv.WINDOWS_DATA_TYPE, fstype="ntfs",
                 label="Windows"),
            part(4, 117 + 90 * 1024, 800, parttype=inv.WINDOWS_RECOVERY_TYPE, fstype="ntfs",
                 label="Recovery")]


def image_inventory(image: pathlib.Path, table: dict, fstypes: dict[str, str]) -> inv.Inventory:
    """The inventory of an image file from ``sfdisk --json`` (what lsblk would report)."""
    size = image.stat().st_size
    children = []
    for entry in table.get("partitions", []):
        uuid = entry["uuid"].lower()
        number = int(entry["node"][len(str(image)):])
        children.append({
            "name": f"img{number}", "path": entry["node"], "type": "part",
            "start": entry["start"], "size": entry["size"] * table.get("sectorsize", 512),
            "partuuid": uuid, "parttype": entry["type"].lower(),
            "partlabel": entry.get("name"), "fstype": fstypes.get(uuid),
            "uuid": f"fs-{number}" if uuid in fstypes else None, "mountpoints": [None]})
    return machine({"name": "img", "path": str(image), "type": "disk", "size": size,
                    "pttype": table.get("label"), "ptuuid": table.get("id"), "log-sec": 512,
                    "mountpoints": [None], "children": children})
