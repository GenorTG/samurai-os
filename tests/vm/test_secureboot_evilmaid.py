"""The suspected evil-maid hole (ADR-0010 "What it does not cover"): with Microsoft's keys
enrolled, does another vendor's Microsoft-signed loader start our signed image with an extra
initramfs?

The loader is the REAL, official Debian `shim-signed` + `grub-efi-amd64-signed` .deb packages
(downloaded into their own directory, never run as a program — only their signed PE binaries and
dpkg metadata are read). They are copied onto the ESP as data, under a path Samurai does not own,
exactly as an attacker with physical access to the machine would leave them. The `grub.cfg` beside
them is unsigned (GRUB's own config format has no Secure Boot signature check) and does the one
thing ADR-0010 worried about: `initrd <foreign file>` before `chainloader <our signed UKI>`.

The "foreign initrd" is a cpio that ONLY ADDS one oneshot systemd unit (no secret capture, no
network, nothing overwritten) that prints a marker to the kernel log the moment it runs. That is
enough to answer the question: if the marker appears and the machine still reaches the login
prompt, unsigned code ran with initramfs-root privileges inside a boot the firmware accepted as
"Secure Boot: on" of our own signed kernel image — which is also where the real LUKS passphrase
prompt lives, so the same slot that merges a silent marker could just as well merge a passphrase
logger. Building that logger is not necessary to answer the question and is deliberately not done
here.

Controls:
  - chainload-only  (no extra initrd): shim+grub+chainloader must be able to start the signed UKI
    at all, so a failure of the merge test is not just "GRUB couldn't do this on this machine"
  - tampered UKI   : the same path with a corrupted samurai-linux.efi must still be refused
"""
from __future__ import annotations

import pathlib
import shutil
import tempfile

import evilmaid_poc
import secureboot_lab as lab
import test_secureboot as sb

MARKER = evilmaid_poc.MARKER


def stage(g: sb.Guest, mirror, poc_dir: pathlib.Path) -> None:
    files = list(poc_dir.iterdir())
    for f in files:
        shutil.copy2(f, mirror.dir / f.name)
    g.run("mkdir -p /boot/EFI/debian && cd /boot/EFI/debian && "
          + " && ".join(f"curl -fsS -o {f.name} http://10.0.2.2:8966/{f.name}" for f in files)
          + " && sync")
    g.run("sha256sum /boot/EFI/debian/*")


def boot_shim(g: sb.Guest, label: str) -> tuple[str, bool]:
    """Register a firmware entry for the staged shim and boot it once."""
    g.run("part=$(findmnt -no SOURCE /boot); disk=/dev/$(lsblk -dno PKNAME $part); "
          f"efibootmgr -q --create-only --disk $disk --part $(cat /sys/class/block/${{part##*/}}/partition) "
          f"--label {label} --loader '\\EFI\\debian\\shimx64.efi'")
    number = g.run(f"efibootmgr | sed -n 's/^Boot\\([0-9A-F]\\{{4\\}}\\)\\*\\? {label}\\t.*/\\1/p'").split()[0]
    g.run(f"efibootmgr -q --bootnext {number}")
    g.run("sync")
    g.ga.close()
    g.ga = None
    g.vm.reboot()  # QMP system_reset: BootNext only takes effect on an actual reboot
    log = g.vm.wait_for_any([MARKER, "login:", "Access denied", "Access Denied", "Security Violation",
                              "verification failed", "grub rescue"], timeout=180)[1]
    log += g.vm.wait_for_any(["login:", MARKER], timeout=90, required=False)[1]
    g.vm.serial_read(max_wait=2.0)
    # g.ga is closed above (the reboot happens over the raw serial line); the entry is left in
    # NVRAM and is harmless on a disk that gets deleted at the end of the test
    booted_through = MARKER in log or "login:" in log
    return log, booted_through


def test_official_shim_grub_with_extra_initrd_on_a_signed_uki(mirror):
    disk, fw = lab.fresh(mirror, "evilmaid")
    poc_tmp = tempfile.TemporaryDirectory(prefix="samurai-evilmaid-poc-")
    poc_dir = evilmaid_poc.build(pathlib.Path(poc_tmp.name))
    try:
        sb._step("control: official shim+grub chainloading the signed UKI, no extra initrd")
        with lab.machine("evilmaid-ctrl", disk, fw) as g:
            g.verified()
            stage(g, mirror, poc_dir)
            g.run("sed -n '/^initrd/!p' /boot/EFI/debian/grub.cfg > /boot/EFI/debian/grub.cfg.noinitrd && "
                  "cp /boot/EFI/debian/grub.cfg /boot/EFI/debian/grub.cfg.full && "
                  "cp /boot/EFI/debian/grub.cfg.noinitrd /boot/EFI/debian/grub.cfg && sync")
            log, used_chain = boot_shim(g, "sbpoc-ctrl")
        with lab.machine("evilmaid-ctrl2", disk, fw) as g:
            g.verified()
            assert used_chain, f"the official shim+grub pair could not even chainload our signed UKI:\n{log[-2000:]}"
            print("control (no extra initrd) reached login:", "login:" in log)

            sb._step("the actual question: initrd <foreign> ; chainloader <our signed UKI>")
            g.run("cp /boot/EFI/debian/grub.cfg.full /boot/EFI/debian/grub.cfg && sync")
            log2, used_chain2 = boot_shim(g, "sbpoc-evil")
        with lab.machine("evilmaid-result", disk, fw) as g:
            g.verified()
            marker_ran = MARKER in log2
            reached_login = "login:" in log2
            print(f"\n===== EVIL-MAID RESULT: extra-initrd marker ran={marker_ran}, "
                  f"boot reached login={reached_login}\n--- tail of boot log:\n{log2[-1500:]}")
            g.run("journalctl -b --no-pager | grep -F SAMURAI-EVIL || true", ok=False)
            g.run("rm -rf /boot/EFI/debian")

        sb._step("negative control: a tampered signed UKI through the same shim+grub path is refused")
        with lab.machine("evilmaid-tamper", disk, fw) as g:
            g.verified()
            stage(g, mirror, poc_dir)
            g.run("cp /boot/EFI/debian/grub.cfg.full /boot/EFI/debian/grub.cfg 2>/dev/null; "
                  "cp /boot/EFI/Linux/samurai-linux.efi /tmp/bad.efi && "
                  "dd if=/dev/urandom of=/tmp/bad.efi bs=4096 seek=20 count=4 conv=notrunc status=none && "
                  "cp /tmp/bad.efi /boot/EFI/Linux/samurai-linux.efi.bak-good 2>/dev/null; "
                  "sed -i 's#/EFI/Linux/samurai-linux.efi#/EFI/debian/bad.efi#' /boot/EFI/debian/grub.cfg; "
                  "cp /tmp/bad.efi /boot/EFI/debian/bad.efi && sync")
            log3, used3 = boot_shim(g, "sbpoc-tamper")
        with lab.machine("evilmaid-tamper2", disk, fw) as g:
            g.verified()
            assert not used3 and MARKER not in log3, f"a TAMPERED UKI still booted through shim+grub:\n{log3[-2000:]}"
            print("tampered UKI correctly refused:", log3[-600:])
            g.run("rm -rf /boot/EFI/debian")

        assert reached_login, f"the evil-maid boot never reached login at all (inconclusive):\n{log2[-2000:]}"
        if marker_ran:
            print("\n*** CONFIRMED: an unsigned, physically-planted shim+grub pair merged an extra, "
                  "unsigned initrd into our signed UKI and ran it with initramfs-root privileges, "
                  "while the firmware still reported Secure Boot enforced. ***")
        else:
            print("\n*** NOT REPRODUCED on this systemd-stub build: the extra initrd did not run. ***")
    finally:
        disk.unlink(missing_ok=True)
        poc_tmp.cleanup()
        fw.unlink(missing_ok=True)
