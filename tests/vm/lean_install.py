"""Lean installs for scenarios about the boot path (loaders, kernels, disk unlock): the CLI
profile with a few choices changed, installed from the live ISO over the guest agent, plus a
reboot that is proven by a new boot id.
"""
from __future__ import annotations

import json
import random
import re
import time

from conftest import INSTALL_TIMEOUT, MIRROR_URL
from qga import GuestAgent
from vm import VM

_GUEST_ERRORS = (OSError, TimeoutError, RuntimeError, ConnectionError, ValueError, KeyError)


def lean_profile(mirror, name: str, **choices: str) -> None:
    """Serve the CLI test profile as `name`; each keyword replaces that key's TOML value."""
    text = (mirror.dir / "profile-test.toml").read_text()
    for key, value in choices.items():
        text, count = re.subn(rf"(?m)^{key}\s*=\s*(\[[^\]]*\]|\S+)", f"{key} = {value}", text)
        assert count == 1, f"profile has {count} lines for {key}"
    (mirror.dir / name).write_text(text)


def synced(agent: GuestAgent) -> GuestAgent:
    """Drop replies meant for an earlier connection (the agent was down when they were asked)."""
    token = random.randrange(1, 2**31)
    agent.sock.sendall(json.dumps({"execute": "guest-sync", "arguments": {"id": token}}).encode() + b"\n")
    while agent._recv_json().get("return") != token:
        pass
    return agent


def wait_agent(vm: VM, timeout: float, not_boot_id: str = "") -> GuestAgent:
    deadline = time.time() + timeout
    while time.time() < deadline:
        vm.serial_read(max_wait=2.0)       # an unread console blocks the guest
        agent = None
        try:
            agent = synced(vm.qga(timeout=8))
            boot = agent.exec("cat /proc/sys/kernel/random/boot_id", timeout=8)[1].strip()
            if boot and boot != not_boot_id:
                agent.sock.settimeout(900)
                return agent
        except _GUEST_ERRORS:
            pass
        if agent is not None:
            agent.close()
        time.sleep(3)
    vm.screendump("no-agent")
    raise TimeoutError("the installed system never answered (see the no-agent screenshot)")


def install_live(vm: VM, profile: str, prefix: str, feed: str = "") -> None:
    """Boot the ISO and run samurai-install; `feed` is a shell command piped into it."""
    vm.start()
    vm.serial_connect()
    vm.login_root(timeout=280)
    ga = vm.ensure_qga()
    pipe = f"{feed} | " if feed else ""
    _, out = ga.exec(
        f"curl -fsSL {MIRROR_URL}/{profile} -o /tmp/p.toml && {pipe}env {prefix} "
        "samurai-install --profile /tmp/p.toml --disk /dev/vda --yes >/dev/null 2>&1; "
        "rc=$?; echo INSTALL-RC=$rc; [ $rc -eq 0 ] || tail -n 60 /var/log/samurai/install.log; sync",
        timeout=INSTALL_TIMEOUT, check=False)
    assert "INSTALL-RC=0" in out, out[-4000:]
    ga.close()


def first_boot(vm: VM) -> None:
    vm.eject_iso()
    vm.reboot()


def reboot(vm: VM, ga: GuestAgent, timeout: float = 420) -> GuestAgent:
    """Restart from inside the guest (no sync added: the tools under test must cope) and
    return an agent of the new boot."""
    old = ga.exec("cat /proc/sys/kernel/random/boot_id")[1].strip()
    ga.exec("systemd-run -q --on-active=2 systemctl reboot")
    ga.close()
    time.sleep(8)
    agent = wait_agent(vm, timeout, not_boot_id=old)
    agent.exec("timeout 180 systemctl is-system-running --wait", timeout=200, check=False)
    return agent


class Checks:
    """Soft assertions: an expensive VM run reports every finding, then fails."""

    def __init__(self, label: str):
        self.label, self.failures = label, []

    def __call__(self, ok: bool, what: str, evidence: str = "") -> bool:
        print(f"[{self.label}] {'ok  ' if ok else 'FAIL'} {what}", flush=True)
        if evidence:
            print("        " + evidence.strip()[-700:].replace("\n", "\n        "), flush=True)
        if not ok:
            self.failures.append(f"{what}: {evidence.strip()[-500:]}")
        return ok

    def done(self) -> None:
        assert not self.failures, "\n".join(self.failures)
