"""Builds the evil-maid proof-of-concept ESP tree used by test_secureboot_evilmaid.py.

Downloads the REAL, official Debian `shim-signed` and `grub-efi-amd64-signed` .deb packages into
their own fresh, empty directory (never run as a program), verifies them against pinned sha256
checksums, extracts only the signed PE binaries with `dpkg-deb`, and builds an additive-only
"foreign initrd" (one oneshot systemd unit that logs a marker; no secret capture, no network,
nothing overwritten — see test_secureboot_evilmaid.py's module docstring).

Nothing here is committed: callers get a fresh tempdir and should discard it when done.
"""
from __future__ import annotations

import hashlib
import pathlib
import subprocess
import tempfile
import urllib.request

MARKER = "SAMURAI-EVIL-INITRD-RAN"

# Pinned 2026-11-30 against https://deb.debian.org/debian/dists/trixie/main/binary-amd64/Packages.xz
DEBS = [
    ("https://deb.debian.org/debian/pool/main/g/grub-efi-amd64-signed/"
     "grub-efi-amd64-signed_1+2.12+9+deb13u4_amd64.deb",
     "9090ac76b1bb4d009298583c6e5af1e7b2cae8bce96a40d42a271eb2f750b536"),
    ("https://deb.debian.org/debian/pool/main/s/shim-signed/"
     "shim-signed_1.51~1+deb13u1+16.1-2~deb13u1_amd64.deb",
     "3c802fa303c0e6bf126adee74028d1042e3120360d159c2c05181dc9b2f61005"),
]

GRUB_CFG = """\
# Samurai OS Secure Boot evil-maid PoC (test only): official Debian-signed shim+grub chainload
# the already-signed samurai UKI with an extra, UNSIGNED initrd merged in via systemd-stub's
# "previous initrd" protocol.
insmod chain
insmod part_gpt
insmod fat
set root=(hd0,gpt1)
echo "SAMURAI-POC: loading extra unsigned initrd"
initrd /EFI/debian/evil-initrd.img
echo "SAMURAI-POC: chainloading the signed samurai UKI"
chainloader /EFI/Linux/samurai-linux.efi
boot
"""


def _fetch_verified(url: str, sha256: str, dest: pathlib.Path) -> None:
    with urllib.request.urlopen(url, timeout=60) as resp:  # nosec: pinned, checksummed below
        data = resp.read()
    got = hashlib.sha256(data).hexdigest()
    if got != sha256:
        raise RuntimeError(f"{url}: sha256 mismatch (got {got}, want {sha256})")
    dest.write_bytes(data)


def _marker_initrd(path: pathlib.Path) -> None:
    """A cpio that ONLY adds one oneshot unit; nothing is overwritten or removed."""
    with tempfile.TemporaryDirectory() as tmp:
        root = pathlib.Path(tmp)
        unit_dir = root / "usr/lib/systemd/system"
        wants_dir = unit_dir / "sysinit.target.wants"
        wants_dir.mkdir(parents=True)
        (unit_dir / "samurai-poc-marker.service").write_text(
            "[Unit]\n"
            "Description=Samurai Secure Boot evil-maid PoC marker (test only, no secrets touched)\n"
            "DefaultDependencies=no\n"
            "Before=sysinit.target\n\n"
            "[Service]\n"
            "Type=oneshot\n"
            f"ExecStart=/bin/sh -c 'echo {MARKER} > /dev/kmsg; "
            f"echo {MARKER} > /dev/console 2>/dev/null || true'\n"
            "RemainAfterExit=yes\n\n"
            "[Install]\n"
            "WantedBy=sysinit.target\n"
        )
        (wants_dir / "samurai-poc-marker.service").symlink_to("../samurai-poc-marker.service")
        names = subprocess.run(
            ["find", ".", "-mindepth", "1"], cwd=root, capture_output=True, text=True, check=True
        ).stdout
        with open(path, "wb") as out:
            subprocess.run(
                ["cpio", "-o", "-H", "newc"], cwd=root, input=names.encode(), stdout=out,
                stderr=subprocess.PIPE, check=True,
            )


def build(workdir: pathlib.Path) -> pathlib.Path:
    """Returns a fresh directory holding shimx64.efi, grubx64.efi, grub.cfg, evil-initrd.img."""
    debs_dir = workdir / "debs"
    extract_dir = workdir / "extracted"
    esp_dir = workdir / "esp"
    for d in (debs_dir, extract_dir, esp_dir):
        d.mkdir(parents=True)

    for url, sha256 in DEBS:
        name = url.rsplit("/", 1)[-1]
        deb = debs_dir / name
        _fetch_verified(url, sha256, deb)
        out = extract_dir / name
        out.mkdir()
        subprocess.run(["dpkg-deb", "-x", str(deb), str(out)], check=True)

    shim = next(extract_dir.rglob("shimx64.efi.signed"))
    grub = next(extract_dir.rglob("grubx64.efi.signed"))
    (esp_dir / "shimx64.efi").write_bytes(shim.read_bytes())
    (esp_dir / "grubx64.efi").write_bytes(grub.read_bytes())
    (esp_dir / "grub.cfg").write_text(GRUB_CFG)
    _marker_initrd(esp_dir / "evil-initrd.img")
    return esp_dir
