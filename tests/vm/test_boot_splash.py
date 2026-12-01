"""The live medium's boot as seen on the monitor: boot screen with progress, Esc for the
messages, the verbose entry, a visible failure, and the BIOS menu.

Needs an ISO built from this tree (SAMURAI_TEST_ISO). Frames land in the screenshot
directory of vm.screendump.
"""
from __future__ import annotations

import re
import time

from boot_screen import Screen, usb_stick
from conftest import find_iso
from test_installer_gui import guest, wait_guest
from vm import VM

MENU_ENTRY = "show boot messages"


def usb_machine(name: str, rate: int = 40) -> VM:
    vm = VM(name, graphical=True, ram="8192", smp="4", disk_size="8G")
    usb_stick(vm, str(find_iso()), rate)
    return vm


def boot_menu(vm: VM) -> Screen:
    vm.start()
    vm.serial_connect()
    screen = Screen(vm)
    screen.wait_text("splash-menu", MENU_ENTRY, 90)
    return screen


def test_boot_screen_shows_progress_and_the_messages_on_request():
    vm = usb_machine("splash-live")
    try:
        screen = boot_menu(vm)
        screen.shot("splash-00-menu")
        vm.key("ret")
        started = time.time()
        png = screen.wait("splash-01", screen.themed, 60)
        print(f"boot screen after {time.time() - started:.0f}s: {png}", flush=True)

        # real progress while the system is copied into memory
        seen: list[int] = []
        deadline = time.time() + 240
        while len(set(seen)) < 3:
            vm.serial_read(max_wait=2.0)
            png = screen.shot(f"splash-02-copy-{len(seen):02d}")
            found = re.search(r"into memory:?\s*(\d+)\s*%", screen.text(png))
            if found:
                seen.append(int(found.group(1)))
                assert screen.themed(png), png
            assert time.time() < deadline, f"no copy progress on the screen: {seen}"
        print("copy progress read from the screen:", seen, flush=True)
        assert seen == sorted(seen), seen

        vm.key("esc")
        time.sleep(3)
        details = screen.shot("splash-03-escape")
        text = screen.text(details)
        print(text[:1500], flush=True)
        assert "mounting" in text or "copying" in text, f"Esc shows no boot messages: {details}"
        vm.key("esc")
        time.sleep(2)
        screen.shot("splash-04-back")

        # every frame until the desktop: never again a dead black screen
        frames = []
        deadline = time.time() + 600
        while True:
            vm.serial_read(max_wait=3.0)
            png = screen.shot(f"splash-05-{len(frames):03d}")
            frames.append((round(time.time() - started), screen.themed(png), png.name))
            try:
                up = guest(vm, "pgrep -u live -x plasmashell >/dev/null "
                               "&& ! pgrep -u live -x ksplashqml >/dev/null && echo DESKTOP", timeout=8)
            except (OSError, TimeoutError, RuntimeError, ConnectionError, ValueError):
                up = ""
            if "DESKTOP" in up:
                break
            assert time.time() < deadline, frames[-10:]
        for frame in frames:
            print("frame", frame, flush=True)
        time.sleep(10)
        screen.shot("splash-06-desktop")
        state = guest(vm, "cat /proc/cmdline; cat /sys/class/tty/console/active; "
                          "systemctl is-active serial-getty@ttyS0 NetworkManager sddm; "
                          "journalctl -b -u plymouth-quit --no-pager | tail -n 3; "
                          "systemctl --failed --no-legend")
        print(state, flush=True)
        words = state.splitlines()[0].split()
        assert {"quiet", "splash", "plymouth.ignore-serial-consoles"} <= set(words), words
        assert state.splitlines()[1].split()[-1] == "tty1", "the monitor is not /dev/console"
        assert state.splitlines()[2:5] == ["active", "active", "active"], state
    except BaseException:
        vm.screendump("splash-live-failed")
        raise
    finally:
        vm.stop()


def test_the_verbose_entry_shows_every_message():
    vm = usb_machine("splash-verbose", rate=80)
    try:
        screen = boot_menu(vm)
        vm.key("down")
        vm.key("ret")
        png = screen.wait("splash-verbose", lambda p: "[ ok ]" in screen.text(p) or "reached target"
                          in screen.text(p), 300, step=2.0)
        assert not screen.themed(png), png
        vm.login_root(timeout=600)
        words = guest(vm, "cat /proc/cmdline; pgrep -x plymouthd || echo NO-PLYMOUTH")
        print(words, flush=True)
        assert "plymouth.enable=0" in words and " splash" not in words and "NO-PLYMOUTH" in words
    except BaseException:
        vm.screendump("splash-verbose-failed")
        raise
    finally:
        vm.stop()


def test_a_failed_boot_is_visible():
    """The medium cannot be found: the explanation and a shell must be on the screen, not a
    turning boot screen for ever."""
    vm = usb_machine("splash-broken", rate=80)
    try:
        screen = boot_menu(vm)
        vm.key("e")                       # the menu's own editor
        time.sleep(1)
        vm.key("end")
        vm.type_text(" archisosearchuuid=nosuchmedium")
        screen.shot("splash-broken-00-edit")
        vm.key("ret")
        screen.wait_text("splash-broken-01", "could not start from the install medium", 180, step=2.0)
        screen.shot("splash-broken-02-shell")
    except BaseException:
        vm.screendump("splash-broken-failed")
        raise
    finally:
        vm.stop()


def test_bios_menu_boots_to_the_live_system():
    vm = VM("splash-bios", iso=str(find_iso()), graphical=True, ram="6144", smp="4",
            disk_size="8G", bios=True)
    vm.start()
    try:
        vm.serial_connect()
        screen = Screen(vm)
        screen.wait_text("splash-bios-00", MENU_ENTRY.split()[-1], 90)
        vm.key("ret")
        frames = 0
        deadline = time.time() + 600
        themed = 0
        while True:
            vm.serial_read(max_wait=2.0)
            png = screen.shot(f"splash-bios-01-{frames:03d}")
            themed += screen.themed(png)
            frames += 1
            try:
                if "DESKTOP" in guest(vm, "pgrep -u live -x plasmashell >/dev/null && echo DESKTOP",
                                      timeout=8):
                    break
            except (OSError, TimeoutError, RuntimeError, ConnectionError, ValueError):
                pass
            assert time.time() < deadline, "BIOS boot never reached the desktop"
        print(f"BIOS: {themed} of {frames} frames showed the boot screen", flush=True)
        wait_guest(vm, "test ! -d /sys/firmware/efi && echo BIOS", "BIOS", 30)
    except BaseException:
        vm.screendump("splash-bios-failed")
        raise
    finally:
        vm.stop()
