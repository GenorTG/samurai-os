"""The whole migration chain on a Garuda-shaped machine (docs/MIGRATION.md):

  prep on the old system (static `samurai`: scan, answers, prep usb onto a USB stick)
  -> boot the stick -> `samurai-install --migrate auto` (online: packages really installed)
  -> Samurai boots: data byte-identical, identity, services, OpenSnitch AND firewalld,
     safety snapshots read-only, OpenClaw node moved aside, old-system menu entry
  -> the OLD system boots from that entry (renamed subvolumes, its fstab works)
  -> `samurai migrate rollback` -> the old system is back on its original names.

The answers come from the prep wizard's CLI calls (`answers --desktop your-kde --exclude ...`,
`prep disks --json`). With SAMURAI_TEST_KDE_PKG (a samurai-settings-kde build with
`samurai-session`) the migrated user's KDE becomes the "Your KDE" session: SDDM logs in to
both sessions and each gets its own desktop files.

  SAMURAI_TEST_ISO=<online ISO built from this branch> \
  SAMURAI_TEST_STATIC_BIN=<musl static samurai> SAMURAI_VM_RUN_ID=<id> \
  [SAMURAI_TEST_KDE_PKG=<samurai-settings-kde-*.pkg.tar.zst>] \
  flock /tmp/samurai-vm.lock python3 -m pytest -q -s test_migrate_chain.py
"""
from __future__ import annotations

import base64
import os
import pathlib
import subprocess
import threading
import time

import pytest

import migrate_garuda
from conftest import INSTALL_TIMEOUT, find_iso
from vm import VM, WORK

BIN = os.environ.get("SAMURAI_TEST_STATIC_BIN", "")
KDE_PKG = os.environ.get("SAMURAI_TEST_KDE_PKG", "")
# copy the branch's installer into the live system (off: test the ISO exactly as built)
PUSH_BRANCH = os.environ.get("SAMURAI_TEST_PUSH_INSTALLER", "1") != "0"
# the old system's KDE look: what "Your KDE" must bring back
GARUDA_LNF = "org.garuda.dr460nized"
U = migrate_garuda.USER


def overlay(src: pathlib.Path, name: str) -> pathlib.Path:
    p = WORK / f"{name}.qcow2"
    p.unlink(missing_ok=True)
    subprocess.run(["qemu-img", "create", "-f", "qcow2", "-b", str(src.resolve()), "-F", "qcow2",
                    str(p)], check=True)
    return p


def drain(vm: VM) -> None:
    def loop() -> None:
        while vm.proc is not None and vm.proc.poll() is None:
            try:
                vm.serial_read(max_wait=0.5)
            except OSError:
                break
    threading.Thread(target=loop, daemon=True).start()


# further drives of the computer (the fan-dragon variant's data disk)
DRIVES: list[pathlib.Path] = []


def machine(name: str, disk: pathlib.Path, stick: pathlib.Path | None, *, serial_login: bool = False) -> VM:
    """The computer: its one disk, the USB stick when plugged (boots first), UEFI vars kept."""
    vm = VM("migrate-chain", disk=str(disk), ram="6144", smp="4")
    vm.keep_vars = True
    vm.disk_bootindex = 1     # with the stick's bootindex, an unlisted disk is never connected
    for extra in DRIVES:
        vm.extra_args += ["-drive", f"file={extra},if=virtio,format=qcow2"]
    if stick is not None:
        vm.extra_args += ["-device", "qemu-xhci,id=xhci", "-drive",
                          f"if=none,id=stick,format=raw,file={stick}",
                          "-device", "usb-storage,bus=xhci.0,drive=stick,bootindex=0,removable=on"]
    vm.start()
    vm.serial_connect()
    if not serial_login:   # a drain thread would eat the prompt login_root waits for
        drain(vm)
    return vm


def push(ga, src: pathlib.Path, dst: str, mode: str = "755") -> None:
    fh = ga._call("guest-file-open", path=dst + ".part", mode="w")["return"]  # pylint: disable=protected-access
    with open(src, "rb") as f:
        while chunk := f.read(48 * 1024):
            ga._call("guest-file-write", handle=fh,  # pylint: disable=protected-access
                     **{"buf-b64": base64.b64encode(chunk).decode()})
    ga._call("guest-file-close", handle=fh)  # pylint: disable=protected-access
    ga.exec(f"mv {dst}.part {dst} && chmod {mode} {dst}")


def sh(ga, cmd: str, timeout: float = 600) -> str:
    rc, out = ga.exec(cmd, timeout=timeout, check=False)
    print(f"$ {cmd[:160]}\n{out[-3000:]}", flush=True)
    return out


def assert_clean_boot(ga, what: str) -> None:
    """Boot finished with no failed unit (a stale fstab line = 90 s wait + `degraded`)."""
    out = sh(ga, "timeout 240 systemctl is-system-running --wait; systemctl --failed --no-legend --plain")
    lines = [l for l in out.splitlines() if l.strip()]
    assert lines and lines[0] == "running" and len(lines) == 1, f"{what}: {out}"


def login(ga, session: str) -> str:
    """SDDM autologin of the user into `session`; returns the session plasmashell started in
    and the look-and-feel its kdeglobals names, then logs out again."""
    sh(ga, f"mkdir -p /etc/sddm.conf.d && printf '[Autologin]\\nUser={U}\\nSession={session}.desktop\\nRelogin=false\\n' "
           "> /etc/sddm.conf.d/zz-test-autologin.conf && systemctl restart sddm")
    out = sh(ga, f"for i in $(seq 120); do p=$(pgrep -u {U} -x plasmashell | head -1); [ -n \"$p\" ] && break; sleep 2; done; "
                 "echo PLASMASHELL=$p; sleep 15; tr '\\0' '\\n' < /proc/$p/environ | grep '^SAMURAI_SESSION='; "
                 f"grep '^LookAndFeelPackage=' /home/{U}/.config/kdeglobals || echo LNF-NONE; "
                 # why a session did not start, when it did not
                 f"[ -n \"$p\" ] || {{ journalctl -b -u sddm --no-pager | tail -25; "
                 f"tail -25 /home/{U}/.local/share/sddm/wayland-session.log; loginctl list-sessions; }}", 400)
    sh(ga, f"systemctl stop sddm; loginctl terminate-user {U}; for i in $(seq 60); do "
           f"pgrep -u {U} -x plasmashell >/dev/null || pgrep -u {U} kwin_wayland >/dev/null || break; sleep 2; done; "
           # logind must have let the user go, or the next autologin's session fails to open
           f"for i in $(seq 60); do loginctl show-user {U} >/dev/null 2>&1 || break; sleep 2; done; loginctl list-users; "
           "rm -f /etc/sddm.conf.d/zz-test-autologin.conf; echo LOGGED-OUT", 200)
    return out


def your_kde(ga) -> None:
    """samurai-session on the migrated system: the old KDE is the "Your KDE" session."""
    name = pathlib.Path(KDE_PKG).name
    push(ga, pathlib.Path(KDE_PKG), f"/root/{name}", "644")
    sh(ga, f"pacman -U --noconfirm /root/{name} 2>&1 | tail -2; ls /usr/share/wayland-sessions/")
    # what samurai-install runs in migration mode once the package is on the target
    out = sh(ga, f"runuser -u {U} -- env HOME=/home/{U} samurai-session capture your-kde && "
                 "samurai-session default your-kde && cat /var/lib/sddm/state.conf")
    assert "Session=/usr/share/wayland-sessions/samurai-your-kde.desktop" in out, out
    yk = login(ga, "samurai-your-kde")
    assert "SAMURAI_SESSION=your-kde" in yk and f"LookAndFeelPackage={GARUDA_LNF}" in yk, yk
    sam = login(ga, "samurai")
    assert "SAMURAI_SESSION=samurai" in sam and GARUDA_LNF not in sam, sam
    yk = login(ga, "samurai-your-kde")
    assert "SAMURAI_SESSION=your-kde" in yk and f"LookAndFeelPackage={GARUDA_LNF}" in yk, yk
    st = sh(ga, f"runuser -u {U} -- env HOME=/home/{U} samurai-session status")
    assert "active: your-kde" in st and "samurai: kept copy" in st, st


def reboot(vm: VM, ga) -> object:
    _, boot = ga.exec("cat /proc/sys/kernel/random/boot_id")
    try:
        ga.exec("sync; systemctl reboot", check=False, timeout=20)
    except (OSError, TimeoutError, KeyError, RuntimeError):
        pass
    ga.close()
    time.sleep(40)
    ga = vm.qga(timeout=900)
    _, again = ga.exec("cat /proc/sys/kernel/random/boot_id")
    assert boot.strip() != again.strip(), "the machine did not reboot"
    return ga


def set_limine_default(ga, title_prefix: str | None) -> None:
    """Make the entry whose title starts with `title_prefix` Limine's default (None: the first)."""
    script = r"""
import re, sys
p = "/boot/limine/limine.conf"
t = open(p).read()
t = re.sub(r"(?m)^default_entry:.*\n", "", t)
if sys.argv[1]:
    titles = [l for l in t.splitlines() if l.startswith("/")]
    n = next(i for i, l in enumerate(titles, 1) if l.startswith(sys.argv[1]))
    t = f"default_entry: {n}\n" + t
open(p, "w").write(t)
"""
    ga.exec(f"python3 -c '{script}' '{title_prefix or ''}'")


def chain_inputs(mirror) -> tuple[pathlib.Path, pathlib.Path, pathlib.Path]:
    """(iso, disk overlay of the Garuda fixture, blank 4 GiB stick); the ISO is served by `mirror`."""
    iso = find_iso()
    disk = overlay(migrate_garuda.build(), "migrate-chain-disk")
    stick = WORK / "migrate-chain-stick.img"
    # a blank stick: truncate alone keeps the last run's bootable image, which boots first
    stick.unlink(missing_ok=True)
    subprocess.run(["truncate", "-s", "4G", str(stick)], check=True)
    (mirror.dir / iso.name).unlink(missing_ok=True)
    try:  # a root-owned ISO (ci/build-iso.sh) cannot be hard-linked: fs.protected_hardlinks
        os.link(iso, mirror.dir / iso.name)
    except OSError:
        subprocess.run(["cp", "--reflink=auto", str(iso), str(mirror.dir / iso.name)], check=True)
    return iso, disk, stick


def prep_stick(iso: pathlib.Path, disk: pathlib.Path, stick: pathlib.Path, esp: str = "replace-swap",
               before_off=None) -> str:
    """The old system: the wizard's CLI calls write the stick. Returns the identity fingerprints."""
    vm = machine("old", disk, stick)
    try:
        ga = vm.qga(timeout=900)
        push(ga, pathlib.Path(BIN), "/usr/local/bin/samurai")
        sh(ga, "pacman -Sy --noconfirm --needed mtools dosfstools curl >/dev/null 2>&1; echo deps=$?", 900)
        before = sh(ga, f"cat /etc/ssh/ssh_host_ed25519_key | sha256sum; sha256sum /var/lib/tailscale/tailscaled.state; "
                        f"grep '^{U}:' /etc/shadow | cut -d: -f2 | sha256sum")
        # the user's KDE on the old system (Garuda's look and panels)
        sh(ga, f"su {U} -c 'mkdir -p ~/.config && printf \"[KDE]\\\\nLookAndFeelPackage={GARUDA_LNF}\\\\n\" > ~/.config/kdeglobals'; "
               f"grep LookAndFeel /home/{U}/.config/kdeglobals")
        # the wizard's calls: scan, answers with the user's choices (no hand-edited TOML)
        out = sh(ga, "SUDO_USER=g samurai migrate scan --out /root/inv.json && SUDO_USER=g samurai migrate answers --out /root/answers.toml "
                     "--desktop your-kde --exclude openclaw-node && cat /root/answers.toml")
        assert f'esp = "{esp}"' in out and 'exclude = ["openclaw-node"]' in out, out
        assert '[desktop]\ndefault = "your-kde"' in out, out
        assert 'old_prefix = "@old-garuda"' in out
        # nothing left behind: what only the old root holds is selected by the scan's defaults
        for leftover in ("leftover.opt.fixture-app", "leftover.usr-local.bin", "leftover.etc",
                         "leftover.var-lib.fixture-svc"):
            assert f'"{leftover}"' in out, f"{leftover} not in the answers"
        sh(ga, f"curl -fsS http://10.0.2.2:8966/{iso.name} -o /root/s.iso && ls -la /root/s.iso", 1800)
        dev = sh(ga, "lsblk -dno PATH,TRAN | awk '$2==\"usb\"{print $1}'").strip()
        assert dev.startswith("/dev/sd"), f"no USB stick seen: {dev!r}"
        disks = sh(ga, "samurai migrate prep disks --json")     # the wizard's stick list
        assert f'"path": "{dev}"' in disks and '"refused": null' in disks, disks
        assert "/dev/vda" not in disks, "a fixed disk was offered as a stick"
        out = sh(ga, f"samurai migrate prep usb --iso /root/s.iso --target {dev} --answers /root/answers.toml --yes 2>&1 | tail -3", 1800)
        assert "SAMURAI-MIG partition" in out, out
        if before_off:
            before_off(ga)
        try:
            ga.exec("systemctl poweroff", check=False, timeout=20)
        except (OSError, TimeoutError, KeyError, RuntimeError):
            pass
        ga.close()
        vm.proc.wait(timeout=180)
    finally:
        vm.stop()
    return before


def push_branch_installer(ga, gui: bool = False) -> None:
    """The branch's installer files over the ISO's (when the ISO was built before them)."""
    push(ga, pathlib.Path(BIN), "/usr/local/bin/samurai")
    repo = pathlib.Path(__file__).resolve().parents[2]
    for f in ("samurai-migrate-profile", "samurai-install", "validate-profile.py"):
        push(ga, repo / "installer" / f, f"/usr/local/bin/{f}")
    push(ga, repo / "installer" / "disk" / "samurai_disk" / "run.py",
         "/usr/lib/samurai-installer/disk/samurai_disk/run.py", "644")
    if gui:
        g = repo / "installer" / "gui"
        for f in ("samurai-installer-helper", "samurai_installer/backend.py",
                  "samurai_installer/system.py", "qml/Main.qml", "qml/pages/Migrate.qml"):
            push(ga, g / f, f"/usr/lib/samurai-installer/{f}",
                 "755" if f == "samurai-installer-helper" else "644")


def migrate_cli(disk: pathlib.Path, stick: pathlib.Path) -> None:
    """Boot the stick and run the terminal installer's migration (online)."""
    vm = machine("live", disk, stick, serial_login=True)
    try:
        vm.login_root(timeout=400)
        ga = vm.ensure_qga()
        drain(vm)
        if PUSH_BRANCH:
            push_branch_installer(ga)
        out = sh(ga, "SAMURAI_SERIAL_CONSOLE=1 samurai-install --migrate auto --yes >/dev/null 2>&1; rc=$?; echo MIGRATE-RC=$rc; "
                     "grep -E 'migrat|FATAL|WARNING|applied|FAILED|old-system' /var/log/samurai/install.log | tail -60; sync",
                 INSTALL_TIMEOUT)
        assert "MIGRATE-RC=0" in out, out
        try:
            ga.exec("systemctl poweroff", check=False, timeout=20)
        except (OSError, TimeoutError, KeyError, RuntimeError):
            pass
        ga.close()
        vm.proc.wait(timeout=180)
    finally:
        vm.stop()


def verify_migrated(disk: pathlib.Path, before: str, on_new=None, on_old=None) -> None:
    """Samurai boots with everything carried over; the old system boots; rollback works."""
    late: list[str] = []
    # ------------------------------------------------ 3. Samurai: everything checked
    vm = machine("samurai", disk, None)
    try:
        ga = vm.qga(timeout=900)
        after = sh(ga, f"cat /etc/ssh/ssh_host_ed25519_key | sha256sum; sha256sum /var/lib/tailscale/tailscaled.state; "
                       f"grep '^{U}:' /etc/shadow | cut -d: -f2 | sha256sum")
        assert before.split()[0] == after.split()[0], "sshd host key changed"
        assert before.split()[2] == after.split()[2], "tailscaled.state changed"
        assert before.split()[-2] == after.split()[-2], "the user's password changed"
        data = sh(ga, f"cd {migrate_garuda.SAMPLE} && sha256sum -c --quiet /home/{U}/sample.sha256 && echo DATA-IDENTICAL")
        assert "DATA-IDENTICAL" in data, "sample data changed"
        # units may still be starting right after boot (tailscaled was "activating")
        st = sh(ga, "U='fixture-daemon fixture-svc tailscaled sshd opensnitchd firewalld'; for i in $(seq 30); do "
                    "systemctl is-active $U >/dev/null && nft list tables | grep -q 'inet firewalld' && break; sleep 2; done; "
                    "grep ^ID= /etc/os-release; for u in $U; do echo $u=$(systemctl is-active $u); done; "
                    "nft list tables; nft list ruleset | grep -c 'queue' ")
        assert "samurai" in st.lower()
        for u in ("fixture-daemon", "fixture-svc", "tailscaled", "sshd", "opensnitchd", "firewalld"):
            assert f"{u}=active" in st, f"{u} not active"
        assert "table inet firewalld" in st, "firewalld's table missing"
        assert int(st.strip().splitlines()[-1]) > 0, "OpenSnitch's queue rules missing"
        snaps = sh(ga, "mkdir -p /run/t && mount -o subvolid=5 $(findmnt -no SOURCE / | sed 's/\\[.*//') /run/t && "
                       "for s in @migrate-safety @migrate-safety_home @old-garuda @old-garuda_log; do echo $s $(btrfs property get -ts /run/t/$s ro); done; "
                       "ls /run/t; umount /run/t")
        assert "@migrate-safety ro=true" in snaps and "@migrate-safety_home ro=true" in snaps
        assert "@old-garuda ro=false" in snaps
        oc = sh(ga, f"ls /home/{U}/.openclaw 2>&1; cat /home/{U}/.local/share/samurai-migrate/excluded/openclaw-node/home/.openclaw/client/credentials.sqlite; "
                    f"ls /home/{U}/.config/systemd/user/default.target.wants/")
        assert "No such file" in oc and "identity" in oc and "openclaw-node" not in oc.split("identity")[-1]
        conf = sh(ga, "cat /boot/limine/limine.conf")
        assert "/Old system: Garuda Linux" in conf and "rootflags=subvol=@old-garuda" in conf
        assert conf.index("/Samurai OS") < conf.index("/Old system"), "Samurai must stay first"
        # state only the old root held, carried by the leftover items
        lo = sh(ga, f"/opt/fixture-app/bin/fixture-app; fixture-tool; cat /etc/fixture-new.conf; "
                    f"cat /var/lib/fixture-svc/state.db; stat -c %a /var/lib/fixture-svc; "
                    f"cat /home/{U}/.config/fixture-messenger/session.json; "
                    "grep -E 'leftover' /var/lib/samurai/migrate/last-import.txt")
        # bulk data is shared with the old root (reflink), never copied: ~0 exclusive bytes
        du = sh(ga, "btrfs filesystem du -s --raw /opt/fixture-app/blob.bin | tail -1")
        assert du.split()[0].isdigit() and int(du.split()[1]) < (1 << 20), f"blob.bin was copied: {du}"
        for want in ("fixture-app-ok", "fixture-tool-ok", "answer=42", "fixture-svc-state", "750",
                     "fixture-session-token"):
            assert want in lo, f"{want} missing after the migration: {lo}"
        pk = sh(ga, "pacman -Q firefox opensnitch tailscale docker")
        assert "error" not in pk, "mapped packages were not installed"
        # docker's group only exists once the packages step has installed docker: the user
        # merge must run again after it (config.users runs first)
        grp = sh(ga, f"id -nG {U}")
        assert "docker" in grp.split() and "wheel" in grp.split(), f"group memberships lost: {grp}"
        ff = sh(ga, f"P=$(ls -d /home/{U}/.mozilla/firefox/*.default-release /home/{U}/.config/mozilla/firefox/*.default-release 2>/dev/null | head -1); "
                    "python3 -c \"import sqlite3,sys;print('CANARY',sqlite3.connect(sys.argv[1]).execute(\\\"select count(*) from moz_places where url like '%history-canary'\\\").fetchone()[0])\" \"$P/places.sqlite\"")
        assert "CANARY 1" in ff

        if on_new:
            on_new(ga)

        # ------------------------------------------------ 3b. "Your KDE" beside Samurai
        # (failures are reported at the end: the way back below must be proven regardless)
        if KDE_PKG:
            try:
                your_kde(ga)
                print("YOUR-KDE-OK", flush=True)
            except AssertionError as e:
                late.append(f"Your KDE: {e}")

        # ------------------------------------------------ 4. the way back: the old system boots
        set_limine_default(ga, "/Old system")
        ga = reboot(vm, ga)
        old = sh(ga, f"grep ^ID= /etc/os-release; findmnt -no OPTIONS /; findmnt -no SOURCE /home; "
                     f"cd {migrate_garuda.SAMPLE} && sha256sum -c --quiet /home/{U}/sample.sha256 && echo OLD-DATA-OK; "
                     "systemctl is-system-running; systemctl --failed --no-legend")
        assert "ID=garuda" in old and "subvol=/@old-garuda" in old and "OLD-DATA-OK" in old, old
        assert_clean_boot(ga, "old system")
        if on_old:
            on_old(ga)
        # back to Samurai (its ESP is not mounted by the old system)
        sh(ga, "mkdir -p /run/e && mount $(blkid -t PARTLABEL=EFI -o device | head -1 || true) /run/e 2>/dev/null; "
               "mountpoint -q /run/e || mount $(lsblk -lnpo NAME,PARTTYPE | awk '$2==\"c12a7328-f81f-11d2-ba4b-00a0c93ec93b\"{print $1}' | tail -1) /run/e; "
               "sed -i '/^default_entry:/d' /run/e/limine/limine.conf; umount /run/e")
        ga = reboot(vm, ga)
        assert "samurai" in sh(ga, "grep ^ID= /etc/os-release").lower()
        assert_clean_boot(ga, "Samurai after the old system")

        # ------------------------------------------------ 5. rollback: original names back
        # the branch binary: the installed samurai-tools is the published one until this releases
        push(ga, pathlib.Path(BIN), "/usr/local/bin/samurai-branch")
        out = sh(ga, "samurai-branch migrate rollback; samurai-branch migrate rollback --yes")
        assert "done:" in out, out
        ga = reboot(vm, ga)
        back = sh(ga, f"grep ^ID= /etc/os-release; findmnt -no OPTIONS /; cd {migrate_garuda.SAMPLE} && "
                      f"sha256sum -c --quiet /home/{U}/sample.sha256 && echo BACK-DATA-OK")
        assert "ID=garuda" in back and "BACK-DATA-OK" in back, back
        assert any(o.endswith("subvol=/@") or "subvol=/@," in o for o in back.splitlines()), back
        assert_clean_boot(ga, "rolled-back system")
        print("ROLLBACK-OK", flush=True)
        ga.close()
    finally:
        vm.stop()
    assert not late, late


@pytest.mark.skipif(not BIN, reason="SAMURAI_TEST_STATIC_BIN not set")
def test_migrate_chain(mirror):
    iso, disk, stick = chain_inputs(mirror)
    before = prep_stick(iso, disk, stick)
    migrate_cli(disk, stick)
    verify_migrated(disk, before)
