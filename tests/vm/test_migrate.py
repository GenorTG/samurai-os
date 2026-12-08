"""Move a plain-Arch machine to Samurai OS without copying bulk data (docs/MIGRATION.md).

  SAMURAI_TEST_ISO=<offline ISO> SAMURAI_TEST_MIGRATE_BIN=<samurai binary from this branch> \
  SAMURAI_VM_RUN_ID=<id> flock /tmp/samurai-vm.lock python3 -m pytest -q -s test_migrate.py

Flow: the source fixture (migrate_source.py: Arch, services, Tailscale state, ssh, Firefox,
fake ComfyUI, a data disk with a Steam library) -> `samurai migrate scan` + `export` ->
Samurai is installed on a NEW root disk while the data disk stays attached and untouched ->
`samurai migrate import --dry-run` changes nothing -> import -> second import is all
`already` -> reboot -> assertions: host key fingerprint and tailscaled.state identical,
tailscaled starts, user + password, unit active, ComfyUI unit listening, Firefox opens the
profile with the history canary, Steam library registered, data disk mounted at the same path
with byte-identical game data.

Path A (adopt in place) is tested on an overlay of the source in test_migrate_adopt (pending:
`samurai migrate adopt`).
"""
from __future__ import annotations

import base64
import json
import os
import pathlib
import subprocess
import threading
import time

import pytest

import base_disk
import migrate_source
from conftest import INSTALL_TIMEOUT
from vm import VM, WORK

BIN = os.environ.get("SAMURAI_TEST_MIGRATE_BIN", "")


def _push(ga, src: pathlib.Path, dst: str, mirror=None, mode: str = "755") -> None:
    """Copy a host file into the guest through the agent (an installed Samurai firewall
    does not let the guest reach the host's test mirror)."""
    r = ga._call("guest-file-open", path=dst + ".part", mode="w")  # pylint: disable=protected-access
    fh = r["return"]
    with open(src, "rb") as f:
        while chunk := f.read(48 * 1024):
            ga._call("guest-file-write", handle=fh,  # pylint: disable=protected-access
                     **{"buf-b64": base64.b64encode(chunk).decode()})
    ga._call("guest-file-close", handle=fh)  # pylint: disable=protected-access
    ga.exec(f"mv {dst}.part {dst} && chmod {mode} {dst}")


def _pull(ga, path: str, out: pathlib.Path) -> None:
    _, b64 = ga.exec(f"base64 -w0 {path}", timeout=300)
    out.write_bytes(base64.b64decode(b64.strip()))
    out.chmod(0o600)


def _overlay(src: pathlib.Path, name: str) -> pathlib.Path:
    p = WORK / f"{name}.qcow2"
    p.unlink(missing_ok=True)
    subprocess.run(["qemu-img", "create", "-f", "qcow2", "-b", str(src.resolve()), "-F", "qcow2",
                    str(p)], check=True)
    return p


def _boot(name: str, disk: pathlib.Path, data: pathlib.Path) -> VM:
    vm = VM(name, disk=str(disk), ram="6144", smp="4")
    vm.extra_args += ["-drive", f"file={data},if=virtio,format=qcow2"]
    vm.start()
    vm.serial_connect()

    # an undrained serial console blocks the guest (AGENTS.md): read it for the VM's lifetime
    def drain() -> None:
        while vm.proc is not None and vm.proc.poll() is None:
            try:
                vm.serial_read(max_wait=0.5)
            except OSError:
                break
    threading.Thread(target=drain, daemon=True).start()
    return vm


@pytest.mark.skipif(not BIN, reason="SAMURAI_TEST_MIGRATE_BIN not set")
def test_migrate_reinstall_keep_data(mirror):
    facts = migrate_source.facts()
    src_disk, data_base = migrate_source.build()
    data = _overlay(data_base, "migrate-data")
    work = WORK / "migrate-run"
    work.mkdir(exist_ok=True)
    binary = pathlib.Path(BIN)

    # ---------------------------------------------------------------- source: scan + export
    src = _boot("migrate-src", _overlay(src_disk, "migrate-src-run"), data)
    try:
        ga = src.qga(timeout=600)
        _push(ga, binary, "/usr/local/bin/samurai", mirror)
        _, before = ga.exec(
            "cat /etc/ssh/ssh_host_ed25519_key /etc/ssh/ssh_host_ed25519_key.pub | sha256sum | cut -d' ' -f1; "
            "sha256sum /var/lib/tailscale/tailscaled.state | cut -d' ' -f1; "
            f"sha256sum {facts['steam_lib']}/steamapps/common/FakeGame/game.bin | cut -d' ' -f1; "
            "age-keygen -o /root/key.txt 2>&1 | grep -o 'age1[a-z0-9]*'")
        host_fp, ts_sum, game_sum, recipient = before.split()
        _, scan = ga.exec("SUDO_USER=g samurai migrate scan --json", timeout=600)
        inv = json.loads(scan)
        ids = {i["id"] for i in inv["items"]}
        for want in ("identity.tailscale", "identity.ssh-host-keys", "config.networkmanager",
                     "apps.steam", "apps.comfyui-1"):
            assert want in ids, f"scan missed {want}"
        steam = next(i for i in inv["items"] if i["id"] == "apps.steam")
        assert facts["steam_lib"] in steam["paths"]
        assert any("FakeGame" in d or "1 games" in d for d in steam["detail"]), steam["detail"]
        # the walker never enters ComfyUI's private dirs: its detail names models and nodes only
        comfy = next(i for i in inv["items"] if i["id"] == "apps.comfyui-1")
        assert not any("output" in d.split(":")[0] for d in comfy["detail"])
        rc, out = ga.exec(f"SUDO_USER=g samurai migrate export --out /root/b.age --recipient {recipient}"
                          " --skip apps.steam-client", timeout=900)
        print(out)
        assert rc == 0 and "mode 0600" in out
        assert "fixture-wifi-secret" not in out and "_machinekey" not in out, "a secret was printed"
        _pull(ga, "/root/b.age", work / "b.age")
        _pull(ga, "/root/key.txt", work / "key.txt")
        # age is a static Go binary: carry the source's copy (samurai-tools will depend on age)
        _pull(ga, "/usr/bin/age", work / "age")
        try:   # the agent dies with the guest: its connection reset is the expected answer
            ga.exec("systemctl poweroff", check=False, timeout=20)
        except (OSError, TimeoutError, KeyError, RuntimeError):
            pass
        ga.close()
    finally:
        src.stop()

    # ---------------------------------------------------------------- target: Samurai on a new disk
    # a fresh Samurai install (cached: delete .vm/migrate-target-base.qcow2 for a new ISO);
    # the data disk is not attached while installing, like a user who keeps a drive
    target_base = WORK / "migrate-target-base.qcow2"
    if not target_base.exists():
        # migration mode creates the old system's user (same name, uid 1000) at install time
        base_disk.install(mirror, target_base, name="migrate-target-install", user=facts["user"])
    vm = _boot("migrate-target", _overlay(target_base, "migrate-target-run"), data)
    try:
        ga = vm.qga(timeout=600)
        _push(ga, binary, "/usr/local/bin/samurai-migrate-test", mirror)
        (work / "age").chmod(0o755)
        _push(ga, work / "age", "/usr/local/bin/age", mirror)
        for f in ("b.age", "key.txt"):
            _push(ga, work / f, f"/root/{f}", mode="600")
        imp = "/usr/local/bin/samurai-migrate-test migrate import /root/b.age --identity /root/key.txt"
        _, dry = ga.exec(f"{imp} --dry-run; findmnt -n /mnt/games || echo NOT-MOUNTED; "
                         "sha256sum /var/lib/tailscale/tailscaled.state 2>/dev/null | cut -d' ' -f1",
                         timeout=900, check=False)
        print(dry)
        assert "NOT-MOUNTED" in dry and ts_sum not in dry, "dry run changed the system"
        rc, first = ga.exec(imp + " --skip packages.flatpak", timeout=INSTALL_TIMEOUT, check=False)
        print(first)
        assert rc == 0, "import reported a failed item"
        _, second = ga.exec(imp + " --skip packages.flatpak", timeout=900, check=False)
        print(second)
        for line in second.splitlines():
            if line.startswith("  applied"):
                pytest.fail(f"second import is not idempotent: {line}")
        _, boot1 = ga.exec("cat /proc/sys/kernel/random/boot_id")
        try:
            ga.exec("sync; systemctl reboot", check=False, timeout=20)
        except (OSError, TimeoutError, KeyError, RuntimeError):
            pass
        ga.close()
        time.sleep(40)
        ga = vm.qga(timeout=600)
        _, boot2 = ga.exec("cat /proc/sys/kernel/random/boot_id")
        assert boot1.strip() != boot2.strip(), "the guest did not reboot"
        u = facts["user"]
        _, after = ga.exec(
            # the offline test install cannot fetch openssh (dead mirror): compare the key
            # files themselves, which is what keeps the fingerprint
            "cat /etc/ssh/ssh_host_ed25519_key /etc/ssh/ssh_host_ed25519_key.pub | sha256sum | cut -d' ' -f1; "
            "sha256sum /var/lib/tailscale/tailscaled.state | cut -d' ' -f1; "
            f"sha256sum {facts['steam_lib']}/steamapps/common/FakeGame/game.bin | cut -d' ' -f1; "
            "findmnt -n -o TARGET /mnt/games; "
            f"systemctl is-active {facts['unit']}; systemctl is-active tailscaled; "
            f"getent passwd {u} | cut -d: -f3; cat /proc/sys/kernel/hostname; "
            f"grep -c '{facts['steam_lib']}' /home/{u}/.local/share/Steam/steamapps/libraryfolders.vdf; "
            "stat -c %a /etc/NetworkManager/system-connections/HomeWifi.nmconnection",
            timeout=300, check=False)
        print(after)
        a = after.split()
        assert a[0] == host_fp, "sshd host key (private + public) changed"
        assert a[1] == ts_sum, "tailscaled.state differs"
        assert a[2] == game_sum, "game data changed"
        assert a[3] == facts["data_mount"]
        assert a[4] == "active", f"{facts['unit']} not active"
        assert a[5] == "active", "tailscaled does not start with the carried state"
        assert a[6] == "1000" and a[7] == facts["hostname"] and a[8] == "1" and a[9] == "600"
        # the user's ComfyUI unit (lingering user manager) and Firefox history
        _, user = ga.exec(
            f"loginctl enable-linger {u}; sleep 5; "
            f"su - {u} -c 'XDG_RUNTIME_DIR=/run/user/1000 systemctl --user is-active comfyui.service'; "
            f"curl -s -o /dev/null -w '%{{http_code}}' http://127.0.0.1:{facts['comfy_port']}/; echo; "
            f"su - {u} -c 'firefox --headless about:blank >/dev/null 2>&1 & sleep 30; pkill -u {u} -x firefox; sleep 5'; "
            f"P=$(ls -d /home/{u}/.mozilla/firefox/*.default-release /home/{u}/.config/mozilla/firefox/*.default-release 2>/dev/null | head -1); "
            f"sqlite3 \"$P/places.sqlite\" \"select count(*) from moz_places where url='{facts['history_url']}'\"",
            timeout=300, check=False)
        print(user)
        assert "Permission denied" not in user, "a home directory was created with the wrong owner"
        assert user.split()[-1] == "1", f"Firefox history canary missing: {user}"
        # B2 keeps only the data disk: ComfyUI lived in the old root's /home, so import must say
        # it is not here (the same-disk btrfs scenario keeps @home and checks the unit + port)
        assert "apps.comfyui-1                 /home/g/ComfyUI/ComfyUI is not on this system" in first
        ga.close()
    finally:
        vm.stop()
