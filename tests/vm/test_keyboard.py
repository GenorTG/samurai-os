"""Installer keyboard layouts beyond `us` at the real disk-unlock prompt (spec 08).

The passphrase is handed to samurai-install as the UTF-8 text a desktop session would deliver;
after the reboot it is typed as physical keys (QEMU qcodes name US positions) at the initramfs
prompt on the screen. A first attempt types what those characters would be on a US keyboard
(for `pl`: the same letters without AltGr) and must be refused.

  SAMURAI_TEST_ISO=/abs/online.iso pytest -q -s test_keyboard.py
"""
from __future__ import annotations

import base64
import pathlib
import time

import pytest

from conftest import find_iso
from lean_install import Checks, first_boot, install_live, lean_profile, wait_agent
from toolbox_gui import Desktop
from vm import VM

ALTGR = "alt_r"

# layout -> (passphrase, its keys on that layout, a wrong attempt as US-position keys)
LAYOUTS = {
    "pl": ("Zażółć-gęśŁĄ7ń",
           ["shift z", "a", f"{ALTGR} z", f"{ALTGR} o", f"{ALTGR} l", f"{ALTGR} c", "minus", "g",
            f"{ALTGR} e", f"{ALTGR} s", f"shift {ALTGR} l", f"shift {ALTGR} a", "7", f"{ALTGR} n"],
           "shift z,a,z,o,l,c,minus,g,e,s,shift l,shift a,7,n"),
    "de-latin1": ("Zy-über@Straße7",
                  ["shift y", "z", "slash", "bracket_left", "b", "e", "r", f"{ALTGR} q", "shift s",
                   "t", "r", "a", "minus", "e", "7"],
                  "shift z,y,minus,u,b,e,r,shift 2,shift s,t,r,a,s,e,7"),
    "fr-latin1": ("Azerty-é&M25",
                  ["shift q", "w", "e", "r", "t", "y", "6", "2", "1", "shift semicolon", "shift 2",
                   "shift 5"],
                  "shift a,z,e,r,t,y,minus,e,shift 7,shift m,2,5"),
}


def press(vm: VM, keys: list[str]) -> None:
    for combo in keys:
        vm.key(*combo.split())
    vm.key("ret")


def screen_says(vm: VM, word: str, shot: str) -> bool:
    png = vm.screendump(shot)
    return any(Desktop.match(Desktop.lines(pathlib.Path(png), mode), word) for mode in ("", ",negate"))


def wait_prompt(vm: VM, name: str, timeout: float = 180) -> None:
    deadline = time.time() + timeout
    while time.time() < deadline:
        vm.serial_read(max_wait=0.5)
        if screen_says(vm, "passphrase", name):
            return
        time.sleep(3)
    raise TimeoutError("no passphrase prompt on the screen")


@pytest.mark.parametrize("layout", list(LAYOUTS))
def test_layout_at_the_unlock_prompt(mirror, layout):
    passphrase, keys, wrong = LAYOUTS[layout]
    check = Checks(layout)
    lean_profile(mirror, f"profile-kb-{layout}.toml", keyboard=f'"{layout}"',
                 auto_unlock_keyfile="false", kernels='["linux"]')
    vm = VM(f"kb-{layout}", iso=str(find_iso()), disk_size="24G")
    try:
        secret = base64.b64encode(f"{passphrase}\n{passphrase}\n".encode()).decode()
        # no serial console: the prompt and the typing are on the screen, as on a real machine
        install_live(vm, f"profile-kb-{layout}.toml", "SAMURAI_SERIAL_CONSOLE=0",
                     feed=f"echo {secret} | base64 -d")
        first_boot(vm)
        wait_prompt(vm, f"kb-{layout}-1-prompt")
        time.sleep(3)
        press(vm, wrong.split(","))
        time.sleep(15)      # argon2id, then the prompt again
        check(screen_says(vm, "passphrase", f"kb-{layout}-2-refused"),
              "US-position typing is refused (prompt still there)")
        press(vm, keys)
        ga = wait_agent(vm, 300)
        check(True, f"disk unlocked by typing {passphrase!r} on the {layout} layout")
        _, out = ga.exec("cat /etc/vconsole.conf; findmnt -no SOURCE /; "
                         "journalctl -b -o cat | grep -ci 'incorrect\\|No key available\\|try again'; "
                         "systemctl --failed --no-legend", check=False)
        check(f"KEYMAP={layout}" in out and "/dev/mapper/" in out,
              "installed system uses the layout and runs from the unlocked disk", out)
        time.sleep(8)
        vm.screendump(f"kb-{layout}-3-booted")
        ga.close()
    except BaseException:
        vm.screendump(f"kb-{layout}-failure")
        raise
    finally:
        vm.stop()
    check.done()
