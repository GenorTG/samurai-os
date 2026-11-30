"""A real kernel version upgrade, and CachyOS + zen kernels (image sizes vs the 2 GiB ESP).

ADR-0010's enough_space() estimates the signed images from the installed vmlinuz/initrd sizes
before they exist; CachyOS and zen kernels carry far more built-in modules than the plain `linux`
kernel used by every other Secure Boot VM test, so this is the one scenario that can actually
overflow the ESP (spec 06's 2 GiB, sized "kernels each snapshot entry needs"). Installs with the
RELEASE default kernel set (not the harness's plain-`linux` override).
"""
from __future__ import annotations

import pathlib
import re
import shutil
import subprocess

import pytest

import secureboot_lab as lab
import test_secureboot as sb
from conftest import INSTALL_TIMEOUT, REPO, find_iso, password_hash, with_test_autokey
from test_secureboot_rollback import OLD_KERNEL
from vm import VM, WORK

USER = "samurai"


def cachyos_zen_profile(mirror) -> None:
    """The release default profile (cachyos+zen, Limine, no desktop: CLI-only so the install
    stays fast — the ESP math does not depend on the desktop)."""
    default = (REPO / "installer" / "profile-default.toml").read_text()
    new_user = (f'[user]\nname = "{USER}"\nshell = "bash"\ngroups = ["wheel"]\n'
                f'password_hash = "{password_hash()}"\n')
    profile = re.sub(r"\[user\].*?(?=\n\[|\Z)", new_user, default, flags=re.S)
    from conftest import without_software
    profile = without_software(profile)
    assert 'kernels = ["linux-cachyos", "linux-zen"]' in profile, "release default kernel set changed"
    (mirror.dir / "profile-kernels.toml").write_text(with_test_autokey(profile))


def install(mirror, disk: pathlib.Path) -> None:
    cachyos_zen_profile(mirror)
    disk.unlink(missing_ok=True)
    subprocess.run(["qemu-img", "create", "-f", "qcow2", str(disk), "24G"], check=True)
    vm = VM("kern-inst", iso=str(find_iso()), disk=str(disk), ram="6144")
    vm.start()
    ok = False
    try:
        vm.serial_connect()
        vm.login_root(timeout=280)
        ga = vm.ensure_qga()
        _, out = ga.exec(
            "curl -fsSL http://10.0.2.2:8966/profile-kernels.toml -o /tmp/p.toml && "
            "SAMURAI_TEST_AUTOKEY=1 SAMURAI_SERIAL_CONSOLE=1 samurai-install --profile /tmp/p.toml "
            "--disk /dev/vda --yes >/dev/null 2>&1; rc=$?; echo INSTALL-RC=$rc; "
            "[ $rc -eq 0 ] || tail -n 80 /var/log/samurai/install.log; sync",
            timeout=INSTALL_TIMEOUT, check=False)
        print(out[-4000:], flush=True)
        ok = "INSTALL-RC=0" in out
        ga.close()
    finally:
        vm.stop()
        if not ok:
            disk.unlink(missing_ok=True)
    assert ok, "cachyos+zen install failed"


def test_secure_boot_with_cachyos_and_zen_kernels(mirror):
    pkg = lab.tools_package()
    shutil.copy(pkg, mirror.dir / pkg.name)
    sb._firmware_image()
    base = WORK / "kernels-base.qcow2"
    if not base.is_file():
        tmp = base.with_suffix(".tmp.qcow2")
        install(mirror, tmp)
        tmp.rename(base)
    import base_disk
    disk = base_disk.overlay(base, "kernels")
    fw = WORK / "kernels-fw.fd"
    fw.unlink(missing_ok=True)
    with lab.machine("kernels", disk, fw) as g:
        before = g.run("df -B1 --output=avail /boot | tail -1").strip()
        out = g.run("samurai kernel list --json 2>/dev/null || samurai kernel list", ok=False)
        print("installed kernels:", out)
        assert "cachyos" in out and "zen" in out, f"release default kernels missing: {out}"
        plan = g.run("samurai security secureboot setup --dry-run")
        print(plan)
        avail_mib = int(before) >> 20
        sizes = g.run("du -ch /boot/vmlinuz-* /boot/initramfs-*.img 2>/dev/null | tail -1")
        print(f"ESP free before setup: {avail_mib} MiB; kernel+initramfs on disk: {sizes.strip()}")

        assert g.run("od -An -tu1 -j4 /sys/firmware/efi/efivars/SetupMode-8be4df61-93ca-11d2-aa0d-00e098032b8c").split() == ["1"], \
            "the secboot-capable firmware is not in setup mode"
        sb._step("setting up Secure Boot with both large kernels installed")
        out = g.run(f"curl -fsS -o /tmp/{pkg.name} http://10.0.2.2:8966/{pkg.name} && "
                    f"pacman -U --noconfirm /tmp/{pkg.name} >/tmp/t.log 2>&1 || {{ tail -30 /tmp/t.log; false; }}",
                    timeout=900)
        out = g.run("samurai security secureboot setup --yes", timeout=900)
        print(out)
        g.run("samurai security secureboot verify")
        after = int(g.run("df -B1 --output=avail /boot | tail -1").strip())
        used_mib = (int(before) - after) >> 20
        g.run("ls -la /boot/EFI/Linux")
        signed_total = g.run("du -ch /boot/EFI/Linux 2>/dev/null | tail -1")
        print(f"ESP used by the signed chain: {used_mib} MiB ({signed_total.strip()}); "
              f"free after setup: {after >> 20} MiB")
        assert after > 50 * (1 << 20), f"the ESP is nearly full after setup: {after >> 20} MiB free"
        g.reboot()
        g.verified()

        sb._step("boot each kernel from the firmware menu")
        for label in ("Samurai OS (linux-cachyos)", "Samurai OS (linux-zen)"):
            number = g.entry(label)
            g.run(f"efibootmgr -q --bootnext {number}")
            g.reboot()
            g.verified()
            kernel = "zen" if "zen" in label else "cachyos"
            assert kernel in g.run("uname -r"), f"{label} did not boot its own kernel"

        sb._step("a real kernel version upgrade: an older zen build, then pacman -Syu to current")
        # zen's own archive naming is "<ver>.zenN-<pkgrel>", not "<ver>.archN-<pkgrel>" (confirmed
        # against archive.archlinux.org/packages/l/linux-zen/ 2026-11-30: linux-zen-7.2.9.zen1-1
        # exists; the naive .replace() used to build this URL produced a 404)
        old_zen = ("https://archive.archlinux.org/packages/l/linux-zen/"
                   "linux-zen-7.2.9.zen1-1-x86_64.pkg.tar.zst")
        rc = g.run(f"curl -fsSL -o /dev/null -w '%{{http_code}}' {old_zen}", ok=False).strip()
        assert rc == "200", f"the pinned old linux-zen build is not reachable (rc={rc}): {old_zen}"
        old_sig = g.run(f"sha256sum {sb.ESP}/samurai-linux-zen.efi")
        g.run(f"pacman -U --noconfirm {old_zen} >/tmp/k.log 2>&1 || {{ tail -30 /tmp/k.log; false; }}",
              timeout=900)
        # cachyos stays the default: choose zen for this boot
        g.run(f"efibootmgr -q --bootnext {g.entry('Samurai OS (linux-zen)')}")
        g.reboot()
        g.verified()
        assert "7.2.9" in g.run("uname -r") and "zen" in g.run("uname -r")
        assert g.run(f"sha256sum {sb.ESP}/samurai-linux-zen.efi") != old_sig, \
            "downgrading to the old zen build did not re-sign the image"
        old_sig = g.run(f"sha256sum {sb.ESP}/samurai-linux-zen.efi")
        g.run("pacman -S --noconfirm linux-zen >/tmp/k.log 2>&1 || { tail -40 /tmp/k.log; false; }",
              timeout=900)
        assert g.run(f"sha256sum {sb.ESP}/samurai-linux-zen.efi") != old_sig, \
            "the upgrade back to current did not re-sign the image"
        g.run("samurai security secureboot verify")
        g.run("samurai kernel default linux-cachyos")
        g.reboot()
        g.verified()
        assert "cachyos" in g.run("uname -r")
    disk.unlink()
    fw.unlink(missing_ok=True)
