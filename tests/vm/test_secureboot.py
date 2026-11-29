"""Secure Boot on a real install under OVMF's Secure Boot firmware (ADR-0010, spec 11).

An installed system gets this branch's samurai-tools, `samurai security secureboot setup` runs while
the firmware is in setup mode, and then the machine has to keep booting with Secure Boot enforced
through kernel changes, hand-run mkinitcpio, parameter changes and a snapshot rollback, refuse every
tampered boot file, and be recoverable from the live ISO.

  SAMURAI_TEST_SB_PKGS=<dir>      samurai-tools built by ci/build-pkgs.sh (required)
  SAMURAI_TEST_ISO=<iso>          install and recovery medium
  SAMURAI_TEST_BASE_DISK=<qcow2>  reuse an installed base (else install one into .vm/)

Boot loader and firmware messages reach the serial log; a refused boot is asserted both by those
messages and by what runs afterwards.
"""
from __future__ import annotations

import json
import os
import pathlib
import shutil
import subprocess
import time

import pytest

from conftest import INSTALL_TIMEOUT, REPO, find_iso
from vm import VM, WORK

ESP = "/boot/EFI/Linux"
UKI = f"{ESP}/samurai-linux.efi"
SB_VAR = "/sys/firmware/efi/efivars/SecureBoot-8be4df61-93ca-11d2-aa0d-00e098032b8c"
DEFAULT = "/boot/EFI/BOOT/BOOTX64.EFI"
LKG = f"{ESP}/samurai-lkg.efi"
REFUSED = ("Access denied", "Access Denied", "Security Violation")


def _step(text: str) -> None:
    print(f"\n=== {time.strftime('%H:%M:%S')} {text}", flush=True)


class Guest:
    def __init__(self, vm: VM):
        self.vm = vm
        self.ga = None

    def up(self, timeout: float = 300) -> str:
        """Wait for the login prompt; returns what the serial console showed on the way."""
        log = self.vm.wait_for("login:", timeout=timeout)
        self.ga = self.vm.qga(timeout=900)
        self.ga.exec("systemctl is-system-running --wait", timeout=300, check=False)
        return log

    def run(self, cmd: str, timeout: float = 300, ok: bool = True) -> str:
        code, out = self.ga.exec(f"{{ {cmd} ; }} 2>&1", timeout=timeout, check=False)
        self.vm.serial_read(max_wait=0.2)
        print(f"$ {cmd}\n{out[-2500:]}[rc={code}]", flush=True)
        if ok:
            assert code == 0, f"{cmd}: rc={code}\n{out[-3000:]}"
        return out

    def reboot(self, timeout: float = 300) -> str:
        self.run("sync")
        self.ga.close()
        self.vm.serial_read(max_wait=1.0)
        self.vm.reboot()
        return self.up(timeout)

    def enforced(self) -> bool:
        return self.run(f"od -An -tu1 -j4 {SB_VAR}").split() == ["1"]

    def entry(self, label: str) -> str:
        """Number of the firmware boot entry labelled exactly `label`."""
        out = self.run("efibootmgr")
        found = [line.split()[0][4:8] for line in out.splitlines()
                 if line.startswith("Boot0") and line.split("\t")[0].split(" ", 1)[1].strip() == label]
        assert len(found) == 1, f"{label}: {found}\n{out}"
        return found[0]

    def current(self) -> str:
        return self.run("efibootmgr | sed -n 's/^BootCurrent: //p'").strip()

    def verified(self) -> None:
        self.run("samurai security secureboot verify")
        assert self.enforced(), "Secure Boot is not enforced"


def _install(mirror, disk: pathlib.Path) -> None:
    disk.unlink(missing_ok=True)
    subprocess.run(["qemu-img", "create", "-f", "qcow2", str(disk), "24G"], check=True)
    vm = VM("sb-inst", iso=str(find_iso()), disk=str(disk))
    vm.start()
    ok = False
    try:
        vm.serial_connect()
        vm.login_root(timeout=280)
        ga = vm.ensure_qga()
        _, out = ga.exec(
            "curl -fsSL http://10.0.2.2:8966/profile-test.toml -o /tmp/p.toml "
            "&& SAMURAI_TEST_AUTOKEY=1 SAMURAI_SERIAL_CONSOLE=1 samurai-install --profile /tmp/p.toml "
            "--disk /dev/vda --yes >/dev/null 2>&1; rc=$?; echo INSTALL-RC=$rc; "
            "[ $rc -eq 0 ] || tail -n 60 /var/log/samurai/install.log; sync",
            timeout=INSTALL_TIMEOUT, check=False)
        print(out[-3000:], flush=True)
        ok = "INSTALL-RC=0" in out
        ga.close()
    finally:
        vm.stop()
        if not ok:
            disk.unlink(missing_ok=True)
    assert ok, "install failed"


def _secure_boot_off(src: pathlib.Path, dst: pathlib.Path) -> None:
    """What "turn Secure Boot off in the firmware setup" does: keys stay, enforcement stops."""
    subprocess.run(
        ["docker", "run", "--rm", "--user", f"{os.getuid()}:{os.getgid()}", "-v", f"{src.parent}:/v",
         "samurai-sb-fw", "virt-fw-vars",
         "--input", f"/v/{src.name}", "--output", f"/v/{dst.name}", "--set-false", "SecureBootEnable"],
        check=True, capture_output=True)


def _firmware_image() -> None:
    if subprocess.run(["docker", "image", "inspect", "samurai-sb-fw"], capture_output=True).returncode:
        subprocess.run(["docker", "build", "-q", "-t", "samurai-sb-fw", "-"], check=True,
                       input=b"FROM archlinux:latest\nRUN pacman -Syu --noconfirm virt-firmware\n")


def _boot_once(g: Guest, loader: str, label: str) -> tuple[str, bool]:
    """Ask the firmware to start `loader` once. Returns (serial text, whether it was what booted)."""
    path = loader.removeprefix("/boot").replace("/", "\\")
    g.run("part=$(findmnt -no SOURCE /boot); disk=/dev/$(lsblk -dno PKNAME $part); "
          f"efibootmgr -q --create-only --disk $disk --part $(cat /sys/class/block/${{part##*/}}/partition) "
          f"--label {label} --loader '{path}'")
    number = g.run(f"efibootmgr | sed -n 's/^Boot\\([0-9A-F]\\{{4\\}}\\)\\*\\? {label}\\t.*/\\1/p'").split()[0]
    g.run(f"efibootmgr -q --bootnext {number}")
    log = g.reboot()
    used = g.run("efibootmgr | sed -n 's/^BootCurrent: //p'").strip() == number
    g.run(f"efibootmgr -q -b {number} -B")
    return log, used


def _tamper(g: Guest, source: str, target: str, section: str) -> None:
    """Copy `source` and flip one byte in the middle of a PE section."""
    script = ("import pefile,sys; d=bytearray(open(sys.argv[1],'rb').read()); "
              "p=pefile.PE(data=bytes(d)); s=[s for s in p.sections if s.Name.rstrip(b'\\0')==sys.argv[3].encode()][0]; "
              "o=s.PointerToRawData+s.Misc_VirtualSize//2; d[o]^=0xff; open(sys.argv[2],'wb').write(d); print('flipped',sys.argv[3],o)")
    g.run(f"mkdir -p $(dirname {target}) && python3 -I -c \"{script}\" {source} {target} {section} && sync")


def _phase_setup(g: Guest, files: list[pathlib.Path]) -> None:
    _step("install this branch's tools")
    g.run("printf 'Server = https://geo.mirror.pkgbuild.com/$repo/os/$arch\\n' > /etc/pacman.d/mirrorlist")
    fetch = " && ".join(f"curl -fsS -o /tmp/{f.name} http://10.0.2.2:8966/{f.name}" for f in files)
    g.run(f"pacman -Syu --noconfirm >/tmp/syu.log 2>&1 || {{ tail -30 /tmp/syu.log; false; }}", timeout=900)
    g.run(f"{fetch} && pacman -U --noconfirm {' '.join('/tmp/' + f.name for f in files)}", timeout=900)
    g.reboot()

    _step("setup mode: status, dry run, setup")
    out = g.run("samurai security secureboot status")
    assert "firmware in setup mode:   yes" in out and "managed by samurai:       no" in out
    before = g.run("sha256sum /boot/EFI/BOOT/BOOTX64.EFI /boot/limine/limine.conf; ls /boot")
    out = g.run("samurai security secureboot setup --dry-run")
    assert "dry run: nothing changed" in out and "Microsoft" in out
    assert g.run("sha256sum /boot/EFI/BOOT/BOOTX64.EFI /boot/limine/limine.conf; ls /boot") == before
    g.run("test ! -e /var/lib/sbctl/keys && test ! -e /etc/samurai/secureboot.conf")
    out = g.run("samurai security secureboot setup --yes", timeout=900)
    assert "keys enrolled" in out and "snapshot: created" in out, out
    g.run("samurai security secureboot verify")
    assert g.run("find /var/lib/sbctl/keys -perm /077 | wc -l").strip() == "0", "keys readable by others"
    g.run("runuser -u samurai -- cat /var/lib/sbctl/keys/db/db.key >/dev/null 2>&1 && exit 1 || true")
    g.run(f"test ! -e /boot/limine/limine.conf && ls -l {ESP} && cmp {ESP}/samurai-linux.efi {DEFAULT}")
    g.entry("Samurai OS (last good image)")
    g.entry("Samurai OS (linux)")
    # nothing on the ESP carries our signature except whole kernel images
    out = g.run("find /boot -iname '*.efi' | while read -r f; do sbverify --cert /var/lib/sbctl/keys/db/db.pem \"$f\" "
                ">/dev/null 2>&1 && echo \"SIGNED $f\"; done")
    signed = [line.split(" ", 1)[1] for line in out.splitlines() if line.startswith("SIGNED ")]
    assert signed and all(f == DEFAULT or f.startswith(f"{ESP}/samurai-") for f in signed), signed

    _step("first boot with Secure Boot enforced")
    g.reboot()
    g.verified()
    out = g.run("samurai security secureboot status")
    assert "on: the firmware verifies" in out, out
    # what docs and gpu-unlock claim: module signatures are not enforced under Secure Boot
    out = g.run("cat /sys/module/module/parameters/sig_enforce /sys/kernel/security/lockdown")
    assert out.split()[0] == "N" and "[none]" in out, out
    status = {i["id"]: i for i in json.loads(g.run("samurai security status --json", ok=False).strip())["items"]}
    assert status["boot.secureboot"]["status"] == "pass", status["boot.secureboot"]
    assert g.current() == g.entry("Samurai OS"), "not booted through the primary firmware entry"
    g.run("bootctl status 2>/dev/null | grep -E 'Secure Boot|Product'", ok=False)
    g.run("grep -c . /proc/cmdline; cat /proc/cmdline; systemctl --failed --no-legend")
    g.run("journalctl -b -u samurai-secureboot-bless --no-pager | tail -5")
    assert "samurai-secureboot-bless" not in g.run("systemctl --failed --no-legend")
    # the user sees "unknown", never a pass, for what needs root to check
    out = g.run("runuser -u samurai -- samurai security secureboot status")
    assert "needs root" in out, out
    out = g.run("runuser -u samurai -- samurai diag info | grep -A3 -i 'bootloader config'", ok=False)
    assert "can only be read by root" in out, out


def _phase_updates(g: Guest) -> None:
    _step("kernel install: a second kernel gets its own signed image")
    g.run("samurai kernel install linux-lts --yes >/tmp/k.log 2>&1 || { tail -40 /tmp/k.log; false; }", timeout=900)
    g.run(f"ls -l {ESP}; samurai security secureboot verify; test -s {ESP}/samurai-linux-lts.efi")
    # the firmware boot menu offers the other kernel without changing the default
    g.run(f"efibootmgr -q --bootnext {g.entry('Samurai OS (linux-lts)')}")
    g.reboot()
    g.verified()
    assert "lts" in g.run("uname -r")
    g.run("samurai kernel default linux-lts")
    g.reboot()
    g.verified()
    assert "lts" in g.run("uname -r")

    _step("kernel update (reinstall through pacman) and removal")
    g.run("samurai kernel default linux")
    old = g.run(f"sha256sum {UKI}")
    g.run("echo 'FILES+=(/etc/sb-update-marker)' > /etc/mkinitcpio.conf.d/90-sbtest.conf && date > /etc/sb-update-marker")
    g.run("pacman -S --noconfirm linux >/tmp/k.log 2>&1 || { tail -40 /tmp/k.log; false; }", timeout=900)
    assert g.run(f"sha256sum {UKI}") != old, "the update did not re-sign the image"
    g.run("samurai security secureboot verify")
    g.reboot()
    g.verified()
    assert "lts" not in g.run("uname -r")
    g.run("samurai kernel remove linux-lts >/tmp/k.log 2>&1 || { tail -40 /tmp/k.log; false; }", timeout=900)
    g.run(f"test ! -e {ESP}/samurai-linux-lts.efi && samurai security secureboot verify")
    assert "linux-lts" not in g.run("efibootmgr")

    _step("hand-run mkinitcpio re-signs; no bare kernel is ever signed")
    old = g.run(f"sha256sum {UKI}")
    g.run("date +%N > /etc/sb-update-marker && mkinitcpio -P >/tmp/mk.log 2>&1 || { tail -40 /tmp/mk.log; false; }; "
          "grep -iE 'post hook|samurai|sign' /tmp/mk.log | tail -12", timeout=600)
    assert g.run(f"sha256sum {UKI}") != old, "mkinitcpio did not re-sign the image"
    g.run(f"cmp {UKI} {DEFAULT}")
    g.run("sbverify --cert /var/lib/sbctl/keys/db/db.pem /boot/vmlinuz-linux && exit 1 || true")
    g.run("samurai security secureboot verify")
    g.reboot()
    g.verified()

    _step("kernel parameter through samurai boot set")
    g.run("samurai boot set param add sbtest=1 && samurai boot set timeout 2 && samurai boot get --json")
    g.run("samurai boot sync --check")
    # checked before the restart: OVMF rewrites its own timeout at every boot
    assert "Timeout: 2 seconds" in g.run("efibootmgr")
    g.reboot()
    g.verified()
    assert "sbtest=1" in g.run("cat /proc/cmdline")


def _phase_rollback(g: Guest) -> None:
    _step("snapshot rollback")
    g.run("samurai snap create sb-base")
    snapid = g.run("snapper -c root --csvout list --columns number,description | grep sb-base | cut -d, -f1").split()[-1]
    g.run("touch /etc/after-snapshot && date +%N > /etc/sb-update-marker && mkinitcpio -P >/dev/null 2>&1", timeout=600)
    g.run(f"samurai snap rollback {snapid}", timeout=900)
    g.reboot()
    g.verified()
    g.run("test ! -e /etc/after-snapshot && samurai security secureboot status")

    _step("a snapshot from before the Secure Boot support is refused, nothing changes")
    first = g.run("snapper -c root --csvout list --columns number | sed -n '3p'").strip()
    if g.run(f"test -x /.snapshots/{first}/snapshot/usr/lib/initcpio/post/samurai-secureboot && echo NEW || echo OLD").strip() == "OLD":
        out = g.run(f"samurai snap rollback {first}", ok=False)
        assert "predates the Secure Boot support" in out, out
        g.run("btrfs subvolume list / | grep -c rollback-stage | grep -qx 0")


def _phase_tamper(g: Guest) -> None:
    _step("positive control: an untampered copy started by the firmware boots")
    g.run(f"mkdir -p /boot/EFI/test && cp {UKI} /boot/EFI/test/good.efi")
    log, used = _boot_once(g, "/boot/EFI/test/good.efi", "sbgood")
    assert used, f"the control image did not boot:\n{log[-1500:]}"
    for section in (".linux", ".initrd", ".cmdline"):
        _step(f"tampered {section} is refused by the firmware")
        _tamper(g, UKI, "/boot/EFI/test/bad.efi", section)
        log, used = _boot_once(g, "/boot/EFI/test/bad.efi", "sbbad")
        assert not used, f"the image with a tampered {section} booted"
        assert any(m in log for m in REFUSED), log[-1500:]
        g.verified()
    _step("a bare kernel is refused")
    log, used = _boot_once(g, "/boot/vmlinuz-linux", "sbbare")
    assert not used and any(m in log for m in REFUSED), log[-1500:]
    g.run("rm -rf /boot/EFI/test")

    _step("tampered kernel and initramfs on the ESP are never signed")
    old = g.run(f"sha256sum {UKI}")
    g.run("echo TAMPERED >> /boot/initramfs-linux.img; echo TAMPERED >> /boot/vmlinuz-linux; sync")
    g.run("samurai security secureboot sync")
    assert g.run(f"sha256sum {UKI}") == old, "files changed on the ESP re-signed the image"
    # force a rebuild: it must come from the root filesystem and the root-only copy
    g.run("samurai boot set param add sbtest2=1", timeout=600)
    assert g.run(f"sha256sum {UKI}") != old
    script = ("import pefile,sys; p=pefile.PE(sys.argv[1]); "
              "d={s.Name.rstrip(b'\\0'):s.get_data()[:s.Misc_VirtualSize] for s in p.sections}; "
              "k=open(sys.argv[2],'rb').read(); i=open(sys.argv[3],'rb').read(); "
              "sys.exit(0 if d[b'.linux']==k and d[b'.initrd']==i and b'TAMPERED' not in d[b'.initrd'][-64:] else 1)")
    g.run(f"python3 -I -c \"{script}\" {UKI} /usr/lib/modules/$(pacman -Qql linux | sed -n 's|^/usr/lib/modules/\\([^/]*\\)/vmlinuz$|\\1|p')/vmlinuz "
          "/var/lib/samurai/secureboot/initramfs-linux.img")
    assert g.run("stat -c '%a %U' /var/lib/samurai/secureboot").split() == ["700", "root"]
    g.run("mkinitcpio -P >/dev/null 2>&1 && pacman -S --noconfirm linux >/dev/null 2>&1", timeout=900)
    g.reboot()
    g.verified()

    _step("planted boot menus are inert: nothing on this chain reads them")
    g.run("mkdir -p /boot/loader/entries; echo not-an-initramfs > /boot/evil.img; "
          "printf 'title Evil\\nlinux /EFI/Linux/samurai-lkg.efi\\ninitrd /evil.img\\noptions init=/bin/sh sbevil=1\\n' > /boot/loader/entries/evil.conf; "
          "printf 'default evil.conf\\n' > /boot/loader/loader.conf; "
          "printf 'timeout: 0\\n/Evil\\n    protocol: efi\\n    path: boot():/evil.img\\n    cmdline: sbevil=1\\n' | tee /boot/limine.conf > /boot/EFI/BOOT/limine.conf")
    g.reboot()
    g.verified()
    assert "sbevil" not in g.run("cat /proc/cmdline")
    g.run("rm -rf /boot/loader/entries/evil.conf /boot/loader/loader.conf /boot/evil.img /boot/limine.conf /boot/EFI/BOOT/limine.conf")

    _step("an unauthenticated credential on the ESP does nothing")
    g.run("mkdir -p /boot/loader/credentials && printf 'f /etc/sb-injected 0644 root root - owned\\n' > /root/t.conf && "
          "systemd-creds encrypt --with-key=null --name=tmpfiles.extra /root/t.conf /boot/loader/credentials/tmpfiles.extra.cred && sync")
    g.reboot()
    g.verified()
    g.run("grep -w systemd.import_credentials=no /proc/cmdline && test ! -e /etc/sb-injected")
    g.run("rm -rf /boot/loader/credentials")

    for name, source in (("systemd-boot", "/usr/lib/systemd/boot/efi/systemd-bootx64.efi"),
                         ("Limine", "/usr/share/limine/BOOTX64.EFI")):
        _step(f"an unsigned {name} put in the default path is refused; the firmware starts the last good image")
        g.run(f"cp {source} {DEFAULT} && sync")
        log = g.reboot()
        assert any(m in log for m in REFUSED), log[-1500:]
        assert g.enforced() and g.current() == g.entry("Samurai OS (last good image)")
        g.run("samurai security secureboot verify", ok=False)
        g.run(f"samurai security secureboot sync && samurai security secureboot verify")

    _step("default image corrupted: refused, last good image boots by itself, health reports, sync repairs")
    for target in (UKI, DEFAULT):
        _tamper(g, target, target + ".bad", ".initrd")
        g.run(f"mv {target}.bad {target} && sync")
    log = g.reboot()
    assert any(m in log for m in REFUSED), log[-1500:]
    assert g.enforced() and g.current() == g.entry("Samurai OS (last good image)")
    g.run("samurai security secureboot verify", ok=False)
    out = g.run("samurai health --id boot.secureboot", ok=False)
    assert "boot.secureboot" in out and "incomplete or out of date" in out, out
    g.run("samurai security secureboot sync && samurai security secureboot verify", timeout=600)
    g.reboot()
    g.verified()
    assert g.current() == g.entry("Samurai OS")


def _phase_recovery(mirror, g: Guest, disk: pathlib.Path, fw_vars: pathlib.Path) -> None:
    _step("every boot image destroyed: the firmware refuses them all")
    g.run(f"for f in {DEFAULT} {UKI} {LKG}; do "
          "dd if=/dev/urandom of=$f bs=4096 seek=20 count=4 conv=notrunc status=none; done; sync")
    g.ga.close()
    g.vm.serial_read(max_wait=1.0)
    g.vm.reboot()
    deadline, seen = time.time() + 90, ""
    while time.time() < deadline:
        seen += g.vm.serial_read(max_wait=2.0)
    assert "login:" not in seen, "a destroyed boot chain still booted"
    assert any(m in seen for m in REFUSED), seen[-2000:]
    print("screenshot:", g.vm.screendump("secureboot-refused"))
    g.vm.stop()

    _step("recovery: Secure Boot off in firmware, live ISO, samurai rescue bootloader")
    off = fw_vars.with_name(fw_vars.stem + "-off.fd")
    _secure_boot_off(fw_vars, off)
    shutil.copy2(REPO / "updates" / "samurai-rescue", mirror.dir / "samurai-rescue")
    live = VM("sb-rescue", iso=str(find_iso()), disk=str(disk), secure_vars=None)
    live.start()
    try:
        live.serial_connect()
        live.login_root(timeout=280)
        r = Guest(live)
        r.ga = live.ensure_qga()
        r.run("curl -fsS http://10.0.2.2:8966/samurai-rescue -o /tmp/samurai-rescue && bash /tmp/samurai-rescue bootloader", timeout=900)
        r.run("bash /tmp/samurai-rescue unmount")
        r.ga.close()
    finally:
        live.stop()

    _step("Secure Boot on again: the rescued system boots and verifies")
    vm = VM("sb-back", disk=str(disk), secure_vars=str(fw_vars))
    vm.start()
    try:
        vm.serial_connect()
        g2 = Guest(vm)
        g2.up()
        g2.verified()
        g2.run("samurai security secureboot remove --yes", ok=False)
        g2.run("test -e /etc/samurai/secureboot.conf")  # refused while enforced
        g2.ga.close()
    finally:
        vm.stop()

    _step("Secure Boot off: signed files still boot; remove returns to Limine")
    _secure_boot_off(fw_vars, off)
    vm = VM("sb-off", disk=str(disk), secure_vars=str(off))
    vm.start()
    try:
        vm.serial_connect()
        g3 = Guest(vm)
        g3.up()
        assert not g3.enforced()
        out = g3.run("samurai security secureboot status")
        assert "Secure Boot is off in the firmware" in out, out
        g3.run("samurai security secureboot remove --yes", timeout=600)
        g3.run("test -e /boot/limine/limine.conf && cat /boot/limine/limine.conf && test ! -e /etc/samurai/secureboot.conf "
               "&& test ! -e /etc/initcpio/post/sbctl && ls /boot/EFI/*")
        g3.reboot()
        g3.run("grep sbtest=1 /proc/cmdline && ! ls /sys/firmware/efi/efivars/StubImageIdentifier-* "
               "&& ! efibootmgr | grep 'Samurai OS'")
        g3.ga.close()
    finally:
        vm.stop()


def test_secure_boot(mirror):
    pkg_dir = os.environ.get("SAMURAI_TEST_SB_PKGS")
    if not pkg_dir:
        pytest.skip("SAMURAI_TEST_SB_PKGS not set (ci/build-pkgs.sh <dir> samurai-tools)")
    files = sorted(pathlib.Path(pkg_dir).glob("samurai-tools-*.pkg.tar.zst"))
    assert len(files) == 1, f"exactly one samurai-tools package expected in {pkg_dir}"
    for f in files:
        shutil.copy(f, mirror.dir / f.name)
    _firmware_image()

    given = os.environ.get("SAMURAI_TEST_BASE_DISK")
    base = pathlib.Path(given) if given else WORK / "secureboot-base.qcow2"
    if not base.is_file():
        _step("install the base system")
        _install(mirror, base)
    disk = WORK / "secureboot.qcow2"
    disk.unlink(missing_ok=True)
    subprocess.run(["qemu-img", "create", "-f", "qcow2", "-b", str(base.resolve()), "-F", "qcow2",
                    str(disk)], check=True)
    fw_vars = WORK / "secureboot-fw.fd"
    fw_vars.unlink(missing_ok=True)

    vm = VM("sb", disk=str(disk), secure_vars=str(fw_vars))
    vm.start()
    try:
        vm.serial_connect()
        g = Guest(vm)
        g.up()
        _phase_setup(g, files)
        _phase_updates(g)
        _phase_rollback(g)
        _phase_tamper(g)
        _phase_recovery(mirror, g, disk, fw_vars)
    except BaseException:
        if vm.proc:
            print("screenshot:", vm.screendump("secureboot-failed"))
        raise
    finally:
        vm.stop()
    _step("all phases passed")
