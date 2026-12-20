"""samurai-notifier: settings, offline retry, the update offer and its button, nag limits."""
from __future__ import annotations

import os
import subprocess
import time

import pytest

from conftest import REPO

NOTIFIER = REPO / "updates" / "samurai-notifier"

pytestmark = pytest.mark.skipif(os.getuid() == 0, reason="the notifier refuses root")


class Box:
    def __init__(self, tmp):
        self.tmp = tmp
        self.bin = tmp / "bin"
        self.var = tmp / "var"
        self.log = tmp / "calls"
        for d in (self.bin, self.var, tmp / "modules" / os.uname().release):
            d.mkdir(parents=True)
        self.fake("checkupdates", "printf 'linux 1 -> 2\\n'")
        self.fake("arch-audit", "")
        self.fake("pacdiff", "")
        for name in ("notify-send", "systemd-run", "systemctl", "sleep"):
            self.fake(name, f'echo "{name} $*" >> "{self.log}"')
        self.age(30)

    def fake(self, name, body):
        p = self.bin / name
        p.write_text(f"#!/bin/sh\n{body}\n")
        p.chmod(0o755)

    def age(self, days):
        f = self.var / "last-update"
        f.write_text("")
        then = time.time() - days * 86400 - 60
        os.utime(f, (then, then))

    def run(self, *args, rc=0):
        env = {"PATH": f"{self.bin}:/usr/bin:/bin", "HOME": str(self.tmp),
               "DBUS_SESSION_BUS_ADDRESS": "unix:path=/nowhere", "SAMURAI_VARLIB": str(self.var),
               "SAMURAI_MODULES": str(self.tmp / "modules")}
        p = subprocess.run(["bash", str(NOTIFIER), *args], env=env, capture_output=True, text=True, timeout=60)
        assert p.returncode == rc, p.stderr
        return p.stdout

    def calls(self, prefix):
        lines = self.log.read_text().splitlines() if self.log.exists() else []
        return [c for c in lines if c.startswith(prefix)]


@pytest.fixture
def box(tmp_path):
    return Box(tmp_path)


def test_stale_system_is_offered_once_a_day(box):
    box.run()
    offers = box.calls("systemd-run")
    assert len(offers) == 1
    assert "--no-block" in offers[0] and "--offer updates Update now" in offers[0]
    box.run()
    assert len(box.calls("systemd-run")) == 1


def test_fresh_updates_are_only_announced_and_threshold_is_honoured(box):
    box.run("--set", "stale-days=60")
    box.run()
    assert not box.calls("systemd-run")
    assert len(box.calls("notify-send")) == 1


def test_security_fix_is_offered_even_when_fresh(box):
    box.age(0)
    box.fake("arch-audit", "echo openssl")
    box.run()
    assert "Update now" in box.calls("systemd-run")[0]


def test_nothing_to_do_is_silent_even_when_old(box):
    box.fake("checkupdates", "exit 2")
    box.run()
    assert not box.calls("systemd-run") and not box.calls("notify-send")


def test_health_without_updates_opens_health(box):
    box.fake("checkupdates", "exit 2")
    (box.var / "health.json").write_text('{"severity":"warning","fix_risk":"safe","status":"issue"}\n')
    box.run()
    assert "--offer health Open Health" in box.calls("systemd-run")[0]


def test_auto_check_off(box):
    assert '"auto_check": true, "stale_days": 14' in box.run("--settings", "--json")
    box.run("--set", "auto-check=off")
    box.run()
    assert not box.calls("")
    assert "arch=1" in box.run("--check")
    # `samurai status --settings` arrives with --status in front
    assert box.run("--status", "--settings") == "auto_check=off\nstale_days=14\n"


@pytest.mark.parametrize("bad", ["stale-days=0", "stale-days=x", "auto-check=maybe", "other=1"])
def test_bad_settings_are_refused(box, bad):
    box.run("--set", bad, rc=2)


def test_snooze(box):
    box.run("--snooze")
    box.run()
    assert not box.calls("systemd-run")
    box.run("--snooze", "0")
    box.run()
    assert box.calls("systemd-run")


def test_offline_retries_then_succeeds_quietly(box):
    box.fake("checkupdates", "echo '==> ERROR: Cannot fetch updates' >&2; exit 1")
    box.run()
    assert box.calls("sleep") == ["sleep 15", "sleep 30", "sleep 60", "sleep 120"]
    assert "error=1" in box.run("--status")
    box.run("--check", rc=1)
    box.fake("checkupdates", "echo broken >&2; exit 1")
    box.run(rc=1)


@pytest.mark.parametrize("key, launched", [("open", True), ("snooze", False), ("", False)])
def test_offer_button(box, key, launched):
    box.fake("notify-send", f'echo "notify-send $*" >> "{box.log}"; echo {key}')
    box.run("--offer", "updates", "Update now", "text")
    assert "-A open=Update now" in box.calls("notify-send")[0]
    runs = box.calls("systemd-run")
    assert bool(runs) is launched
    if launched:
        assert "ExitType=cgroup -- samurai-toolbox --page updates" in runs[0]
    assert (box.tmp / ".local/state/samurai/snooze-until").exists() is (key == "snooze")
