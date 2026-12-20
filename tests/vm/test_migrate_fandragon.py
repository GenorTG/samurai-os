"""The migration chain on fan-dragon's layout (test_migrate_chain.py, same environment):
no swap partition (the btrfs is shrunk for a new ESP), a swap file, a second data disk in
fstab, ufw and a container store. The first install run is stopped by a power cut while the
new system is being installed; the second one finishes and removes the old swap file.

  SAMURAI_TEST_ISO=<iso> SAMURAI_TEST_STATIC_BIN=<samurai> SAMURAI_TEST_PUSH_INSTALLER=0 \
  SAMURAI_VM_RUN_ID=<id> flock /tmp/samurai-vm.lock python3 -m pytest -q -s test_migrate_fandragon.py
"""
from __future__ import annotations

import time

import pytest

import migrate_garuda
import test_migrate_chain as chain
from conftest import INSTALL_TIMEOUT
from vm import VM

INSTALL = "samurai-install --migrate auto --yes --remove-old-swap"


def live(disk, stick) -> tuple[VM, object]:
    vm = chain.machine("live", disk, stick, serial_login=True)
    vm.login_root(timeout=400)
    ga = vm.ensure_qga()
    chain.drain(vm)
    if chain.PUSH_BRANCH:
        chain.push_branch_installer(ga)
    return vm, ga


def cut_then_finish(disk, stick) -> None:
    vm, ga = live(disk, stick)
    try:
        chain.sh(ga, f"SAMURAI_SERIAL_CONSOLE=1 setsid {INSTALL} >/dev/null 2>&1 </dev/null & echo started")
        out = chain.sh(ga, "for i in $(seq 600); do grep -q 'installing base system' /var/log/samurai/install.log && break; "
                           "sleep 2; done; sleep 90; grep -E 'SHRINK|shrink|installing base|FATAL' /var/log/samurai/install.log; "
                           "lsblk -o NAME,SIZE,FSTYPE,PARTLABEL", 1500)
        assert "installing base system" in out and "FATAL" not in out, out
    finally:
        vm.proc.kill()          # the power goes: no cleanup runs
        vm.proc.wait(timeout=60)
    print("POWER-CUT", flush=True)
    vm, ga = live(disk, stick)
    try:
        out = chain.sh(ga, f"SAMURAI_SERIAL_CONSOLE=1 {INSTALL} >/dev/null 2>&1; rc=$?; echo MIGRATE-RC=$rc; "
                           "grep -E 'migrat|FATAL|WARNING|applied|FAILED|old-system|unfinished|did not finish|swap' "
                           "/var/log/samurai/install.log | tail -70; lsblk -o NAME,SIZE,FSTYPE,PARTLABEL; sync",
                       INSTALL_TIMEOUT)
        assert "MIGRATE-RC=0" in out and "did not finish" in out, out
        try:
            ga.exec("systemctl poweroff", check=False, timeout=20)
        except (OSError, TimeoutError, KeyError, RuntimeError):
            pass
        ga.close()
        vm.proc.wait(timeout=180)
    finally:
        vm.stop()


@pytest.mark.skipif(not chain.BIN, reason="SAMURAI_TEST_STATIC_BIN not set")
def test_migrate_fandragon(mirror):
    fixture = migrate_garuda.build(fandragon=True)
    iso, disk, stick = chain.chain_inputs(mirror)
    disk = chain.overlay(fixture, "migrate-fd-disk")
    data = chain.overlay(migrate_garuda.data_disk(), "migrate-fd-data")
    chain.DRIVES[:] = [data]
    esp_hash: list[str] = []

    def before_off(ga):
        esp_hash.append(chain.sh(ga, "umount /boot/efi && sha256sum /dev/vda1").split()[0])

    before = chain.prep_stick(iso, disk, stick, esp="shrink-root", before_off=before_off)
    cut_then_finish(disk, stick)

    def on_new(ga):
        out = chain.sh(ga, "cat /etc/fstab; findmnt -no FSTYPE,OPTIONS /mnt/sata-ssd; cd /mnt/sata-ssd && "
                           "sha256sum -c model.sha256; sha256sum /dev/vda1; lsblk -o NAME,SIZE,FSTYPE,PARTLABEL; "
                           "swapon --show=NAME --noheadings")
        assert "/mnt/sata-ssd btrfs nofail 0 0" in out and "model.bin: OK" in out, out
        assert esp_hash[0] in out, "the old boot partition changed"
        assert "/swap/swapfile" not in out and "zram" in out, out
        store = chain.sh(ga, "S=/var/lib/containerd/fixture; stat -c '%h %F %n' $S/layer.bin $S/whiteout; "
                             "getfattr -m - -d $S/opaque; btrfs filesystem du -s --raw $S/layer.bin | tail -1; "
                             "cat /var/lib/docker/volumes/v1/_data/db; systemctl is-enabled docker; "
                             "firewall-cmd --list-rich-rules; grep -E 'docker|fstab|firewall' /var/lib/samurai/migrate/last-import.txt")
        for want in ("2 regular file", "character special file", "trusted.overlay.opaque", "volume-data",
                     "enabled", 'port port="2222" protocol="tcp" accept'):
            assert want in store, f"{want} missing: {store}"
        du = next(l for l in store.splitlines() if l.rstrip().endswith("layer.bin") and all(w.isdigit() for w in l.split()[:2]))
        assert int(du.split()[1]) < (1 << 20), f"the container layer was copied, not shared: {du}"
        out = chain.sh(ga, "for i in $(seq 80); do [ -e /var/lib/samurai/migrate/remove-old-swap.json ] || break; sleep 5; done; "
                           "ls /var/lib/samurai/migrate; journalctl -b -u samurai-migrate-old-swap --no-pager | tail; "
                           "mkdir -p /run/t && mount -o subvolid=5 $(findmnt -no SOURCE / | sed 's/\\[.*//') /run/t; "
                           "ls -la /run/t /run/t/@old-garuda/swap; cat /run/t/@old-garuda/etc/fstab; umount /run/t", 600)
        assert "removed, 1.0 GiB" in out and "# swap file removed by the Samurai OS migration" in out, out
        assert "@samurai-failed" in out, "the cut run's half-installed subvolumes are kept"

    def on_old(ga):
        out = chain.sh(ga, "findmnt -no OPTIONS /mnt/sata-ssd; cd /mnt/sata-ssd && sha256sum -c model.sha256; "
                           "ls /swap; cat /proc/swaps; cat /var/lib/containerd/fixture/opaque/../layer.bin | wc -c")
        assert "model.bin: OK" in out and "67108864" in out, out

    started = time.time()
    chain.verify_migrated(disk, before, on_new=on_new, on_old=on_old)
    print(f"FANDRAGON-OK verify took {time.time() - started:.0f}s", flush=True)
