"""``samurai rescue`` picks the boot partition the install's own fstab names, never just
"the first EFI partition" (with a second system on the disk that is the other one's)."""
from __future__ import annotations

import os
import subprocess

import pytest

from conftest import REPO

RESCUE = REPO / "updates" / "samurai-rescue"


def function(name: str) -> str:
    text = RESCUE.read_text()
    start = text.index(f"\n{name}() {{")
    return text[start:text.index("\n}\n", start) + 3]


def find_esp(tmp_path, fstab: str | None, blkid: str, lsblk_esps: str) -> str:
    fake = tmp_path / "bin"
    fake.mkdir(exist_ok=True)
    (fake / "blkid").write_text(f"#!/bin/sh\nprintf '%s' '{blkid}'\n")
    (fake / "lsblk").write_text(
        "#!/bin/sh\ncase \"$2\" in\n"
        "NAME,PKNAME) echo 'vda7 vda' ;;\n"
        f"*) printf '{lsblk_esps}' ;;\nesac\n")
    for tool in fake.iterdir():
        tool.chmod(0o755)
    if fstab is not None:
        (tmp_path / "etc").mkdir(exist_ok=True)
        (tmp_path / "etc" / "fstab").write_text(fstab)
    script = (f"set -euo pipefail\nMOUNT_DIR='{tmp_path}'\nCRYPT_DEV=/dev/vda7\n"
              f"{function('find_esp')}\nfind_esp\n")
    done = subprocess.run(["bash", "-c", script], capture_output=True, text=True, check=True,
                          env={**os.environ, "PATH": f"{fake}:{os.environ['PATH']}"})
    return done.stdout


TWO = "vda1 EFI System\\nvda5 EFI System\\n"


def test_the_fstab_decides(tmp_path):
    fstab = "# x\nUUID=ABCD-1234 /boot vfat fmask=0077 0 2\n"
    assert find_esp(tmp_path, fstab, "/dev/vda5", TWO) == "vda5"


def test_a_named_but_missing_partition_is_never_replaced_by_a_guess(tmp_path):
    fstab = "UUID=ABCD-1234 /boot vfat defaults 0 2\n"
    assert find_esp(tmp_path, fstab, "", "vda1 EFI System\\n") == ""


@pytest.mark.parametrize("listed, expected", [("vda1 EFI System\\n", "vda1"), (TWO, "")])
def test_without_an_fstab_only_a_single_candidate_counts(tmp_path, listed, expected):
    assert find_esp(tmp_path, None, "", listed) == expected


def test_the_install_is_found_by_its_partition_name():
    text = function("find_install")
    assert "PARTLABEL=samurai-root" in text and "SAMURAI_RESCUE_ROOT" in text


def test_rescue_never_mounts_a_foreign_boot_partition_for_writing():
    assert "mount -o ro \"$dev\" /esp" in function("find_keyfile")
