"""Samurai Migrate, the standalone migration app, on the Garuda-shaped machine (Plasma, user g).

Screen + mouse only for the wizard, like a person; effects are checked through the guest agent.

1. No install: the release tarball is unpacked in the home and started as the user and as root
   the way `sudo ./run` starts it (sudo drops WAYLAND_DISPLAY: the app finds the session
   itself). Each run saves a window screenshot; nothing of Samurai is installed by it.
2. The `samurai-migrate` package is installed with pacman from Arch's repositories alone: no
   other Samurai package comes along.
3. The app is clicked through: scan (as user, then as administrator through polkit), items,
   packages, desktop "Your KDE", the "left behind" review, save, download + verify the newest
   release, pick the stick, erase confirmation, polkit, write, done. The stick then holds the
   ISO and SAMURAI-MIG with the answers.

Screenshots: ~/.openclaw/workspace/samurai-shots/toolbox/migrate-app-*.png

  SAMURAI_TEST_MIGRATE_PKG=/abs/samurai-migrate-<ver>.pkg.tar.zst \\
  SAMURAI_TEST_MIGRATE_TAR=/abs/samurai-migrate-<ver>-x86_64.tar.gz \\
  [SAMURAI_TEST_MIGRATE_ISO=/abs/online.iso  (path typed instead of downloading the release)] \\
  SAMURAI_VM_RUN_ID=<id> flock /tmp/samurai-vm.lock python3 -m pytest -q -s test_migrate_app.py
"""
from __future__ import annotations

import base64
import os
import pathlib
import shlex
import subprocess
import time

import pytest

import migrate_garuda
from test_migrate_chain import drain, push, sh
from toolbox_gui import SHOTS, Desktop
from vm import VM, WORK

U = migrate_garuda.USER
PASSWORD = "old-password"
# KWin's socket name varies (wayland-0, wayland-1): take the one that exists
ENV = (f"runuser -u {U} -- env XDG_RUNTIME_DIR=/run/user/1000 "
       "WAYLAND_DISPLAY=$(cd /run/user/1000 && ls -d wayland-[0-9] | head -1) "
       "DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1000/bus")
DIR = f"/home/{U}/samurai-migrate"
UNIT = "samurai-migrate-test"


def _file(var: str) -> pathlib.Path:
    path = os.environ.get(var, "")
    if not path or not pathlib.Path(path).is_file():
        pytest.skip(f"set {var}")
    return pathlib.Path(path)


A11Y = "/usr/local/bin/atspi-press"


class GarudaDesktop(Desktop):
    """KWin on the Garuda fixture never takes the QEMU tablet (evdev gets the events, KWin lists
    the device, the cursor never moves: runs 10-14, docs in HANDOFF). Buttons are therefore
    pressed through AT-SPI, the app's own accessibility interface; screen text is still read
    by OCR and every step still leaves a screenshot."""

    def a11y(self, *args: str) -> str:
        quoted = " ".join(shlex.quote(a) for a in args)
        return sh(self.ga, f"{ENV} {A11Y} samurai-migrate {quoted} 2>&1; echo A11Y-RC=$?", 120)

    def click(self, phrase: str, index: int = 0, timeout: float = 60) -> None:  # type: ignore[override]
        self.wait_text(phrase, timeout)          # the control is on screen, as a person sees it
        out = self.a11y("press", phrase, str(index))
        if "A11Y-RC=0" not in out:
            print(self.a11y("dump"))
            raise AssertionError(f"could not press {phrase!r}: {out}")
        time.sleep(1)

    def authenticate(self, name: str = "auth") -> None:
        self.wait_text("Authentication is required", timeout=90)
        time.sleep(1.5)
        self.shot(name)
        self.vm.type_text(PASSWORD)
        self.vm.key("ret")

    def press(self, label: str, expect: str, tries: int = 3, wait: float = 25) -> None:
        """Click `label` until `expect` shows: the first click into a window that is not
        focused yet can be spent on focusing it (as in test_migrate_wizard)."""
        for _ in range(tries):
            self.click(label)
            try:
                self.wait_text(expect, wait)
                return
            except AssertionError:
                continue
        print(sh(self.ga, "grep -i -A5 tablet /proc/bus/input/devices; "
                          "journalctl -b --no-pager | grep -i -E 'tablet|usbhid|input:' | tail -8; "
                          f"journalctl -q -o cat _SYSTEMD_USER_UNIT={UNIT}.service | tail -20"))
        raise AssertionError(f"{label!r} never led to {expect!r}")

    def next(self) -> None:
        self.click("Next", index=0)
        time.sleep(2)

    def confirm(self, label: str) -> None:
        """The dialog's button: the last control with that name (the page's own comes first)."""
        self.wait_text("Cancel")
        self.click(label, index=-1)


def plasma(ga) -> None:
    """Autologin of g into Plasma (Wayland), and wait until the desktop is usable."""
    sh(ga, f"mkdir -p /etc/sddm.conf.d && printf '[Autologin]\\nUser={U}\\nSession=plasma.desktop\\n' "
           f"> /etc/sddm.conf.d/zz-test.conf && install -d -o {U} -g {U} /home/{U}/.config && "
           f"printf '[Daemon]\\nAutolock=false\\nLockOnResume=false\\n' > /home/{U}/.config/kscreenlockerrc && "
           f"chown {U}: /home/{U}/.config/kscreenlockerrc && systemctl --no-block restart sddm >/dev/null 2>&1")
    out = sh(ga, f"for i in $(seq 150); do pgrep -u {U} -x plasmashell >/dev/null && "
                 f"pgrep -u {U} -f polkit >/dev/null && "
                 f"! pgrep -u {U} -x ksplashqml >/dev/null && ls /run/user/1000/wayland-[0-9] >/dev/null 2>&1 "
                 "&& echo PLASMA-UP && break; sleep 2; done; "
                 f"ls /run/user/1000; pgrep -u {U} -a . | cut -c1-120 | head -40", 400)
    assert "PLASMA-UP" in out, out
    time.sleep(20)


def test_samurai_migrate_app(mirror):
    pkg, tar = _file("SAMURAI_TEST_MIGRATE_PKG"), _file("SAMURAI_TEST_MIGRATE_TAR")
    iso_local = os.environ.get("SAMURAI_TEST_MIGRATE_ISO", "")
    WORK.mkdir(parents=True, exist_ok=True)
    disk = WORK / "migrate-app-disk.qcow2"
    stick = WORK / "migrate-app-stick.img"
    disk.unlink(missing_ok=True)
    stick.unlink(missing_ok=True)
    subprocess.run(["qemu-img", "create", "-q", "-f", "qcow2", "-b", str(migrate_garuda.build().resolve()),
                    "-F", "qcow2", str(disk)], check=True)
    subprocess.run(["truncate", "-s", "8G", str(stick)], check=True)
    # one xHCI for the tablet and the stick: with `pointer=True` a second, unnamed controller
    # came first and the pointer never moved on screen (run 10: cursor parked mid-screen)
    vm = VM("migrate-app", disk=str(disk), ram="6144", smp="4")
    vm.keep_vars = True
    # vmport off: Garuda's kernel turns on the VMware VMMouse, which then takes QEMU's absolute
    # events and the tablet KWin reads gets none (run 13: tablet present, cursor never moved)
    vm.extra_args += ["-machine", "vmport=off",
                      "-device", "qemu-xhci,id=stickbus",
                      "-device", "usb-tablet,bus=stickbus.0",
                      "-drive", f"if=none,id=stick,format=raw,file={stick}",
                      "-device", "usb-storage,bus=stickbus.0,drive=stick,removable=on"]
    vm.start()
    try:
        vm.serial_connect()
        drain(vm)     # the old system logs to ttyS0: an unread serial port blocks its boot
        ga = vm.qga(timeout=900)
        plasma(ga)
        d = GarudaDesktop(vm, ga)
        print(sh(ga, "grep -B1 -A4 -i tablet /proc/bus/input/devices"))
        print(d.roomier_screen())
        d.shot("migrate-app-00-garuda-desktop")

        # ---------------------------------------------- 1. no install: the tarball
        push(ga, tar, f"/home/{U}/{tar.name}", "644")
        sh(ga, f"chown {U}: /home/{U}/{tar.name}; {ENV} tar -C /home/{U} -xzf /home/{U}/{tar.name}")
        before = sh(ga, "pacman -Qq | sort | sha256sum")
        out = sh(ga, f"{ENV} /home/{U}/samurai-migrate/run --grab /tmp/tar-user.png --grab-after 9000; "
                     "echo RC=$?; ls -la /tmp/tar-user.png", 120)
        assert "RC=0" in out and "tar-user.png" in out, out
        # as root, the way `sudo ./run` leaves the environment (no display variables)
        out = sh(ga, f"env -i PATH=/usr/bin SUDO_UID=1000 SUDO_USER={U} HOME=/root "
                     f"/home/{U}/samurai-migrate/run --grab /tmp/tar-root.png --grab-after 9000; "
                     "echo RC=$?; ls -la /tmp/tar-root.png", 120)
        assert "RC=0" in out and "tar-root.png" in out, out
        for name in ("tar-user", "tar-root"):
            local = SHOTS / f"migrate-app-01-{name}.png"
            fh = ga._call("guest-file-open", path=f"/tmp/{name}.png", mode="r")["return"]  # pylint: disable=protected-access
            data = b""
            while True:
                r = ga._call("guest-file-read", handle=fh, count=1 << 20)["return"]  # pylint: disable=protected-access
                data += base64.b64decode(r["buf-b64"])
                if r.get("eof"):
                    break
            ga._call("guest-file-close", handle=fh)  # pylint: disable=protected-access
            SHOTS.mkdir(parents=True, exist_ok=True)
            local.write_bytes(data)
            print("screenshot:", local)
        assert before == sh(ga, "pacman -Qq | sort | sha256sum"), "the tarball installed packages"

        # ---------------------------------------------- 2. the package, from Arch's repos alone
        push(ga, pkg, f"/root/{pkg.name}", "644")
        out = sh(ga, f"pacman -Sy >/dev/null 2>&1; pacman -U --noconfirm /root/{pkg.name} 2>&1 | tail -4; "
                     "echo; pacman -Qq | grep -i samurai; grep -c '^\\[samurai' /etc/pacman.conf", 900)
        assert "samurai-migrate" in out, out
        samurai_pkgs = [l for l in out.splitlines() if l.startswith("samurai")]
        assert samurai_pkgs == ["samurai-migrate"], f"other Samurai packages came along: {samurai_pkgs}"
        assert out.strip().splitlines()[-1] == "0", "the [samurai] repository was added"
        sh(ga, "ls -la /usr/lib/samurai-migrate /usr/share/polkit-1/actions/org.samurai.migrate.policy "
               "/usr/share/applications/samurai-migrate.desktop")

        # ---------------------------------------------- 3. the wizard, clicked through
        # (AT-SPI: the accessibility bus is part of any Plasma install; the press helper is
        # test-only and lives outside the package's paths)
        push(ga, pathlib.Path(__file__).with_name("atspi_press.py"), A11Y, "755")
        sh(ga, "pacman -Q at-spi2-core || pacman -S --noconfirm --needed at-spi2-core", 600)
        sh(ga, f"{ENV} systemd-run --user --collect --unit={UNIT} "
               "--setenv=QT_LINUX_ACCESSIBILITY_ALWAYS_ON=1 /usr/bin/samurai-migrate; sleep 5; "
               f"{ENV} systemctl --user is-active {UNIT}")
        d.wait_text("This system", 120)
        d.wait_text("garuda-src", 120)
        d.shot("migrate-app-10-scan-user")
        d.press("Scan as administrator", "Authentication is required")
        d.authenticate("migrate-app-11-auth-scan")
        d.wait_text("Scanned as administrator", 300)
        d.shot("migrate-app-12-scan-admin")
        d.next()
        d.wait_text("What comes along", 60)
        d.shot("migrate-app-13-items")
        d.next()
        d.wait_text("packages are installed again", 60)
        d.shot("migrate-app-14-packages")
        d.next()
        d.wait_text("Desktop at login", 60)
        d.click("Your KDE", index=-1)
        d.shot("migrate-app-15-desktop")
        d.next()
        d.wait_text("What will NOT come over", 60)
        d.shot("migrate-app-16-left-behind")
        d.next()
        d.click("Save answers")
        d.wait_guest(f"grep -qx 'default = \"your-kde\"' {DIR}/answers.toml", 300)
        d.wait_text("Saved:", 60)
        d.shot("migrate-app-17-saved")
        out = sh(ga, f"cat {DIR}/answers.toml")
        assert 'leftover.opt.fixture-app' in out and 'leftover.var-lib.fixture-svc' in out, out
        d.next()
        d.wait_text("Samurai OS image", 60)
        if iso_local:
            name = pathlib.Path(iso_local).name
            (mirror.dir / name).unlink(missing_ok=True)
            subprocess.run(["cp", "--reflink=auto", iso_local, str(mirror.dir / name)], check=True)
            sh(ga, f"{ENV} curl -fsS http://10.0.2.2:8966/{shlex.quote(name)} -o {DIR}/{shlex.quote(name)}", 1800)
            d.wait_text("path of a verified")
            out = d.a11y("focus", "Path of a verified image")
            if "A11Y-RC=0" not in out:
                print(d.a11y("dump"))
                raise AssertionError(out)
            vm.type_text(f"{DIR}/{name}")
        else:
            d.click("Download and verify")
            d.wait_guest(f"ls {DIR}/*.iso >/dev/null 2>&1 && ! pgrep -x curl >/dev/null && "
                         "! pgrep -f 'migrate prep [f]etch' >/dev/null", 3600)
            d.wait_text("Image:", 120)
        d.shot("migrate-app-18-image")
        d.next()
        d.wait_text("USB stick", 60)
        dev = sh(ga, "lsblk -dno PATH,TRAN | awk '$2==\"usb\"{print $1}'").strip()
        assert dev and d.find(dev), f"stick {dev} not shown"
        assert not d.find("/dev/vda"), "the system disk was offered"
        d.shot("migrate-app-19-stick")
        d.press("Write the stick", "Erase and write")
        d.shot("migrate-app-20-erase-confirm")
        d.confirm("Erase and write")
        d.authenticate("migrate-app-21-auth-write")
        d.wait_text("The stick is ready", 1800)
        d.shot("migrate-app-22-done")
        iso = sh(ga, f"ls {DIR}/*.iso").split()[0]
        out = sh(ga, f"partprobe {dev} 2>/dev/null; sleep 2; lsblk -lno NAME,LABEL {dev}; "
                     f"cmp -i 1048576 -n 268435456 {iso} {dev} && echo ISO-HEAD-OK; "
                     f"mkdir -p /run/mig && mount -L SAMURAI-MIG /run/mig && cat /run/mig/answers.toml; umount /run/mig; "
                     "journalctl -q -t samurai-gui-helper -o cat | tail -5", 600)
        assert "SAMURAI-MIG" in out and "ISO-HEAD-OK" in out and 'default = "your-kde"' in out, out
        log = sh(ga, f"journalctl -q -o cat _SYSTEMD_USER_UNIT={UNIT}.service | tail -50")
        bad = [l for l in log.splitlines() if ("qrc:" in l or "TypeError" in l or "ReferenceError" in l)
               and "Created graphical object was not placed" not in l]
        assert not bad, bad
        print("MIGRATE-APP-OK", flush=True)
        ga.close()
    finally:
        vm.stop()
        disk.unlink(missing_ok=True)
        stick.unlink(missing_ok=True)
