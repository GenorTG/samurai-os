"""Downloads under real hardware conditions (online ISO): mirrors that answer 404/503/618 or
nothing, and a network cable pulled in the middle of the install.

1. database sync with good mirrors: fast, because a missing signature is not retried
   (the old curl command is timed beside it);
2. database sync behind four broken mirrors: bounded, and each is dropped quickly;
3. terminal install: cable left out during the base download: the install pauses with a
   question; "abort" ends in a clear FATAL, a clean live system and an offer to retry;
4. that retry: pause again, cable back, Enter: pacstrap continues without
   re-partitioning and keeps what it had downloaded (then stopped, to free the disk);
5. graphical install through the real root helper (what the wizard runs): pause during
   the base download, "retry" resumes it; during the post-install download (throttled)
   the cable is pulled and plugged back (continues by itself), then left out until the
   pause, "retry" continues; the install completes;
6. the installed system boots.

SAMURAI_TEST_DOWNLOAD_PROFILE=<file> installs that profile instead of the default one (its
disk and encryption settings are replaced by the VM's).
"""
from __future__ import annotations

import base64
import json
import os
import pathlib
import re
import time

import pytest

from conftest import (INSTALL_TIMEOUT, find_iso, password_hash, with_test_autokey,
                      )
from netfault import BrokenMirror
from vm import REPO, VM

NET_WAIT = 60
OLD_XFER = "XferCommand = /usr/bin/curl -L -f --retry 8 --retry-delay 2 --retry-all-errors -o %o %u"
ENV = f"SAMURAI_TEST_AUTOKEY=1 SAMURAI_SERIAL_CONSOLE=1 SAMURAI_FETCH_NET_WAIT={NET_WAIT}"
PROFILE = "/run/samurai-install/attended.toml"    # a failed run offers to repeat this one
HELPER = "/usr/lib/samurai-installer/samurai-installer-helper"
# the helper runs the engine with a fixed environment: a test copy adds the VM switches
HELPER_PATCH = ('s|"SAMURAI_INSTALL_ASK": "1"|&, "SAMURAI_TEST_AUTOKEY": "1", '
                f'"SAMURAI_SERIAL_CONSOLE": "1", "SAMURAI_FETCH_NET_WAIT": "{NET_WAIT}"|')
PASSPHRASE = "vm-downloads-passphrase"
CACHE = "/mnt/var/cache/pacman/pkg"


def profile() -> str:
    """The release default (KDE, gaming set, development tools) unless a file is named."""
    named = os.environ.get("SAMURAI_TEST_DOWNLOAD_PROFILE", "")
    source = pathlib.Path(named) if named else REPO / "installer" / "profile-default.toml"
    text = source.read_text()
    user = re.search(r'(?ms)^\[user\].*?(?=^\[|\Z)', text)
    assert user, "profile without a [user] table"
    table = re.sub(r"(?m)^password_hash = .*\n", "", user.group(0).rstrip("\n") + "\n")
    text = text.replace(user.group(0), f'{table}password_hash = "{password_hash()}"\n\n')
    text = re.sub(r'(?m)^device = .*$', 'device = "/dev/vda"', text)
    if not re.search(r"(?m)^auto_unlock_keyfile\s*=", text):
        text = text.replace("[disk]\n", "[disk]\nauto_unlock_keyfile = false\n")
    return with_test_autokey(text)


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
    """A growing text (here the serial console), so no message is lost between two waits."""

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


MIB = 1024 * 1024


def cached(vm: VM) -> int:
    # finished files only; a running pacman holds them in a download-* directory
    _, out = guest(vm, f"find {CACHE} -name '*.pkg.tar.zst' 2>/dev/null | wc -l")
    return int(out.split()[0]) if out.split() else 0


def wait_files(vm: VM, console: Console, wanted: int, timeout: float) -> int:
    deadline = time.time() + timeout
    while (count := cached(vm)) < wanted:
        if time.time() >= deadline:
            _, state = guest(vm, "date -u; pgrep -af 'pacman|samurai-fetch'; tail -n 40 /var/log/samurai/install.log; "
                                 f"du -sh {CACHE}; ls -la {CACHE}/download-* | tail -n 30; tc -s filter show dev "
                                 "$(ip -o -4 route show default | awk '{print $5; exit}') ingress; ip -4 route")
            raise AssertionError(f"only {count} packages downloaded, wanted {wanted}\n{state}")
        console.pump(2)
    return count


def cache_bytes(vm: VM) -> int:
    _, out = guest(vm, f"du -sb {CACHE} 2>/dev/null | cut -f1")
    return int(out.split()[0]) if out.split() else 0


def wait_growth(vm: VM, console: Console, wanted: int, timeout: float) -> None:
    """pacman fetches the largest packages first, so on a slow link the file count barely
    moves for a long time: progress in this phase is measured in bytes."""
    start, deadline = cache_bytes(vm), time.time() + timeout
    while (grown := cache_bytes(vm) - start) < wanted:
        assert time.time() < deadline, f"the cache grew by only {grown} bytes in {timeout:.0f} s"
        console.pump(2)


def partitionings(vm: VM) -> int:
    _, out = guest(vm, "grep -c ' partitioning /dev/vda' /var/log/samurai/install.log")
    return int(out.split()[0])


# live-medium files this branch changes: copied over an older ISO to rehearse a test run
OVERLAY = ("etc/pacman.conf", "etc/pacman.d/mirrorlist",
           "usr/lib/samurai-installer/samurai-fetch", "usr/local/bin/samurai-install",
           "usr/local/bin/samurai-postinstall")


def overlay(vm: VM) -> None:
    for name in OVERLAY:
        put(vm, f"/{name}", (REPO / "iso" / "airootfs" / name).read_text())
    code, out = guest(vm, "chmod 755 /usr/lib/samurai-installer/samurai-fetch "
                          "/usr/local/bin/samurai-install /usr/local/bin/samurai-postinstall")
    assert code == 0, out
    print("OVERLAY: live files replaced from this checkout (not an ISO verification)")


class HelperOutput(Console):
    """What the graphical installer would receive from its root helper."""

    def __init__(self, vm: VM, path: str):
        super().__init__(vm)
        self.path, self.offset = path, 0

    def pump(self, seconds: float = 1.0) -> None:
        time.sleep(seconds)
        _, out = guest(self.vm, f"tail -c +{self.offset + 1} {self.path} 2>/dev/null | head -c 200000 "
                                "| base64 -w0")
        data = base64.b64decode(out.strip() or "")
        self.offset += len(data)
        self.text += data.decode("utf-8", "replace")


def start_helper(vm: VM, text: str) -> HelperOutput:
    """Run the root helper as the wizard does: one request line, the channel left open."""
    request = json.dumps({"profile": text, "passphrase": PASSPHRASE})
    put(vm, "/root/helper.cmds", request + "\n")
    code, out = guest(vm, f"cp {HELPER} /root/helper-vm && sed -i '{HELPER_PATCH}' /root/helper-vm "
                          "&& grep -c SAMURAI_TEST_AUTOKEY /root/helper-vm && : > /root/helper.out && "
                          "systemd-run --unit=vm-helper /bin/sh -c 'tail -n +1 -f /root/helper.cmds "
                          "| /root/helper-vm > /root/helper.out 2>&1'")
    assert code == 0, out
    return HelperOutput(vm, "/root/helper.out")


def answer(vm: VM, word: str) -> None:
    """A click on Retry download / Stop the installation."""
    guest(vm, f"echo {word} >> /root/helper.cmds")


def throttle(vm: VM, rate: str) -> None:
    """Police the guest's incoming traffic, so a cable pull lands in the middle of the
    download instead of after it (it survives the link going down and up)."""
    code, out = guest(vm, "dev=$(ip -o -4 route show default | awk '{print $5; exit}'); "
                          "tc qdisc add dev $dev handle ffff: ingress && tc filter add dev $dev "
                          f"parent ffff: protocol all u32 match u32 0 0 police rate {rate} "
                          "burst 2m drop && echo THROTTLED $dev")
    assert code == 0 and "THROTTLED" in out, out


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


def sync_stages(vm: VM, gone: BrokenMirror, busy: BrokenMirror, flaky: BrokenMirror,
                silent: BrokenMirror) -> None:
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
    assert seconds < 420, seconds
    assert max(gone.hits.values()) == 1, "a 404 was retried"
    assert gone.hits and busy.hits["/core/os/x86_64/core.db"] == 5, busy.hits
    assert flaky.hits["/core/os/x86_64/core.db"] == 5, flaky.hits
    assert silent.hits["/core/os/x86_64/core.db"] == 3, silent.hits
    assert "HTTP 618" in out and "timed out" in out and "%" not in out
    # the install keeps the three quick offenders: it must get past them
    put(vm, "/etc/pacman.d/mirrorlist",
        "\n".join(m.server_line for m in (gone, busy, flaky)) + "\n" + good)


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
        if os.environ.get("SAMURAI_TEST_OVERLAY") == "1":
            overlay(vm)
        online_again(vm)
        code, out = guest(vm, "grep ^XferCommand /etc/pacman.conf; grep -c ^Server /etc/pacman.d/mirrorlist")
        print(out)
        assert "samurai-fetch %o %u" in out and int(out.split()[-1]) <= 8, out

        # rehearsals may skip the two timing stages (a verification run never does)
        if os.environ.get("SAMURAI_TEST_SKIP_SYNC") != "1":
            sync_stages(vm, gone, busy, flaky, silent)

        # 3. base download, cable left out, then "abort" at the pause
        put(vm, PROFILE, profile())
        console = Console(vm)
        vm.send("\n")
        time.sleep(1)
        console.pump()
        console.mark = len(console.text)
        vm.send(f"{ENV} samurai-install --profile {PROFILE}\n")
        console.wait("Proceed? [yes/no]", 120)
        vm.send("yes\n")
        console.wait("installing base system", 300)
        wait_files(vm, console, 8, 900)
        cut = time.time()
        vm.set_link(False)
        print("cable out (base download, install 1)")
        console.wait("samurai-fetch: waiting for network", 150, fatal=False)
        print(f"  'waiting for network' after {time.time() - cut:.0f} s")
        console.wait("samurai-fetch: giving up: no network", NET_WAIT + 90, fatal=False)
        seen = console.wait("samurai-fetch: paused:", 180, fatal=False)
        # the question is written to the terminal, the notice to a pipe: either may come first
        if "press Enter to retry" not in seen:
            console.wait("press Enter to retry", 30, fatal=False)
        print(f"  paused with a question after {time.time() - cut:.0f} s")
        time.sleep(1)
        vm.send("abort\n")
        console.wait("FATAL: the network connection was lost", 60, fatal=False)
        console.wait("To try again later with the same answers", 60, fatal=False)
        console.wait("Try again now? [y/N]", 30, fatal=False)
        _, out = guest(vm, "findmnt -R /mnt; ls /dev/mapper; pgrep -x pacman; true")
        assert "/mnt" not in out and "samurai-root" not in out and not re.search(r"(?m)^\d+$", out), out
        print("  stopped cleanly: nothing mounted, no mapping, no pacman")

        # 4. take the offer; pause again during the base download and resume in place
        online_again(vm)
        console.mark = len(console.text)
        vm.send("y\n")
        console.wait("Proceed? [yes/no]", 120)
        vm.send("yes\n")
        console.wait("installing base system", 300)
        wait_files(vm, console, 40, 900)
        vm.set_link(False)
        print("cable out (base download, install 2)")
        console.wait("samurai-fetch: waiting for network", 150, fatal=False)
        console.wait("press Enter to retry", NET_WAIT + 240, fatal=False)
        kept, runs = cached(vm), partitionings(vm)
        online_again(vm)
        console.mark = len(console.text)
        vm.send("\n")
        console.wait("samurai-fetch: continuing", 30)
        time.sleep(20)
        console.pump()
        now = cached(vm)
        assert partitionings(vm) == runs and now >= kept >= 40, (runs, kept, now)
        print(f"  resumed in place: {kept} packages kept, {now} twenty seconds later")
        vm.set_link(False)
        console.wait("press Enter to retry", NET_WAIT + 240, fatal=False)
        vm.send("abort\n")
        console.wait("Try again now? [y/N]", 60, fatal=False)
        vm.send("n\n")
        console.wait("root@samurai", 60, fatal=False)
        online_again(vm)

        # 5. the graphical installer's path: base download pause, retry through the helper
        runs = partitionings(vm)
        gui = start_helper(vm, profile())
        gui.wait("installing base system", 300)
        assert partitionings(vm) == runs + 1
        runs += 1
        wait_files(vm, gui, 8, 900)
        vm.set_link(False)
        print("cable out (graphical install, base download)")
        gui.wait("samurai-fetch: waiting for network", 150, fatal=False)
        gui.wait("samurai-fetch: paused:", NET_WAIT + 240, fatal=False)
        kept = cached(vm)
        online_again(vm)
        answer(vm, "retry")
        gui.wait("samurai-fetch: continuing", 60)
        print(f"  Retry resumed the base download with {kept} packages kept")

        gui.wait("packages: downloading", INSTALL_TIMEOUT)
        assert partitionings(vm) == runs and cached(vm) >= kept
        throttle(vm, "160mbit")
        wait_growth(vm, gui, 50 * MIB, 900)
        before = cached(vm)
        vm.set_link(False)
        print("cable out (post-install download, short)")
        gui.wait("samurai-fetch: waiting for network", 180)
        time.sleep(10)
        online_again(vm)
        gui.wait("samurai-fetch: network is back", 90)
        kept = cached(vm)
        assert kept >= before, (before, kept)
        print(f"  continued by itself with {kept} packages already cached")
        wait_growth(vm, gui, 50 * MIB, 900)
        vm.set_link(False)
        kept = cached(vm)
        print("cable out (post-install download, until the pause)")
        gui.wait("samurai-fetch: waiting for network", 180)
        gui.wait("samurai-fetch: paused:", NET_WAIT + 120)
        online_again(vm)
        answer(vm, "retry")
        gui.wait("samurai-fetch: continuing", 60)
        gui.wait("packages: installing", INSTALL_TIMEOUT)
        assert cached(vm) >= kept and partitionings(vm) == runs
        print(f"  Retry resumed the post-install download with {kept} packages kept")
        gui.wait("samurai-installer-helper: exit 0", INSTALL_TIMEOUT)
        _, log = guest(vm, "grep -E 'samurai-fetch|samurai-install|packages:|FATAL|WARNING|DONE' "
                           "/var/log/samurai/install.log")
        print(log[-9000:])
        assert log.rstrip().endswith("DONE"), log[-2000:]
        assert not re.search(r"(?m)^\d{4}-\d\d-\d\dT[\d:]+\+0[1-9]", log), "mixed time zones in the log"
        _, left = guest(vm, "findmnt -R /mnt; ls /dev/mapper; ls /run/samurai-installer")
        assert "/mnt" not in left and "samurai-root" not in left and "profile" not in left, left

        # 6. the installed system boots
        vm.eject_iso()
        vm.reboot()
        vm.wait_for_any([" login:"], timeout=420)
        vm.ensure_qga().close()
        code, out = guest(vm, "pacman -Q linux-cachyos pacman samurai-tools; grep -c ^XferCommand "
                              "/etc/pacman.conf | sed s/^/XFER=/; ls /var/lib/samurai; "
                              "grep -c ^Server /etc/pacman.d/mirrorlist; "
                              "systemctl --failed --no-legend | wc -l; "
                              "findmnt -no FSTYPE,SOURCE /; systemctl is-active NetworkManager", timeout=180)
        print(out)
        assert "samurai-tools" in out and "answer" not in out and "samurai-fetch" not in out, out
        assert "XFER=0" in out, "the live downloader reached the installed pacman.conf"
    finally:
        vm.stop()
        for mirror in (gone, busy, flaky, silent):
            mirror.close()
