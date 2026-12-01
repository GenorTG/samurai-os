"""The online edition without a network (live medium, cable pulled in QEMU): the wizard
cannot be left at Welcome, says how to connect, keeps saying it on later pages, refuses to
start, and the terminal installer leaves the disk alone.

Needs the ONLINE ISO built from this tree (SAMURAI_TEST_ISO).
"""
from __future__ import annotations

import time

from boot_screen import Screen
from conftest import find_iso
from test_installer_gui import INSTALL_ICON, PASSPHRASE, PASSWORD, USER, guest, wait_guest
from vm import VM

BLOCK = "connect to the internet to continue"
BANNER = "the installation cannot start"
WELCOME_ONLY = "reuse an earlier setup"


def connectivity(vm: VM, wanted: str, timeout: float = 90) -> None:
    wait_guest(vm, "nmcli networking connectivity check; echo", wanted, timeout, step=3)


def test_the_wizard_and_the_terminal_installer_require_the_network():
    vm = VM("netgate", iso=str(find_iso()), disk_size="48G", ram="6144", smp="4", graphical=True)
    vm.start()
    try:
        vm.network(False)                       # no cable from the first moment
        vm.serial_connect()
        vm.login_root(timeout=400)
        started = time.time()
        wait_guest(vm, "pgrep -u live -x plasmashell >/dev/null && echo SHELL-UP", "SHELL-UP", 300)
        wait_guest(vm, "pgrep -u live -x ksplashqml >/dev/null || echo SPLASH-GONE", "SPLASH-GONE", 180)
        print(f"desktop without a network {time.time() - started:.0f}s after the console", flush=True)
        assert "online" in guest(vm, "cat /etc/samurai-iso-flavor"), "this test needs the online ISO"
        time.sleep(15)
        screen = Screen(vm)
        screen.shot("net-00-desktop")
        vm.click(*INSTALL_ICON, double=True)
        wait_guest(vm, "pgrep -u live -f '[s]amurai-installer/samurai-installer' >/dev/null "
                       "&& echo WIZARD-UP", "WIZARD-UP", 60)
        screen.wait_text("net-01", BLOCK, 60, step=2)
        screen.shot("net-01-welcome-offline")

        # Next is off: neither the shortcut nor the button leaves the page
        vm.key("alt", "right")
        time.sleep(1)
        buttons = screen.desktop.find("Next")          # greyed text: not always readable
        if buttons:
            screen.desktop.click_at(*buttons[-1])
        print("Next button found at", buttons[-1:] or "nowhere", flush=True)
        time.sleep(2)
        text = screen.text(screen.shot("net-02-next-refused"))
        assert BLOCK in text and WELCOME_ONLY in text, text

        # the button opens the desktop's network settings
        screen.desktop.click("Open network settings")
        wait_guest(vm, "pgrep -u live -f '[k]cm_networkmanagement' >/dev/null && echo KCM-UP", "KCM-UP", 40)
        time.sleep(8)
        settings = screen.shot("net-03-network-settings")
        print(screen.text(settings)[:800], flush=True)
        guest(vm, "pkill -u live -f '[k]cm_networkmanagement'; true")
        time.sleep(3)

        # linked, but the internet does not answer
        guest(vm, "cp /etc/hosts /tmp/hosts.orig; echo '127.0.0.1 ping.archlinux.org' >>/etc/hosts; "
                  "echo '::1 ping.archlinux.org' >>/etc/hosts; resolvectl flush-caches")
        vm.network(True)
        connectivity(vm, "limited")
        screen.wait_text("net-04", "internet is not reachable", 40, step=2)
        screen.shot("net-04-limited")

        # cable and internet: the block lifts by itself ("Check again" asks at once)
        guest(vm, "cp /tmp/hosts.orig /etc/hosts; resolvectl flush-caches")
        screen.desktop.click("Check again")
        screen.wait_text("net-05", "internet connected", 60, step=2)
        screen.shot("net-05-welcome-online")
        vm.key("alt", "right")
        time.sleep(2)
        assert WELCOME_ONLY not in screen.text(screen.shot("net-06-region"))

        # dropped on a later page: the banner stays there
        vm.network(False)
        screen.wait_text("net-07", BANNER, 40, step=2)
        screen.shot("net-07-banner-later-page")
        vm.network(True)
        connectivity(vm, "full")
        screen.wait("net-08", lambda p: BANNER not in screen.text(p), 40, step=2)

        # to the summary, as in test_installer_gui
        vm.key("alt", "right")                  # region -> disk
        time.sleep(1.5)
        for key in ("spc", "tab", "tab"):
            vm.key(key)
        vm.type_text(PASSPHRASE)
        vm.key("tab")
        vm.type_text(PASSPHRASE)
        vm.key("alt", "right")
        time.sleep(1.5)
        vm.type_text(USER)
        vm.key("tab")
        vm.type_text(PASSWORD)
        vm.key("tab")
        vm.type_text(PASSWORD)
        for _ in range(9):                      # user -> ... -> summary
            vm.key("alt", "right")
            time.sleep(1.2)
        screen.wait_text("net-09", "erase all data", 30, step=2)
        screen.shot("net-09-summary-online")

        vm.network(False)
        screen.wait_text("net-10", BANNER, 40, step=2)
        vm.key("spc")                           # the erase box is disabled
        vm.key("ctrl", "ret")
        time.sleep(3)
        screen.shot("net-10-summary-offline")
        assert "partitioning" not in guest(vm, "cat /var/log/samurai/install.log 2>/dev/null; true")

        # pulled between the last check and "Install now": the start checks again
        vm.network(True)
        connectivity(vm, "full")
        screen.wait("net-11", lambda p: BANNER not in screen.text(p), 40, step=2)
        vm.key("spc")
        time.sleep(0.5)
        screen.shot("net-11-confirmed")
        vm.network(False)
        vm.key("ctrl", "ret")
        time.sleep(8)
        refused = screen.shot("net-12-start-refused")
        text = screen.text(refused)
        print(text[:1500], flush=True)
        assert "needs internet" in text or "no network connection" in text, refused
        log = guest(vm, "cat /var/log/samurai/install.log 2>/dev/null; true")
        assert "partitioning" not in log, log
        assert guest(vm, "blkid /dev/vda* ; echo END").strip() == "END", "the disk was written"

        # the terminal installer, with something on the disk worth keeping
        guest(vm, "pkill -u live -f '[s]amurai-installer/samurai-installer'; true")
        guest(vm, "mkfs.ext4 -q -F -L keepme /dev/vda")
        before = guest(vm, "blkid -p /dev/vda")
        out = guest(vm, "timeout 120 samurai-install --profile /usr/share/samurai/profile-default.toml "
                        "--disk /dev/vda --yes 2>&1; echo RC=$?", timeout=150)
        print(out, flush=True)
        assert "no internet connection" in out and "Nothing was changed" in out and "RC=1" in out, out
        assert guest(vm, "blkid -p /dev/vda") == before and "keepme" in before, "the disk changed"
    except BaseException:
        vm.screendump("netgate-failed")
        raise
    finally:
        vm.stop()
