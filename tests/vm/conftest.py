"""Shared fixtures/helpers for the Samurai OS VM tests (spec 11)."""
from __future__ import annotations

import functools
import http.server
import os
import pathlib
import re
import socketserver
import subprocess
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
