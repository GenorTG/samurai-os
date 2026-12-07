"""The installed system's boot screen on an encrypted KDE install with a German keyboard:
the passphrase typed at the Plymouth prompt (US keys must fail, the German layout must
unlock), Esc, the serial console used by headless installs and tests, and signed unified
kernel images under Secure Boot.

  SAMURAI_TEST_ISO=<online iso built from this tree>
  SAMURAI_TEST_SPLASH_PKGS=<dir>  samurai-branding built by ci/build-pkgs.sh (it is served
                                  to the installer as an extra repository: not published)
  SAMURAI_TEST_SPLASH_DISK=<qcow2>  optional: reuse an installed disk from an earlier run
  SAMURAI_TEST_HEAD_SCRIPTS=1     optional: run this tree's install scripts on an ISO built
                                  before they last changed
"""
from __future__ import annotations

import base64
import os
import pathlib
import re
import shutil
import subprocess
import time

import pytest

from boot_screen import Screen
from conftest import INSTALL_TIMEOUT, MIRROR_URL, REPO, find_iso, password_hash, without_software
from test_installer_gui import guest
from test_keyboard import LAYOUTS, press
from vm import VM, WORK

# physical keys are typed: on a German layout the y and z keys are swapped
PASSPHRASE = "yazzberry2026zy"
GERMAN_KEYS = str.maketrans("yz", "zy")
USER = "samurai"
PROMPT = "passphrase"
SB_VAR = "/sys/firmware/efi/efivars/SecureBoot-8be4df61-93ca-11d2-aa0d-00e098032b8c"
QGA_ERRORS = (OSError, TimeoutError, RuntimeError, ConnectionError, ValueError)


def step(text: str) -> None:
    print(f"\n=== {time.strftime('%H:%M:%S')} {text}", flush=True)


def packages() -> pathlib.Path:
    directory = os.environ.get("SAMURAI_TEST_SPLASH_PKGS")
    if not directory:
        pytest.skip("SAMURAI_TEST_SPLASH_PKGS not set")
    found = sorted(pathlib.Path(directory).glob("samurai-branding-*.pkg.tar.zst"))
    assert len(found) == 1, f"exactly one samurai-branding package expected in {directory}"
    return found[0]


def serve_repository(mirror) -> None:
    repo = mirror.dir / "localrepo"
    shutil.rmtree(repo, ignore_errors=True)
    repo.mkdir(parents=True)
    package = packages()
    shutil.copy(package, repo / package.name)
    subprocess.run(
        ["docker", "run", "--rm", "--user", f"{os.getuid()}:{os.getgid()}", "-v", f"{repo}:/r",
         "-w", "/r", "archlinux:base-devel", "repo-add", "samurai-local.db.tar.gz", package.name],
        check=True, capture_output=True)


def write_profile(mirror) -> None:
    text = (REPO / "installer" / "profile-default.toml").read_text()
    user = (f'[user]\nname = "{USER}"\nshell = "bash"\ngroups = ["wheel"]\n'
            f'password_hash = "{password_hash()}"\n')
    text = re.sub(r"\[user\].*?(?=\n\[|\Z)", user, text, flags=re.S)
    text = without_software(text).replace('keyboard = "us"', 'keyboard = "de-latin1"')
    text = text.replace('kernels = ["linux-cachyos", "linux-zen"]', 'kernels = ["linux"]')
    text = re.sub(r"\[packages\]\n", "[packages]\nbrowsers = []\n", text)
    assert 'keyboard = "de-latin1"' in text and 'kernels = ["linux"]' in text and "splash = true" in text
    (mirror.dir / "profile-splash.toml").write_text(text)


def install(mirror, disk: pathlib.Path) -> None:
    serve_repository(mirror)
    write_profile(mirror)
    disk.unlink(missing_ok=True)
    subprocess.run(["qemu-img", "create", "-f", "qcow2", str(disk), "40G"], check=True)
    vm = VM("bootinst-install", iso=str(find_iso()), disk=str(disk), ram="8192", smp="6")
    vm.start()
    ok = False
    try:
        vm.serial_connect()
        vm.login_root(timeout=300)
        vm.ensure_qga().close()
        if os.environ.get("SAMURAI_TEST_HEAD_SCRIPTS"):
            for name in ("samurai-install", "samurai-postinstall"):
                shutil.copy(REPO / "installer" / name, mirror.dir / name)
                out = guest(vm, f"curl -fsSL {MIRROR_URL}/{name} -o /usr/local/bin/{name} && echo COPIED")
                assert "COPIED" in out, out
        extra = (f"[samurai-local]\\nSigLevel = Never\\nServer = {MIRROR_URL}/localrepo\\n\\n[core]")
        guest(vm, "for f in /etc/pacman.conf /usr/share/samurai/pacman.conf.target; do "
                  f"sed -i '0,/^\\[core\\]/s##{extra}#' $f; grep -q samurai-local $f || exit 1; done")
        out = guest(vm, f"curl -fsSL {MIRROR_URL}/profile-splash.toml -o /tmp/p.toml && "
                        f"printf '%s\\n%s\\n' {PASSPHRASE} {PASSPHRASE} | "
                        "samurai-install --profile /tmp/p.toml --disk /dev/vda --yes >/dev/null 2>&1; "
                        "rc=$?; echo INSTALL-RC=$rc; [ $rc -eq 0 ] || tail -n 80 /var/log/samurai/install.log; "
                        "grep -E 'boot splash|kernel cmdline|keyboard' /var/log/samurai/install.log; sync",
                    timeout=INSTALL_TIMEOUT)
        print(out[-5000:], flush=True)
        ok = "INSTALL-RC=0" in out
    finally:
        vm.stop()
        if not ok:
            disk.unlink(missing_ok=True)
    assert ok, "install failed"


def agent_answers(vm: VM, seconds: float) -> bool:
    deadline = time.time() + seconds
    while time.time() < deadline:
        vm.serial_read(max_wait=1.0)
        try:
            guest(vm, "true", timeout=6)
            return True
        except QGA_ERRORS:
            time.sleep(2)
    return False


def wait_prompt(screen: Screen, name: str):
    png = screen.wait_text(name, PROMPT, 240, step=2)
    assert screen.themed(png), f"the prompt is not on the Samurai boot screen: {png}"
    time.sleep(1)
    return png


def type_passphrase(vm: VM, text: str) -> None:
    vm.type_text(text)
    vm.key("ret")


def restart(vm: VM, screen: Screen) -> None:
    """A restart asked for inside the guest (graphical VMs pause on it)."""
    # resume_after_restart() changes QEMU's reboot action to reset so its own
    # QMP reset can resume the VM. Restore pause-on-guest-reboot behavior before
    # every later guest reboot, or wait_guest_restart() cannot see `shutdown`.
    reply = vm.qmp_command("set-action", reboot="shutdown", shutdown="pause")
    if "error" in reply:
        raise RuntimeError(f"set-action failed: {reply['error']}")
    guest(vm, "sync; systemd-run --on-active=2 systemctl reboot >/dev/null 2>&1; true")
    try:
        vm.wait_guest_restart(timeout=240)
    except TimeoutError:
        png = screen.shot("bootinst-restart-timeout")
        print(f"QMP status: {vm.qmp_command('query-status')}", flush=True)
        print(f"Screen at restart timeout: {screen.text(png)[:2000]}", flush=True)
        try:
            out = guest(vm, "systemctl --failed --no-legend; journalctl -xb --no-pager -o cat | tail -n 100",
                        timeout=20)
            print(f"Guest boot diagnostics:\n{out[-10000:]}", flush=True)
        except Exception as error:
            print(f"Guest boot diagnostics unavailable: {error}", flush=True)
        raise
    vm.resume_after_restart()


def installed_checks(vm: VM) -> str:
    out = guest(vm, "cat /proc/cmdline; cat /etc/vconsole.conf; grep ^HOOKS= /etc/mkinitcpio.conf.d/10-samurai.conf; "
                    "pacman -Q plymouth samurai-branding; plymouth-set-default-theme; "
                    "cat /boot/limine/limine.conf 2>/dev/null; systemctl --failed --no-legend; echo END",
                timeout=180)
    print(out, flush=True)
    return out


def test_installed_boot_screen(mirror):
    packages()
    given = os.environ.get("SAMURAI_TEST_SPLASH_DISK")
    disk = pathlib.Path(given) if given else WORK / "bootinst.qcow2"
    if not (given and disk.is_file()):
        step("install KDE, encrypted, German keyboard, from the online ISO")
        install(mirror, disk)

    step("first boot: graphical passphrase prompt; US keys must fail, German keys unlock")
    vm = VM("bootinst", disk=str(disk), graphical=True, ram="6144", smp="4")
    vm.start()
    try:
        vm.serial_connect()
        screen = Screen(vm)
        screen.wait("bootinst-00", screen.themed, 120, step=1)
        wait_prompt(screen, "bootinst-01")
        screen.shot("bootinst-01-prompt")
        type_passphrase(vm, PASSPHRASE)                 # the keys a US layout would need
        time.sleep(12)
        screen.shot("bootinst-02-wrong-layout")
        assert not agent_answers(vm, 10), "US key positions unlocked a German-layout passphrase"
        wait_prompt(screen, "bootinst-03")
        type_passphrase(vm, PASSPHRASE.translate(GERMAN_KEYS))
        time.sleep(3)
        screen.shot("bootinst-04-unlocked")
        assert agent_answers(vm, 240), "the German layout did not unlock the disk"
        out = installed_checks(vm)
        cmdline = out.splitlines()[0].split()
        assert {"quiet", "splash", "loglevel=3"} <= set(cmdline), cmdline
        # the root by its mapper name: root=UUID= of the inner fs timed out after 90 s
        # while the prompt waited (laptop, 2026-12-06: emergency mode)
        assert any(w.startswith("root=/dev/mapper/luks-") for w in cmdline), cmdline
        assert not any(w.startswith("console=") for w in cmdline), cmdline
        assert "XKBLAYOUT=de" in out and "sd-vconsole plymouth sd-encrypt" in out
        assert "samurai-branding" in out and "\nsamurai\n" in out
        entries = re.findall(r"(?s)(?m)^/(Samurai OS \(.*?\))\n.*?cmdline: ([^\n]*)", out)
        assert entries and all(("splash" in c.split()) == ("fallback" not in t) for t, c in entries), entries
        image = guest(vm, "lsinitcpio /boot/initramfs-linux.img | grep -E 'themes/samurai/|etc/vconsole.conf|X11/xkb/symbols/de$'")
        assert "samurai.plymouth" in image and "vconsole.conf" in image and "symbols/de" in image, image
        screen.wait("bootinst-05", lambda p: not screen.themed(p), 60)
        time.sleep(15)
        screen.shot("bootinst-05-sddm")

        step("a passphrase typed after 100 s still boots (no 90 s device timeout, no emergency mode)")
        restart(vm, screen)
        wait_prompt(screen, "bootinst-late")
        time.sleep(100)
        type_passphrase(vm, PASSPHRASE.translate(GERMAN_KEYS))
        assert agent_answers(vm, 240), "a late passphrase did not boot (emergency mode?)"
        late = guest(vm, "journalctl -b -o cat | grep -v guest-exec | grep -E 'Timed out waiting for device|Reached target Emergency' || true")
        # qemu-ga journals each command it runs: without grep -v the pattern matches itself
        assert not late.strip(), late

        step("Esc at the prompt shows the boot messages; typing still works there")
        restart(vm, screen)
        wait_prompt(screen, "bootinst-06")
        vm.key("esc")
        time.sleep(3)
        details = screen.shot("bootinst-07-escape")
        text = screen.text(details)
        print(text[:1500], flush=True)
        # the text console replaced the splash: the prompt in text, maybe status lines above it
        # (they are timing-dependent with quiet: 2026-12-07 a clean boot printed none)
        assert re.search(r"enter passphrase for disk|\bok\b|starting|started|reached target", text), details
        assert not screen.themed(details), details
        type_passphrase(vm, PASSPHRASE.translate(GERMAN_KEYS))
        assert agent_answers(vm, 240), "no unlock from the messages view"

        step("Polish layout: AltGr letters and shifted non-ASCII at the same prompt")
        secret, keys, _ = LAYOUTS["pl"]
        encoded = base64.b64encode(secret.encode()).decode()
        out = guest(vm, f"umask 077; echo {encoded} | base64 -d >/root/pl.key && "
                        f"printf %s {PASSPHRASE} | cryptsetup luksAddKey --key-file - /dev/vda2 /root/pl.key && "
                        "cp /etc/vconsole.conf /root/vconsole.de && "
                        "printf 'KEYMAP=pl\\nXKBLAYOUT=pl\\n' >/etc/vconsole.conf && "
                        "mkinitcpio -P >/dev/null 2>&1; echo RC=$?", timeout=600)
        assert "RC=0" in out, out
        restart(vm, screen)
        wait_prompt(screen, "bootinst-08-pl")
        press(vm, keys)
        assert agent_answers(vm, 240), f"typing {secret!r} on the Polish layout did not unlock"
        out = guest(vm, "cryptsetup luksRemoveKey /dev/vda2 /root/pl.key && rm /root/pl.key && "
                        "cp /root/vconsole.de /etc/vconsole.conf && mkinitcpio -P >/dev/null 2>&1; "
                        "echo RC=$?", timeout=600)
        assert "RC=0" in out, out

        step("serial console on the command line: the prompt is answered over serial")
        guest(vm, "cp /boot/limine/limine.conf /root/limine.graphical && "
                  "sed -i 's/^\\(    cmdline: .*\\)$/\\1 console=tty1 console=ttyS0,115200/' /boot/limine/limine.conf")
        vm.serial_read(max_wait=1.0)
        restart(vm, screen)
        seen = vm.wait_for(PROMPT, timeout=240)
        print(seen[-800:], flush=True)
        time.sleep(1)
        vm.send(PASSPHRASE + "\n")                      # serial sends characters, not keys
        vm.wait_for("login:", timeout=240)
        assert "console=ttyS0,115200" in guest(vm, "cat /proc/cmdline")
        guest(vm, "cp /root/limine.graphical /boot/limine/limine.conf; sync")
    except BaseException:
        vm.screendump("bootinst-failed")
        raise
    finally:
        vm.stop()

    step("Secure Boot: signed unified kernel images keep the boot screen and the prompt")
    firmware = WORK / "bootinst-fw.fd"
    firmware.unlink(missing_ok=True)
    vm = VM("bootinst-sb", disk=str(disk), graphical=True, ram="6144", smp="4",
            secure_vars=str(firmware))
    vm.start()
    try:
        vm.serial_connect()
        screen = Screen(vm)
        wait_prompt(screen, "bootinst-10")
        type_passphrase(vm, PASSPHRASE.translate(GERMAN_KEYS))
        assert agent_answers(vm, 240)
        out = guest(vm, "samurai security secureboot setup --yes 2>&1; echo RC=$?", timeout=900)
        print(out[-3000:], flush=True)
        assert "RC=0" in out, out
        restart(vm, screen)
        wait_prompt(screen, "bootinst-11")
        screen.shot("bootinst-11-secureboot-prompt")
        type_passphrase(vm, PASSPHRASE.translate(GERMAN_KEYS))
        assert agent_answers(vm, 240), "no unlock under Secure Boot"
        state = guest(vm, f"od -An -tu1 -j4 {SB_VAR}; cat /proc/cmdline; "
                          "samurai security secureboot verify 2>&1; echo RC=$?; ls /boot/EFI/Linux", timeout=180)
        print(state, flush=True)
        assert state.split()[0] == "1", "Secure Boot is not enforced"
        assert " splash" in state and "RC=0" in state and "samurai-linux.efi" in state, state
        # systemd-stub adds serial console= to an image without one; Plymouth would drop the splash
        assert "plymouth.ignore-serial-consoles" in state, state
    except BaseException:
        vm.screendump("bootinst-sb-failed")
        raise
    finally:
        vm.stop()
