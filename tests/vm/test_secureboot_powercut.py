"""Power cuts (QEMU killed) during signing, a kernel upgrade and `secureboot setup`.

Every trial gets its own overlay. A watcher inside the guest announces the chosen moment on the
serial line and the host kills QEMU. The machine must then boot to a login prompt, still enforcing
Secure Boot when it did before, and the documented repair must end in a verified, enforced boot.

What this models: whatever the guest had not flushed to its disk is lost. It does not model a real
disk reordering or losing writes it already acknowledged.

  SAMURAI_TEST_CUT_ONLY=sign,upgrade,setup   subset of the groups
  SAMURAI_TEST_CUT_JOBS=3                    machines at once
"""
from __future__ import annotations

import concurrent.futures
import os
import shutil
import time
import traceback

import base_disk
import secureboot_lab as lab
import test_secureboot as sb
from test_secureboot_rollback import OLD_KERNEL, OLD_RELEASE, upgrade_tools
from vm import VM, WORK

MARK = "SAMURAI-PULL-THE-PLUG"
KEYS = "/var/lib/sbctl/keys"
ASIDE = "/boot/limine/limine.conf.secureboot-off"
UPGRADE = "pacman -S --noconfirm linux"
# the marker goes INTO the initramfs: with identical content nothing is rewritten, so there is no
# moment to cut
RESIGN = ("date +%N > /etc/sb-update-marker && echo 'FILES+=(/etc/sb-update-marker)' "
          "> /etc/mkinitcpio.conf.d/zz-cut-marker.conf && mkinitcpio -P")
SETUP = "samurai security secureboot setup --yes"


def _changed(path: str) -> str:
    return f"old=$(stat -c %Y.%y.%i {path}); while [ \"$(stat -c %Y.%y.%i {path} 2>/dev/null)\" = \"$old\" ]; do :; done"


def _appears(path: str) -> str:
    return f"while [ ! -e {path} ]; do :; done"


# name -> (guest shell that returns at the moment of the cut, extra delay in seconds)
SIGN_CUTS = {
    "ukify": (_appears("/run/samurai-secureboot/samurai-linux.efi"), 0),
    "image-tmp": (_appears(f"{sb.UKI}.tmp"), 0),
    "image-renamed": (_changed(sb.UKI), 0),
    "default-tmp": (_appears(f"{sb.DEFAULT}.tmp"), 0),
}
UPGRADE_CUTS = {
    "new-modules": (_appears("/usr/lib/modules/7.3*/pkgbase"), 0),
    "old-modules-gone": (f"while [ -e /usr/lib/modules/{OLD_RELEASE}/vmlinuz ]; do :; done", 1),
    "initramfs-taken": (_changed("/var/lib/samurai/secureboot/initramfs-linux.img"), 0),
    "image-tmp": (_appears(f"{sb.UKI}.tmp"), 0.3),
    "default-tmp": (_appears(f"{sb.DEFAULT}.tmp"), 0),
}
SETUP_CUTS = {
    "keys-started": (_appears(KEYS), 0),
    "state-written": (_appears("/etc/samurai/secureboot.conf"), 0),
    "signing": (_appears(f"{sb.UKI}.tmp"), 0),
    "limine-aside": (_appears(ASIDE), 0),
    "enrolling": (_appears(ASIDE) + "; sleep 0.15", 0),
}


def cut_during(vm: VM, g: sb.Guest, operation: str, watch: str, delay: float, flush: bool) -> None:
    # The watcher must be ACTIVELY polling before the operation starts: mkinitcpio -P on a
    # lean VM can finish in a couple of seconds, and a .tmp file exists for well under a
    # second, so a 1-second head start was not enough once systemd-run's own fork/exec
    # latency is added on top (2026-11-30: every .tmp/appears cut raced and the operation
    # finished before the watcher ever saw its condition). The watcher now signals once it
    # has genuinely started looping, and the host waits for that signal before starting the
    # operation at all.
    script = (f"cat > /root/watch.sh <<'EOS'\ntouch /run/cutwatch-ready\n{watch}\n"
              # freeze the operation at that moment, so it cannot finish while the host reacts
              # flushing may block behind the frozen operation: never wait for it
              f"sleep {delay}; systemctl kill --signal=STOP cut-op.service\n{'(sync &) ; sleep 3' if flush else ':'}\n"
              f"echo {MARK} > /dev/ttyS0\nEOS\n"
              f"cat > /root/op.sh <<'EOS'\n{operation} > /root/op.log 2>&1; sync; echo OP-FINISHED > /dev/ttyS0\nEOS\n"
              "rm -f /run/cutwatch-ready; "
              "systemd-run -q --unit=cut-watch bash /root/watch.sh && "
              "for i in $(seq 200); do test -e /run/cutwatch-ready && break; sleep 0.05; done; "
              "test -e /run/cutwatch-ready && echo WATCHER-READY || echo WATCHER-NEVER-STARTED")
    out = g.run(script)
    assert "WATCHER-READY" in out, f"the watcher never started polling:\n{out[-600:]}"
    g.run("systemd-run -q --unit=cut-op -p Environment=HOME=/root bash /root/op.sh")
    g.ga.close()
    g.ga = None
    seen, text = vm.wait_for_any([MARK, "OP-FINISHED"], timeout=600)
    lab.power_cut(vm)
    assert seen == MARK, f"the operation finished before the cut point:\n{text[-600:]}"


def booted(g: sb.Guest) -> str:
    current = g.current()
    out = g.run("efibootmgr")
    label = [l for l in out.splitlines() if l.startswith(f"Boot{current}")]
    return label[0].split("\t")[0] if label else current


def trial(group: str, name: str, source, fw_source) -> str:
    tag = f"pc-{group}-{name}"
    watch, delay = {"sign": SIGN_CUTS, "upgrade": UPGRADE_CUTS, "setup": SETUP_CUTS}[group][name]
    disk = base_disk.overlay(source, tag)
    fw = WORK / f"{tag}-fw.fd"
    fw.unlink(missing_ok=True)
    if fw_source:
        shutil.copy2(fw_source, fw)
    operation = {"sign": RESIGN, "upgrade": UPGRADE, "setup": SETUP}[group]

    vm = VM(tag, disk=str(disk), secure_vars=str(fw), ram="3072", smp="2")
    vm.start()
    try:
        vm.serial_connect()
        g = sb.Guest(vm)
        g.up()
        cut_during(vm, g, operation, watch, delay, flush=group == "setup")
    finally:
        vm.stop()

    sb._step(f"{tag}: power is back")
    with lab.machine(tag, disk, fw, ram="3072", smp="2") as g:
        first = f"booted '{booted(g)}', kernel {g.run('uname -r').strip()}, enforced={g.enforced()}"
        g.run("systemctl --failed --no-legend; tail -5 /root/op.log; ls -l /boot/EFI/Linux /boot/EFI/BOOT", ok=False)
        # a cut mid-write can leave the FAT boot partition mounted read-only: check it first
        g.run("findmnt -no OPTIONS /boot; grep ' /boot ' /etc/fstab; journalctl -b --no-pager | grep -i 'fat-fs' | tail -5; "
              "if findmnt -no OPTIONS /boot | grep -qw ro || journalctl -b --no-pager | grep -qi 'fat-fs.*error'; then "
              "echo BOOT-REPAIR; d=$(findmnt -no SOURCE /boot); umount /boot && { fsck.fat -a $d; mount /boot; }; fi", ok=False)
        if group == "setup":
            state = g.run("samurai security secureboot status", ok=False)
            g.run("ls /etc/samurai /etc/kernel; find /var/lib/sbctl -type f -printf '%s %p\\n'", ok=False)
            if not g.enforced():
                # the documented way on: run setup again (or the keys already went in)
                if "firmware in setup mode:   yes" in state:
                    g.run(f"{SETUP} 2>&1", timeout=900)
                g.reboot()
        else:
            assert g.enforced(), "Secure Boot is no longer enforced"
            g.run("samurai security secureboot verify", ok=False)
            if group == "upgrade":
                # a pacman cut short may leave an empty database entry: remove it, then reinstall
                # files written moments before the cut can be empty; pacman keeps an empty preset as it is
                g.run("find /etc/mkinitcpio.d -name '*.preset' -empty -print -delete")
                g.run("for d in /var/lib/pacman/local/*/; do [ -s $d/desc ] && [ -s $d/files ] || rm -rf $d; done; "
                      "rm -f /var/lib/pacman/db.lck && pacman -S --noconfirm --overwrite '*' linux >/tmp/k.log 2>&1 "
                      "|| { tail -30 /tmp/k.log; false; }", timeout=900)
                # the documented repair when no initramfs copy fits the installed kernel
                g.run("samurai security secureboot verify || { mkinitcpio -P 2>&1 | tail -40; "
                      "samurai security secureboot sync 2>&1; }", timeout=900)
            else:
                g.run("samurai security secureboot sync || { mkinitcpio -P && samurai security secureboot sync; }",
                      timeout=900)
            g.reboot()
        g.verified()
        if group == "upgrade":
            assert g.run("uname -r").strip() != OLD_RELEASE
        g.run("test -d /usr/lib/modules/$(uname -r) && modprobe loop")
        assert g.current() == g.entry("Samurai OS"), f"after the repair booted {booted(g)}"
    disk.unlink()
    fw.unlink(missing_ok=True)
    return first


def prepare(mirror, groups: list[str]) -> dict:
    ready, fw = lab.ready(mirror)
    sources = {"sign": (ready, fw)}
    if "upgrade" in groups:
        disk = base_disk.overlay(ready, "pc-old")
        copy = WORK / "pc-old-fw.fd"
        shutil.copy2(fw, copy)
        with lab.machine("pc-old", disk, copy) as g:
            g.run(f"pacman -U --noconfirm {OLD_KERNEL} >/tmp/k.log 2>&1 || {{ tail -30 /tmp/k.log; false; }}",
                  timeout=900)
            g.reboot()
            g.verified()
            assert g.run("uname -r").strip() == OLD_RELEASE
        sources["upgrade"] = (disk, copy)
    if "setup" in groups:
        disk = base_disk.overlay(lab.base(mirror), "pc-presetup")
        with lab.machine("pc-presetup", disk) as g:
            g.run("printf 'Server = https://geo.mirror.pkgbuild.com/$repo/os/$arch\\n' > /etc/pacman.d/mirrorlist && "
                  "pacman -Syu --noconfirm >/tmp/syu.log 2>&1 || { tail -30 /tmp/syu.log; false; }", timeout=900)
            upgrade_tools(g, mirror)
        sources["setup"] = (disk, None)
    return sources


def test_power_cuts(mirror):
    groups = os.environ.get("SAMURAI_TEST_CUT_ONLY", "sign,upgrade,setup").split(",")
    sources = prepare(mirror, groups)
    cases = [(group, name) for group in groups
             for name in {"sign": SIGN_CUTS, "upgrade": UPGRADE_CUTS, "setup": SETUP_CUTS}[group]]
    results: dict[str, str] = {}
    failed = []
    with concurrent.futures.ThreadPoolExecutor(int(os.environ.get("SAMURAI_TEST_CUT_JOBS", "3"))) as pool:
        jobs = {pool.submit(trial, g, n, *sources[g]): f"{g}/{n}" for g, n in cases}
        for job in concurrent.futures.as_completed(jobs):
            try:
                results[jobs[job]] = "PASS  " + job.result()
            except BaseException:  # noqa: BLE001 - every trial must be reported
                results[jobs[job]] = "FAIL  " + traceback.format_exc()[-2500:]
                failed.append(jobs[job])
            print(f"\n##### {jobs[job]}: {results[jobs[job]]}", flush=True)
    print("\n===== power cut summary")
    for key in sorted(results):
        print(f"{key}: {results[key].splitlines()[0] if results[key].startswith('PASS') else 'FAIL'}")
    assert not failed, f"failed trials: {failed}"
