"""Shared fixtures/helpers for the Samurai OS VM tests (spec 11)."""
from __future__ import annotations

import functools
import http.server
import os
import pathlib
import re
import socketserver
import subprocess
import tarfile
import threading

import pytest

from vm import REPO

INSTALL_TIMEOUT = 2400  # pacstrap over the network takes minutes
TEST_USER_PASSWORD = "smurai-smoke-2026"  # throwaway, VM-only
# the asset server's loopback port (a second test process needs its own) as the guest sees it
MIRROR_PORT = int(os.environ.get("SAMURAI_VM_MIRROR_PORT", "8966"))
MIRROR_URL = f"http://10.0.2.2:{MIRROR_PORT}"


def find_iso() -> pathlib.Path:
    explicit = os.environ.get("SAMURAI_TEST_ISO")
    if explicit:
        iso = pathlib.Path(explicit)
        if not iso.is_file():
            pytest.fail(f"SAMURAI_TEST_ISO does not name a file: {iso}")
        return iso
    built = sorted((REPO / "build").glob("samurai-os-*.iso"))
    if not built:
        pytest.skip("no built ISO in build/ — run ci/build-iso.sh first")
    return built[-1]


def with_test_autokey(profile: str) -> str:
    """VM-test affordance: headless boots need the keyfile unlock the default
    profile no longer ships (the validator also demands SAMURAI_TEST_AUTOKEY=1)."""
    out, n = re.subn(r"(?m)^auto_unlock_keyfile\s*=\s*\w+", "auto_unlock_keyfile = true", profile)
    assert n == 1, "profile has no auto_unlock_keyfile line to override"
    return out


@functools.cache
def password_hash() -> str:  # not a test: helper returning the throwaway hash
    # sha-512 crypt hash of the throwaway password, generated on the host
    out = subprocess.run(
        ["openssl", "passwd", "-6", TEST_USER_PASSWORD], capture_output=True, text=True, check=True
    )
    return out.stdout.strip()


def without_software(profile: str) -> str:
    """Drop the software choices ([kde], [gaming], [development], [network] and
    browsers): CLI scenarios stay lean, and several of them need a desktop."""
    out, n = re.subn(r"(?ms)^\[(?:kde|gaming|development|network)\]\n.*?(?=^\[|\Z)", "", profile)
    assert n == 4, f"profile-default.toml lost a software section ({n}/4 found)"
    return re.sub(r"(?m)^browsers = .*\n", "", out)


class Mirror:
    """Serves tests/vm/assets/ to the VM at MIRROR_URL."""

    def __init__(self, port: int = MIRROR_PORT):
        run_id = os.environ.get("SAMURAI_VM_RUN_ID", "").strip()
        if run_id:
            self.dir = REPO / ".vm" / f"assets-{run_id}"
        else:
            self.dir = REPO / "tests" / "vm" / "assets"
        handler = functools.partial(http.server.SimpleHTTPRequestHandler, directory=str(self.dir))
        socketserver.TCPServer.allow_reuse_address = True
        # loopback only: QEMU's user network reaches the host's loopback at 10.0.2.2, and the
        # served profile (throwaway password hash) has no business on the LAN
        self.httpd = socketserver.TCPServer(("127.0.0.1", port), handler)
        self.thread = threading.Thread(target=self.httpd.serve_forever, daemon=True)

    def __enter__(self):
        self.dir.mkdir(parents=True, exist_ok=True)
        self.thread.start()
        return self

    def __exit__(self, *a):
        self.httpd.shutdown()


def overlay(vm, mirror_dir: pathlib.Path) -> None:
    """``SAMURAI_TEST_OVERLAY=1``: put this checkout's installer on the booted live system,
    so a branch can be tested on a released ISO without building one. Needs a root shell on
    the serial console and a running :class:`Mirror`."""
    if os.environ.get("SAMURAI_TEST_OVERLAY") != "1":
        return
    mirror_dir.mkdir(parents=True, exist_ok=True)
    with tarfile.open(mirror_dir / "overlay.tar", "w") as tar:
        for name in ("samurai-install", "samurai-postinstall", "samurai-profile-plan",
                     "validate-profile.py"):
            tar.add(REPO / "installer" / name, f"usr/local/bin/{name}", filter=_root_owned)
        for name in ("samurai-rescue", "samurai-snap", "samurai-update"):
            tar.add(REPO / "updates" / name, f"usr/local/bin/{name}", filter=_root_owned)
        for folder in ("gui", "disk"):
            prefix = "usr/lib/samurai-installer" + ("/disk" if folder == "disk" else "")
            for path in sorted((REPO / "installer" / folder).rglob("*")):
                if path.is_file() and "__pycache__" not in path.parts:
                    tar.add(path, f"{prefix}/{path.relative_to(REPO / 'installer' / folder)}",
                            filter=_root_owned)
    vm.serial_cmd(f"curl -fsSL {MIRROR_URL}/overlay.tar | tar -xf - -C / "
                  "&& chmod 755 /usr/lib/samurai-installer/disk/samurai-disk "
                  "&& echo OVERLAY-\"DONE\"", "OVERLAY-DONE", timeout=60)


def _root_owned(info: tarfile.TarInfo) -> tarfile.TarInfo:
    info.uid = info.gid = 0
    info.uname = info.gname = "root"
    return info


@pytest.fixture(scope="session")
def mirror():
    with Mirror() as m:
        import re as _re
        import tomllib
        default = (REPO / "installer" / "profile-default.toml").read_text()
        # REPLACE the [user] table (appending a second one would be invalid TOML)
        new_user = (
            '[user]\nname = "samurai"\nshell = "bash"\ngroups = ["wheel"]\n'
            f'password_hash = "{password_hash()}"\n'
        )
        profile = _re.sub(r"\[user\].*?(?=\n\[|\Z)", new_user, default, flags=_re.S)
        # CLI tests stay lean: the default profile's desktop=kde would make
        # every existing scenario install Plasma (Genor's KDE default is for
        # release profiles; the harness overrides it to none explicitly)
        profile = _re.sub(r'desktop = "kde"', 'desktop = "none"', profile)
        assert 'desktop = "none"' in profile, "conftest lost its desktop override"
        # same for kernels: the release default is cachyos+zen; tests stay on
        # the plain linux kernel
        profile = _re.sub(r'kernels = \["linux-cachyos", "linux-zen"\]', 'kernels = ["linux"]', profile)
        assert 'kernels = ["linux"]' in profile, "conftest lost its kernels override"
        profile = without_software(profile)
        tomllib.loads(profile)  # must parse: belt and braces against duplicate tables
        m.dir.mkdir(parents=True, exist_ok=True)
        (m.dir / "profile-test.toml").write_text(with_test_autokey(profile))
        yield m  # Mirror.__enter__ already started the server thread


# retention (AGENTS.md): VM disks of a passing run are removed; SAMURAI_VM_KEEP_DISKS=1 keeps them
def pytest_sessionstart(session):
    import shutil
    import time
    session.config._samurai_started = time.time()
    free = shutil.disk_usage(REPO).free // 10**9
    if free < int(os.environ.get("SAMURAI_MIN_FREE_GB", "40")):
        pytest.exit(f"{free} GB free: VM tests need 40 GB (ci/prune.py)", returncode=2)


def pytest_sessionfinish(session, exitstatus):
    if exitstatus != 0 or os.environ.get("SAMURAI_VM_KEEP_DISKS"):
        return
    for disk in (REPO / ".vm").glob("*.qcow2"):
        if disk.stat().st_mtime >= session.config._samurai_started:
            disk.unlink(missing_ok=True)
