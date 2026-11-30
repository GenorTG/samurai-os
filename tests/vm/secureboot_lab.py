"""Shared bases for the Secure Boot gap scenarios (`test_secureboot_*.py`).

Two reusable disks in `.vm/`, built once and then only used through copy-on-write overlays:

  gaps-base.qcow2    a plain install (Limine, test key file), from SAMURAI_TEST_ISO
  gaps-ready.qcow2   the same after `samurai security secureboot setup`, with gaps-ready-fw.fd
                     holding the enrolled firmware variables

  SAMURAI_TEST_SB_PKGS=<dir>  directory with the samurai-tools package under test
  SAMURAI_TEST_ISO=<iso>      install and recovery medium
"""
from __future__ import annotations

import contextlib
import os
import pathlib
import shutil
import subprocess

import pytest

import base_disk
import test_secureboot as sb
from conftest import find_iso
from vm import VM, WORK

BASE = WORK / "gaps-base.qcow2"
READY = WORK / "gaps-ready.qcow2"
READY_FW = WORK / "gaps-ready-fw.fd"


def tools_package() -> pathlib.Path:
    pkg_dir = os.environ.get("SAMURAI_TEST_SB_PKGS")
    if not pkg_dir:
        pytest.skip("SAMURAI_TEST_SB_PKGS not set")
    files = sorted(pathlib.Path(pkg_dir).glob("samurai-tools-*.pkg.tar.zst"))
    assert len(files) == 1, f"exactly one samurai-tools package expected in {pkg_dir}"
    return files[0]


def base(mirror) -> pathlib.Path:
    if not BASE.is_file():
        sb._step("install the plain base system")
        tmp = BASE.with_suffix(".tmp.qcow2")
        sb._install(mirror, tmp)
        tmp.rename(BASE)
    return BASE


def ready(mirror) -> tuple[pathlib.Path, pathlib.Path]:
    if READY.is_file() and READY_FW.is_file():
        return READY, READY_FW
    pkg = tools_package()
    shutil.copy(pkg, mirror.dir / pkg.name)
    sb._firmware_image()
    tmp = base_disk.overlay(base(mirror), "gaps-ready.tmp")
    fw = WORK / "gaps-ready-fw.tmp.fd"
    fw.unlink(missing_ok=True)
    with machine("gaps-ready", tmp, fw) as g:
        sb._phase_setup(g, [pkg])
        g.run("sync")
    tmp.rename(READY)
    fw.rename(READY_FW)
    return READY, READY_FW


def fresh(mirror, name: str) -> tuple[pathlib.Path, pathlib.Path]:
    """A throwaway Secure Boot machine: disk overlay plus its own firmware variables."""
    disk, fw = ready(mirror)
    copy = WORK / f"{name}-fw.fd"
    shutil.copy2(fw, copy)
    return base_disk.overlay(disk, name), copy


@contextlib.contextmanager
def machine(name: str, disk: pathlib.Path, fw: pathlib.Path | None = None, **kwargs):
    """Boot `disk` to the login prompt; yields the guest, stops the VM afterwards."""
    vm = VM(name, disk=str(disk), secure_vars=str(fw) if fw else None, **kwargs)
    vm.start()
    try:
        vm.serial_connect()
        g = sb.Guest(vm)
        try:
            g.up()
        except TimeoutError:
            print("screenshot:", vm.screendump(f"{name}-no-boot"))
            raise
        yield g
        if g.ga:
            g.ga.close()
    except BaseException:
        if vm.proc and vm.proc.poll() is None:
            print("screenshot:", vm.screendump(f"{name}-failed"))
        raise
    finally:
        vm.stop()


def power_cut(vm: VM) -> None:
    """Pull the plug: QEMU dies at once, whatever the guest had not flushed is gone."""
    vm.proc.kill()
    vm.proc.wait(timeout=30)
    vm.proc = None
    vm.stop()


def firmware_secure_boot(src: pathlib.Path, dst: pathlib.Path, on: bool) -> None:
    """The switch in the firmware setup: the keys stay, enforcement starts or stops."""
    sb._firmware_image()
    subprocess.run(
        ["docker", "run", "--rm", "--user", f"{os.getuid()}:{os.getgid()}", "-v", f"{src.parent}:/v",
         "samurai-sb-fw", "virt-fw-vars", "--input", f"/v/{src.name}", "--output", f"/v/{dst.name}",
         "--set-true" if on else "--set-false", "SecureBootEnable"],
        check=True, capture_output=True)


@contextlib.contextmanager
def live_iso(name: str, disk: pathlib.Path, fw: pathlib.Path | None):
    """The live ISO booted first on the machine that owns `disk` (and the variables `fw`)."""
    vm = VM(name, disk=str(disk), secure_vars=str(fw) if fw else None, ram="6144")
    vm.extra_args = ["-drive", f"if=none,id=livecd,media=cdrom,read-only=on,file={find_iso()}",
                     "-device", "ide-cd,drive=livecd,bootindex=0"]
    vm.start()
    try:
        vm.serial_connect()
        vm.login_root(timeout=300)
        g = sb.Guest(vm)
        g.ga = vm.ensure_qga()
        yield g
    except BaseException:
        if vm.proc and vm.proc.poll() is None:
            print("screenshot:", vm.screendump(f"{name}-failed"))
        raise
    finally:
        if vm.proc:
            vm.stop()


def test_bases(mirror):
    """Build the reusable disks (a test so it runs under the harness)."""
    ready(mirror)
