"""`samurai rescue rollback` from the live ISO, with Secure Boot set up and without it.

The "bad update" after the snapshot is a real one: the snapshot holds an older Arch kernel (from the
Arch Linux Archive), then the kernel is upgraded to the current version, a second kernel is
installed and made the default, and the boot files are destroyed. After the rollback the machine
must boot the snapshot's kernel with that kernel's modules, and the power is cut the moment the
tool says "Reboot now".

  SAMURAI_TEST_REPO_RESCUE=1  run this checkout's updates/samurai-rescue instead of the ISO's
"""
from __future__ import annotations

import os
import re
import pathlib
import shutil

import secureboot_lab as lab
import test_secureboot as sb
from conftest import REPO
from vm import WORK

OLD_KERNEL = "https://archive.archlinux.org/packages/l/linux/linux-7.2.9.arch1-1-x86_64.pkg.tar.zst"
OLD_RELEASE = "7.2.9-arch1-1"


def upgrade_tools(g: sb.Guest, mirror) -> None:
    """Install the samurai-tools package under test over whatever the base disk has."""
    pkg = lab.tools_package()
    shutil.copy(pkg, mirror.dir / pkg.name)
    g.run(f"curl -fsS -o /tmp/{pkg.name} http://10.0.2.2:8966/{pkg.name} && "
          f"pacman -U --noconfirm /tmp/{pkg.name} >/tmp/tools.log 2>&1 || {{ tail -30 /tmp/tools.log; false; }}",
          timeout=900)


def snapshot(g: sb.Guest, label: str) -> str:
    g.run(f"samurai snap create {label}", timeout=300)
    out = g.run(f"snapper -c root --csvout list --columns number,description | grep ',{label}$' | cut -d, -f1")
    return out.split()[-1]


def old_kernel_then_snapshot(g: sb.Guest) -> str:
    g.run(f"pacman -U --noconfirm {OLD_KERNEL} >/tmp/k.log 2>&1 || {{ tail -30 /tmp/k.log; false; }}", timeout=900)
    g.reboot()
    assert g.run("uname -r").strip() == OLD_RELEASE
    return snapshot(g, "good-old-kernel")


def bad_update(g: sb.Guest) -> None:
    g.run("pacman -S --noconfirm linux >/tmp/k.log 2>&1 || { tail -30 /tmp/k.log; false; }", timeout=900)
    g.run("samurai kernel install linux-lts --yes >/tmp/k.log 2>&1 || { tail -40 /tmp/k.log; false; }", timeout=900)
    g.run("samurai kernel default linux-lts && touch /etc/after-snapshot", timeout=600)
    g.reboot()
    assert "lts" in g.run("uname -r")
    assert OLD_RELEASE not in g.run("ls /usr/lib/modules")


def rescue(mirror, r: sb.Guest, args: str) -> tuple[int, str]:
    tool = "samurai rescue"
    if os.environ.get("SAMURAI_TEST_REPO_RESCUE"):
        shutil.copy2(REPO / "updates" / "samurai-rescue", mirror.dir / "samurai-rescue")
        r.run("curl -fsS http://10.0.2.2:8966/samurai-rescue -o /tmp/samurai-rescue")
        tool = "bash /tmp/samurai-rescue"
    else:
        r.run("sha256sum /usr/local/bin/samurai-rescue", ok=False)
    code, out = r.ga.exec(f"{tool} {args} 2>&1", timeout=900, check=False)
    r.vm.serial_read(max_wait=0.5)
    print(f"$ {tool} {args}\n{out[-5000:]}[rc={code}]", flush=True)
    return code, out


def nothing_mounted(r: sb.Guest) -> None:
    out = r.run("findmnt -rn -S /dev/vda1; findmnt -rn -S /dev/mapper/samurai-root; echo END")
    assert out.strip() == "END", f"rollback left the install mounted: {out}"


def rolled_back(g: sb.Guest) -> None:
    assert g.run("uname -r").strip() == OLD_RELEASE, "not the snapshot's kernel"
    g.run(f"test ! -e /etc/after-snapshot && test -d /usr/lib/modules/{OLD_RELEASE} && modprobe -v loop")
    assert not g.run("systemctl --failed --no-legend").strip()


def test_rescue_rollback_secure_boot(mirror):
    disk, fw = lab.fresh(mirror, "rb-sb")
    off = WORK / "rb-sb-fw-off.fd"
    sb._step("snapshot with an older kernel, then the bad update")
    with lab.machine("rb-sb", disk, fw) as g:
        g.verified()
        upgrade_tools(g, mirror)
        pre_setup = g.run("snapper -c root --csvout list --columns number,description | grep -i 'secure boot' "
                          "| head -1 | cut -d, -f1").strip()
        good = old_kernel_then_snapshot(g)
        g.verified()
        # a snapshot as one from before the support would look
        g.run("mv /usr/lib/initcpio/post/samurai-secureboot /root/hook.keep")
        unsupported = snapshot(g, "no-sb-support")
        g.run("mv /root/hook.keep /usr/lib/initcpio/post/samurai-secureboot")
        bad_update(g)
        g.verified()
        g.run(f"for f in {sb.DEFAULT} {sb.ESP}/samurai-*.efi; do "
              "dd if=/dev/urandom of=$f bs=4096 seek=20 count=4 conv=notrunc status=none; done; sync")

    sb._step("Secure Boot off, live ISO: refusal first, then the rollback; power cut at 'Reboot now'")
    lab.firmware_secure_boot(fw, off, on=False)
    with lab.live_iso("rb-sb-live", disk, off) as r:
        code, out = rescue(mirror, r, f"rollback {unsupported}")
        assert code != 0 and "predates the Secure Boot support" in out, out
        r.run("samurai rescue unmount", ok=False)
        code, out = rescue(mirror, r, f"rollback {good}")
        assert code == 0 and "Rollback staged" in out, out[-3000:]
        assert not re.search(r"WARNING: (rollback|rescue):", out), out[-3000:]
        nothing_mounted(r)
        r.ga.close()
        r.ga = None
        lab.power_cut(r.vm)
    lab.firmware_secure_boot(off, fw, on=True)

    sb._step("Secure Boot on: the restored system boots verified")
    with lab.machine("rb-sb-back", disk, fw) as g:
        g.verified()
        rolled_back(g)
        g.run("samurai security secureboot status; efibootmgr; ls -l /boot/EFI/Linux; cat /etc/samurai/secureboot.conf")
        g.run(f"test ! -e {sb.ESP}/samurai-linux-lts.efi && grep -qx default=linux /etc/samurai/secureboot.conf")
        assert "linux-lts" not in g.run("efibootmgr")
        assert g.current() == g.entry("Samurai OS")
        g.run("systemctl is-enabled samurai-secureboot-bless.service")
        g.reboot()
        g.verified()

    sb._step(f"rollback to the snapshot setup itself took (#{pre_setup}, before Secure Boot was set up)")
    assert pre_setup.isdigit(), pre_setup
    lab.firmware_secure_boot(fw, off, on=False)
    with lab.live_iso("rb-sb-live2", disk, off) as r:
        code, out = rescue(mirror, r, f"rollback {pre_setup}")
        assert code == 0 and "Rollback staged" in out and not re.search(r"WARNING: (rollback|rescue):", out), out[-3000:]
        nothing_mounted(r)
    lab.firmware_secure_boot(off, fw, on=True)
    with lab.machine("rb-sb-pre", disk, fw) as g:
        g.verified()
        g.run("samurai security secureboot status; systemctl --failed --no-legend")
        assert g.run("systemctl is-enabled samurai-secureboot-bless.service", ok=False).strip() == "enabled", \
            "the last good image is no longer kept after a rollback to the pre-setup snapshot"
    disk.unlink()


def test_rescue_rollback_without_secure_boot(mirror):
    disk = lab.base_disk.overlay(lab.base(mirror), "rb-plain")
    with lab.machine("rb-plain", disk) as g:
        g.run("printf 'Server = https://geo.mirror.pkgbuild.com/$repo/os/$arch\\n' > /etc/pacman.d/mirrorlist && "
              "pacman -Syu --noconfirm >/tmp/syu.log 2>&1 || { tail -30 /tmp/syu.log; false; }", timeout=900)
        upgrade_tools(g, mirror)
        good = old_kernel_then_snapshot(g)
        bad_update(g)
        g.run("cat /boot/limine/limine.conf")
        g.run("for f in /boot/initramfs-*.img; do dd if=/dev/zero of=$f bs=1M count=8 conv=notrunc status=none; done; sync")
    with lab.live_iso("rb-plain-live", disk, None) as r:
        code, out = rescue(mirror, r, f"rollback {good}")
        assert code == 0 and "Rollback staged" in out and not re.search(r"WARNING: (rollback|rescue):", out), out[-3000:]
        nothing_mounted(r)
        r.ga.close()
        r.ga = None
        lab.power_cut(r.vm)
    with lab.machine("rb-plain-back", disk) as g:
        g.run("cat /boot/limine/limine.conf; uname -r; ls /boot")
        rolled_back(g)
        g.run("samurai boot sync --check")
    disk.unlink()
