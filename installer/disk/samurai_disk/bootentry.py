"""The firmware boot entry of the new system. Needed whenever another system's entry would
otherwise start first, and the only way to boot a loader outside ``EFI/BOOT``."""
from __future__ import annotations

import re

from .run import Runner

# not "Samurai OS": the Secure Boot tool owns, replaces and deletes entries of that name
LABEL = "SamuraiOS"
# bootloaders whose installers write no entry of their own (GRUB and rEFInd do)
LOADERS = {"limine": r"\EFI\BOOT\BOOTX64.EFI", "systemd-boot": r"\EFI\systemd\systemd-bootx64.efi"}
SHARED_LIMINE_LOADER = r"\EFI\samurai\limine_x64.efi"


def loader_for(bootloader: str, shared: bool) -> str:
    if bootloader == "limine" and shared:
        return SHARED_LIMINE_LOADER
    return LOADERS.get(bootloader, "")


def stale_entries(listing: str, partuuid: str) -> list[str]:
    """Numbers of our own earlier entries for this partition (``efibootmgr -v`` output)."""
    found = []
    for line in listing.splitlines():
        match = re.match(r"Boot([0-9A-Fa-f]{4})\*?\s+(.*)", line)
        if not match:
            continue
        rest = match.group(2)
        label = rest.split("\t")[0].split(" HD(")[0].strip()
        if label == LABEL and partuuid.lower() in rest.lower():
            found.append(match.group(1))
    return found


def create(runner: Runner, disk: str, number: str, partuuid: str, loader: str) -> None:
    listing = runner.capture(["efibootmgr", "-v"])
    for entry in stale_entries(listing, partuuid):
        runner.run(["efibootmgr", "-q", "-b", entry, "-B"])
    # --create also puts the entry first in the boot order; every other entry stays
    runner.run(["efibootmgr", "-q", "--create", "--disk", disk, "--part", number,
                "--label", LABEL, "--loader", loader])
