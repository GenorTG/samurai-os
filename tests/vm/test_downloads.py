"""Downloads on real hardware conditions (online ISO): mirrors that answer 404/503/618 or
nothing, and a network cable pulled in the middle of the install.

1. database sync with good mirrors: fast, because a missing signature is not retried
   (the old curl command is timed beside it);
2. database sync behind four broken mirrors: bounded, and each is dropped quickly;
3. install #1: cable pulled during the base download and left out: clear FATAL, a retry
   offer, a clean live system;
4. install #2 (that retry): cable pulled and plugged back during the base download and again
   during the post-install download: both continue and the install completes.
"""
from __future__ import annotations

import base64
import re
import time

import pytest

from conftest import (INSTALL_TIMEOUT, find_iso, password_hash, with_test_autokey,
                      without_software)
from netfault import BrokenMirror
from vm import REPO, VM

NET_WAIT = 60
OLD_XFER = "XferCommand = /usr/bin/curl -L -f --retry 8 --retry-delay 2 --retry-all-errors -o %o %u"
ENV = f"SAMURAI_TEST_AUTOKEY=1 SAMURAI_SERIAL_CONSOLE=1 SAMURAI_FETCH_NET_WAIT={NET_WAIT}"
PROFILE = "/run/samurai-install/attended.toml"    # a failed run offers to repeat this one
CACHE = "/mnt/var/cache/pacman/pkg"


def profile() -> str:
    """A desktop big enough to still be downloading when the cable goes (XFCE, no extras)."""
    text = (REPO / "installer" / "profile-default.toml").read_text()
    text = re.sub(r"\[user\].*?(?=\n\[|\Z)",
                  '[user]\nname = "samurai"\nshell = "bash"\ngroups = ["wheel"]\n'
                  f'password_hash = "{password_hash()}"\n', text, flags=re.S)
    text = text.replace('desktop = "kde"', 'desktop = "xfce"')
    text = text.replace('kernels = ["linux-cachyos", "linux-zen"]', 'kernels = ["linux"]')
    return with_test_autokey(without_software(text))


def guest(vm: VM, command: str, timeout: float = 120.0) -> tuple[int, str]:
    vm.serial_read(max_wait=0.3)      # an undrained serial console blocks the guest
    agent = vm.qga(timeout=timeout)
    try:
        return agent.exec(command, timeout=timeout, check=False)
    finally:
        agent.close()


def put(vm: VM, path: str, text: str) -> None:
    data = base64.b64encode(text.encode()).decode()
    code, out = guest(vm, f"mkdir -p \"$(dirname {path})\" && echo {data} | base64 -d > {path}")
    assert code == 0, out


class Console:
    """The serial console as one growing text, so no message is lost between two waits."""

    def __init__(self, vm: VM):
        self.vm, self.text, self.mark = vm, "", 0

    def pump(self, seconds: float = 1.0) -> None:
        self.text += self.vm.serial_read(max_wait=seconds)

    def wait(self, wanted: str, timeout: float, fatal: bool = True) -> str:
        deadline = time.time() + timeout
        while True:
            fresh = self.text[self.mark:]
            at = fresh.find(wanted)
            if at >= 0:
                seen = fresh[:at + len(wanted)]
                self.mark += len(seen)
                return seen
            assert not (fatal and "FATAL:" in fresh), f"FATAL while waiting for {wanted!r}:\n{fresh[-3000:]}"
            assert time.time() < deadline, f"never saw {wanted!r}:\n{fresh[-3000:]}"
            self.pump()


def wait_files(vm: VM, console: Console, wanted: int, timeout: float) -> int:
    deadline = time.time() + timeout
    while True:
        _, out = guest(vm, f"ls {CACHE} 2>/dev/null | grep -c 'pkg.tar.zst$'")
        count = int(out.split()[0]) if out.split() else 0
        if count >= wanted:
            return count
        assert time.time() < deadline, f"only {count} packages downloaded"
        console.pump(2)


def online_again(vm: VM) -> None:
    vm.set_link(True)
    code, out = guest(vm, "for i in $(seq 60); do /usr/lib/samurai-installer/samurai-fetch --online "
                          "&& exit 0; sleep 2; done; exit 1", timeout=180)
    assert code == 0, out


def sync_seconds(vm: VM, env: str = "", timeout: float = 600.0) -> tuple[float, str]:
    code, out = guest(vm, "rm -rf /tmp/syncdb; mkdir -p /tmp/syncdb; s=$(date +%s.%N); "
                          f"{env} pacman -Syy --dbpath /tmp/syncdb --noconfirm 2>&1; rc=$?; "
                          'echo "RC=$rc SECONDS=$(echo "$(date +%s.%N) - $s" | bc)"', timeout=timeout)
    found = re.search(r"RC=(\d+) SECONDS=([\d.]+)", out)
    assert found and found.group(1) == "0", out
    return float(found.group(2)), out


def test_downloads_survive_bad_mirrors_and_a_pulled_cable():
    iso = find_iso()
    if "online" not in iso.name:
        pytest.skip("needs the online ISO")
    gone, busy, flaky, silent = (BrokenMirror(404), BrokenMirror(503), BrokenMirror(618),
                                 BrokenMirror("stall"))
    vm = VM("downloads", iso=str(iso), disk_size="40G", ram="6144", smp="4")
    vm.start()
    try:
        vm.serial_connect()
        vm.login_root(timeout=300)
        vm.ensure_qga().close()
        online_again(vm)
        code, out = guest(vm, "grep ^XferCommand /etc/pacman.conf; grep -c ^Server /etc/pacman.d/mirrorlist")
        print(out)
        assert "samurai-fetch %o %u" in out and int(out.split()[-1]) <= 8, out

        # 1. good mirrors, old command against new
        new, out = sync_seconds(vm)
        guest(vm, f"sed 's|^XferCommand.*|{OLD_XFER}|' /etc/pacman.conf > /tmp/old.conf")
        code, timed = guest(vm, "rm -rf /tmp/syncdb; mkdir -p /tmp/syncdb; s=$(date +%s); "
                                "pacman -Syy --config /tmp/old.conf --dbpath /tmp/syncdb --noconfirm "
                                ">/dev/null 2>&1; echo $?:$(( $(date +%s) - s ))", timeout=900)
        status, old = (int(v) for v in timed.split()[-1].split(":"))
        print(f"database sync, good mirrors: old command {old} s, samurai-fetch {new:.1f} s")
        assert status == 0 and new < 30 and old > new + 30, (old, new)

        # 2. four broken mirrors in front of the good ones
        _, good = guest(vm, "cat /etc/pacman.d/mirrorlist")
        broken = [gone, busy, flaky, silent]
        put(vm, "/etc/pacman.d/mirrorlist", "\n".join(m.server_line for m in broken) + "\n" + good)
        seconds, out = sync_seconds(vm, env="SAMURAI_FETCH_STALL_TIME=10")
        print(out)
        print(f"database sync behind 404/503/618/silent mirrors: {seconds:.1f} s")
        print({m.mode: dict(m.hits) for m in broken})
        assert seconds < 300, seconds
        assert max(gone.hits.values()) == 1, "a 404 was retried"
        assert gone.hits and busy.hits["/core/os/x86_64/core.db"] == 5, busy.hits
        assert flaky.hits["/core/os/x86_64/core.db"] == 5, flaky.hits
        assert silent.hits["/core/os/x86_64/core.db"] == 3, silent.hits
        assert "HTTP 618" in out and "timed out" in out and "%" not in out
        # the install keeps the three quick offenders: it must get past them
        put(vm, "/etc/pacman.d/mirrorlist",
            "\n".join(m.server_line for m in (gone, busy, flaky)) + "\n" + good)

        # 3. cable pulled during the base download and left out
        put(vm, PROFILE, profile())
        console = Console(vm)
        vm.send("\n")
        time.sleep(1)
        console.pump()
        console.mark = len(console.text)
        vm.send(f"{ENV} samurai-install --profile {PROFILE}\n")
        console.wait("Proceed? [yes/no]", 120)
        vm.send("yes\n")
        console.wait("installing base system", 180)
        wait_files(vm, console, 8, 900)
        cut = time.time()
        vm.set_link(False)
        print("cable out (install 1)")
        console.wait("samurai-fetch: waiting for network", 120, fatal=False)
        print(f"  'waiting for network' after {time.time() - cut:.0f} s")
        console.wait("samurai-fetch: giving up: no network", NET_WAIT + 60, fatal=False)
        console.wait("FATAL: the network connection was lost", 120, fatal=False)
        print(f"  clear FATAL after {time.time() - cut:.0f} s")
        console.wait("To try again later with the same answers", 60, fatal=False)
        console.wait("Try again now? [y/N]", 30, fatal=False)
        assert time.time() - cut < NET_WAIT + 180
        code, out = guest(vm, "findmnt -R /mnt; ls /dev/mapper; pgrep -x pacman; true")
        assert "/mnt" not in out and "samurai-root" not in out and not re.search(r"(?m)^\d+$", out), out

        # 4. plug it back, take the offer, then pull and replug twice
        online_again(vm)
        console.mark = len(console.text)
        vm.send("y\n")
        console.wait("Proceed? [yes/no]", 120)
        vm.send("yes\n")
        console.wait("installing base system", 180)
        wait_files(vm, console, 8, 900)
        vm.set_link(False)
        print("cable out (base download)")
        console.wait("samurai-fetch: waiting for network", 120)
        vm.screendump("downloads-waiting")
        online_again(vm)
        console.wait("samurai-fetch: network is back", 90)
        print("  continued")

        console.wait("packages: downloading", INSTALL_TIMEOUT)
        before = wait_files(vm, console, 1, 60)
        wait_files(vm, console, before + 5, 600)
        vm.set_link(False)
        print("cable out (post-install download)")
        console.wait("samurai-fetch: waiting for network", 180)
        online_again(vm)
        console.wait("samurai-fetch: network is back", 90)
        console.wait("packages: installing", INSTALL_TIMEOUT)
        print("  continued")
        console.wait("Install complete. Reboot", INSTALL_TIMEOUT)
        _, log = guest(vm, "grep -E 'samurai-fetch|FATAL|WARNING|DONE' /var/log/samurai/install.log")
        print(log[-6000:])
        assert log.rstrip().endswith("DONE"), log[-2000:]
    finally:
        vm.stop()
        for mirror in (gone, busy, flaky, silent):
            mirror.close()
