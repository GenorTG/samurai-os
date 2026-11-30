"""systemd-boot and GRUB installs on real CachyOS kernels (spec 04, spec 11): install a second
kernel, switch to it, edit the menu, remove it, and reboot after every change that matters.

  SAMURAI_TEST_ISO=/abs/online.iso pytest -q -s test_boot_loaders.py

SAMURAI_TEST_TOOLS_PKG=/abs/samurai-tools-...pkg.tar.zst additionally checks the removal of the
default entry again with that build (the published one is observed first).
"""
from __future__ import annotations

import json
import os
import pathlib
import shutil

import pytest

from conftest import MIRROR_URL, find_iso
from lean_install import Checks, first_boot, install_live, lean_profile, reboot, wait_agent
from vm import VM

MAIN, LTS = "linux-cachyos", "linux-cachyos-lts"
PARAM = "samurai.vmtest=1"


def run(ga, cmd: str, timeout: float = 900) -> tuple[int, str]:
    return ga.exec(f"{{ {cmd} ; }} 2>&1", timeout=timeout, check=False)


def kernel_is(ga, flavour: str) -> tuple[bool, str]:
    release = run(ga, "uname -r")[1].strip()
    lts = release.endswith("-cachyos-lts")
    return (lts if flavour == LTS else release.endswith("-cachyos")), release


@pytest.mark.parametrize("loader", ["systemd-boot", "grub"])
def test_loader(mirror, loader):
    check = Checks(loader)
    lean_profile(mirror, f"profile-{loader}.toml", kernels=f'["{MAIN}"]', bootloader=f'"{loader}"')
    vm = VM(f"loader-{loader}", iso=str(find_iso()), disk_size="24G")
    try:
        install_live(vm, f"profile-{loader}.toml", "SAMURAI_TEST_AUTOKEY=1 SAMURAI_SERIAL_CONSOLE=1")
        first_boot(vm)
        ga = wait_agent(vm, 360)
        ok, release = kernel_is(ga, MAIN)
        check(ok, "first boot runs the CachyOS kernel", release)
        state = json.loads(run(ga, "samurai boot get --json")[1])
        check(state["bootloader"].lower() == loader, "samurai boot names the loader", str(state))
        print(run(ga, "efibootmgr; ls /boot /boot/EFI /boot/EFI/*; pacman -Q samurai-tools")[1])

        rc, out = run(ga, f"samurai kernel install {LTS}")
        check(rc == 0, "kernel install", out[-600:])
        rc, out = run(ga, "samurai boot sync --check")
        check(rc == 0, "menu in step after the install (pacman hook)", out)
        if loader == "systemd-boot":
            switching_systemd_boot(vm, ga, check)
        else:
            switching_grub(vm, ga, check)
    finally:
        vm.stop()
    check.done()


def switching_systemd_boot(vm: VM, ga, check: Checks) -> None:
    out = run(ga, "ls /boot/loader/entries; bootctl list --no-pager")[1]
    check(f"samurai-{LTS}.conf" in out, "systemd-boot entry for the new kernel", out[-900:])
    for kernel in (LTS, MAIN, LTS):
        rc, out = run(ga, f"samurai kernel default {kernel}")
        check(rc == 0, f"kernel default {kernel}", out)
        ga = reboot(vm, ga)
        ok, release = kernel_is(ga, kernel)
        check(ok, f"reboot starts {kernel}", release)
    listed = json.loads(run(ga, "samurai kernel list --json")[1])
    check(listed["running"] == LTS and listed["default"] == LTS, "kernel list agrees", str(listed)[:300])
    rc, out = run(ga, f"samurai kernel remove {LTS}")
    check(rc != 0 and "running kernel" in out, "removing the running kernel is refused", out)

    rc, out = run(ga, f"samurai boot set param add {PARAM}")
    check(rc == 0, "param add", out)
    rc, out = run(ga, "samurai boot set timeout 7; cat /boot/loader/loader.conf")
    check("timeout 7" in out, "menu timeout written", out)
    rc, out = run(ga, "samurai boot set param remove root")
    check(rc != 0, "removing root= is refused", out)
    ga = reboot(vm, ga)
    cmdline = run(ga, "cat /proc/cmdline")[1]
    check(PARAM in cmdline.split(), "added parameter is on the running command line", cmdline)
    rc, out = run(ga, f"samurai boot set param remove {PARAM}")
    check(rc == 0, "param remove", out)
    ga = reboot(vm, ga)
    cmdline = run(ga, "cat /proc/cmdline")[1]
    check(PARAM not in cmdline, "removed parameter is gone after a reboot", cmdline)

    # remove a kernel that is the default but not the one running
    run(ga, f"samurai kernel default {MAIN}")
    ga = reboot(vm, ga)
    check(kernel_is(ga, MAIN)[0], "back on the main kernel", run(ga, "uname -r")[1])
    run(ga, f"samurai kernel default {LTS}")
    rc, out = run(ga, f"samurai kernel remove {LTS}")
    check(rc == 0, "remove the (default, not running) LTS kernel", out[-600:])
    menu = run(ga, "cat /boot/loader/loader.conf; ls /boot/loader/entries")[1]
    package = os.environ.get("SAMURAI_TEST_TOOLS_PKG", "")
    if package:
        print(f"[systemd-boot] published tools after removing the default kernel:\n{menu}")
        name = pathlib.Path(package).name
        shutil.copy2(package, MIRROR_DIR[0] / name)
        rc, out = run(ga, f"curl -fsSL {MIRROR_URL}/{name} -o /tmp/{name} && "
                          f"pacman -U --noconfirm /tmp/{name} && samurai kernel install {LTS} && "
                          f"samurai kernel default {LTS} && samurai kernel remove {LTS}")
        check(rc == 0, "same removal with the fixed tools", out[-600:])
        menu = run(ga, "cat /boot/loader/loader.conf; ls /boot/loader/entries")[1]
    check(f"default samurai-{LTS}.conf" not in menu, "loader.conf does not name a removed entry", menu)
    ga = reboot(vm, ga)
    ok, release = kernel_is(ga, MAIN)
    check(ok, "boots after the removal", release)
    failed = run(ga, "systemctl --failed --no-legend")[1]
    check(failed.strip() == "", "no failed units", failed)
    ga.close()


def switching_grub(vm: VM, ga, check: Checks) -> None:
    cfg = run(ga, "grep -E 'vmlinuz|initramfs' /boot/grub/grub.cfg | sort -u")[1]
    check(f"/vmlinuz-{LTS}" in cfg and f"/initramfs-{LTS}.img" in cfg, "grub.cfg lists the new kernel", cfg)
    digest = "sha256sum /boot/grub/grub.cfg /etc/default/grub"
    before = run(ga, digest)[1]
    for cmd, word in ((f"samurai kernel default {LTS}", "Limine and systemd-boot"),
                      (f"samurai boot set param add {PARAM}", "GRUB"),
                      ("samurai boot set param remove quiet", "GRUB"),
                      ("samurai boot set timeout 7", "GRUB")):
        rc, out = run(ga, cmd)
        check(rc != 0 and word in out, f"refused on GRUB: {cmd}", out)
    check(run(ga, digest)[1] == before, "refusals changed nothing", before)
    ga = reboot(vm, ga)
    print("[grub] default menu entry boots:", run(ga, "uname -r")[1].strip())

    # boot the new entry the way a GRUB user would pin it, to prove the generated entry works
    rc, out = run(ga, "id=$(awk -F\"'\" '/^\\s*menuentry .*linux-cachyos-lts/ && !/fallback/ {print $(NF-1); exit}' "
                      "/boot/grub/grub.cfg); sub=$(awk -F\"'\" '/^submenu / {print $(NF-1); exit}' /boot/grub/grub.cfg); "
                      "echo \"$sub>$id\"; cp /etc/default/grub /root/grub.default && "
                      "sed -i \"s|^GRUB_DEFAULT=.*|GRUB_DEFAULT=\\\"$sub>$id\\\"|\" /etc/default/grub && "
                      "grub-mkconfig -o /boot/grub/grub.cfg")
    check(rc == 0, "pin the LTS entry by hand", out[-500:])
    ga = reboot(vm, ga)
    ok, release = kernel_is(ga, LTS)
    check(ok, "GRUB boots the CachyOS LTS entry", release)
    rc, out = run(ga, f"samurai kernel remove {LTS}")
    check(rc != 0 and "running kernel" in out, "removing the running kernel is refused", out)
    # GRUB_DEFAULT=0 alone means "first by version sort", which ranks cachyos-lts above cachyos:
    # GRUB_TOP_LEVEL is how an Arch user keeps a kernel on top
    run(ga, "cp /root/grub.default /etc/default/grub && grub-mkconfig -o /boot/grub/grub.cfg")
    ga = reboot(vm, ga)
    print("[grub] with the stock settings again, boots:", run(ga, "uname -r")[1].strip())
    run(ga, f"echo 'GRUB_TOP_LEVEL=\"/boot/vmlinuz-{MAIN}\"' >> /etc/default/grub && "
            "grub-mkconfig -o /boot/grub/grub.cfg")
    ga = reboot(vm, ga)
    ok, release = kernel_is(ga, MAIN)
    check(ok, "GRUB_TOP_LEVEL keeps the main kernel first", release)

    # a parameter added by hand, as the refusal message says
    rc, out = run(ga, f"sed -i 's|^GRUB_CMDLINE_LINUX_DEFAULT=\"|&{PARAM} |' /etc/default/grub && "
                      "grub-mkconfig -o /boot/grub/grub.cfg")
    ga = reboot(vm, ga)
    cmdline = run(ga, "cat /proc/cmdline")[1]
    check(PARAM in cmdline.split(), "hand-edited parameter reaches the kernel", cmdline)

    rc, out = run(ga, f"samurai kernel remove {LTS}")
    check(rc == 0, "remove the LTS kernel", out[-600:])
    cfg = run(ga, "grep -c cachyos-lts /boot/grub/grub.cfg; samurai boot sync --check")
    check(cfg[0] == 0 and cfg[1].split()[0] == "0", "no stale GRUB entry", cfg[1])
    ga = reboot(vm, ga)
    ok, release = kernel_is(ga, MAIN)
    check(ok, "boots after the removal", release)
    failed = run(ga, "systemctl --failed --no-legend")[1]
    check(failed.strip() == "", "no failed units", failed)
    ga.close()


MIRROR_DIR: list[pathlib.Path] = []


@pytest.fixture(autouse=True)
def _remember_mirror(mirror):
    MIRROR_DIR[:] = [mirror.dir]
