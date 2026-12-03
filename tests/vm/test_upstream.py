"""Packages built from upstream releases (ADR-0011), on a real machine with real downloads.

A network install from an ISO built from this tree (desktop none, an explicit Arch mirror, so the
installer takes the network path): postinstall builds Miniforge and Python 3.12 from the official
releases. Then, on the booted system: `samurai upstream`, a pin bump picked up by
`samurai update` (Miniforge rebuilt while installed), `samurai adopt` and GE-Proton.

SAMURAI_TEST_UPSTREAM_REPO=<dir> is a pacman repository (samurai-local.db) holding this tree's
unpublished samurai-tools and samurai-upstream; the live installer is told to use it above
[samurai]. Without the variable the test skips.
SAMURAI_TEST_ISO must be an ISO built from this tree.
"""
from __future__ import annotations

import os
import pathlib
import re
import shutil

import pytest

from conftest import INSTALL_TIMEOUT, MIRROR_URL, REPO, find_iso, password_hash, with_test_autokey
from vm import VM

ARCH_MIRROR = "https://geo.mirror.pkgbuild.com"


def _profile(mirror) -> None:
    default = (REPO / "installer" / "profile-default.toml").read_text()
    new_user = ('[user]\nname = "samurai"\nshell = "bash"\ngroups = ["wheel"]\n'
                f'password_hash = "{password_hash()}"\n')
    profile = re.sub(r"\[user\].*?(?=\n\[|\Z)", new_user, default, flags=re.S)
    profile, count = re.subn(r"(?ms)^\[(?:kde|gaming|development|network)\]\n.*?(?=^\[|\Z)", "", profile)
    assert count == 4
    profile = re.sub(r"(?m)^browsers = .*\n", "", profile)
    profile = profile.replace('desktop = "kde"', 'desktop = "none"')
    profile = profile.replace('kernels = ["linux-cachyos", "linux-zen"]', 'kernels = ["linux"]')
    profile = profile.replace('arch_mirror = "auto"', f'arch_mirror = "{ARCH_MIRROR}"')
    profile += '\n[development]\npython = ["3.12"]\nconda = "miniforge"\ndocker = "none"\n'
    assert ARCH_MIRROR in profile and 'desktop = "none"' in profile
    (mirror.dir / "profile-upstream.toml").write_text(with_test_autokey(profile))


class Checks:
    def __init__(self, vm: VM):
        self.ga = vm.qga(timeout=180)
        self.failures: list[str] = []

    def run(self, name: str, cmd: str, expect: list[str] = (), absent: list[str] = (),
            timeout: float = 180) -> str:
        _, out = self.ga.exec(f"{{ {cmd} ; }} 2>&1", timeout=timeout, check=False)
        print(f"--- {name}\n{out[-4000:]}", flush=True)
        for text in expect:
            if text not in out:
                self.failures.append(f"{name}: missing {text!r}")
        for text in absent:
            if text in out:
                self.failures.append(f"{name}: unexpected {text!r}")
        return out


def test_upstream_packages_on_a_network_install(mirror):
    repo = os.environ.get("SAMURAI_TEST_UPSTREAM_REPO")
    if not repo:
        pytest.skip("set SAMURAI_TEST_UPSTREAM_REPO to a repository with this tree's packages")
    source = pathlib.Path(repo)
    assert (source / "samurai-local.db").exists(), f"no samurai-local.db in {source}"
    shutil.copytree(source, mirror.dir / "localrepo", dirs_exist_ok=True)
    _profile(mirror)
    # test-only: the unpublished packages come from the host, above [samurai]
    block = f"[samurai-local]\\nSigLevel = Never\\nServer = {MIRROR_URL}/localrepo\\n\\n"
    vm = VM("upstream", iso=str(find_iso()), disk_size="40G", ram="6144", smp="4")
    vm.start()
    try:
        vm.serial_connect()
        vm.login_root(timeout=280)
        ga = vm.ensure_qga()
        _, out = ga.exec(
            f"sed -i '/^SAMURAI_ML=/i printf \"{block}\" >> /etc/pacman.conf' /usr/local/bin/samurai-postinstall && "
            "grep -c samurai-local /usr/local/bin/samurai-postinstall && "
            f"curl -fsSL {MIRROR_URL}/profile-upstream.toml -o /tmp/p.toml && "
            "SAMURAI_TEST_AUTOKEY=1 SAMURAI_SERIAL_CONSOLE=1 samurai-install --profile /tmp/p.toml "
            "--disk /dev/vda --yes >/dev/null 2>&1; rc=$?; echo UPSTREAM-INSTALL-RC=$rc; "
            "grep -aE '^.{0,40}(offline install|packages: |upstream|WARNING|FATAL)' /var/log/samurai/install.log; "
            "[ $rc -eq 0 ] || tail -n 80 /var/log/samurai/install.log",
            timeout=INSTALL_TIMEOUT,
        )
        print(out[-8000:])
        assert "UPSTREAM-INSTALL-RC=0" in out, out[-6000:]
        assert "offline install: closure installed" not in out, "this scenario is the network path"
        for name in ("samurai-miniforge", "samurai-python312"):
            assert f"upstream: {name} installed" in out, out[-6000:]
        ga.close()

        vm.eject_iso()
        vm.reboot()
        try:
            vm.wait_for("login:", timeout=600)
        except TimeoutError:
            vm.screendump("upstream-boot-failed")
            raise
        c = Checks(vm)
        c.run("installed", "pacman -Q samurai-upstream samurai-miniforge samurai-python312; "
              "pacman -Qm; samurai upstream list; cat /var/lib/samurai/firstboot-notes 2>/dev/null || echo NO-NOTES",
              ["samurai-miniforge 26.9.4.2-1", "samurai-python312 3.12.16-1", "current", "NO-NOTES"])
        c.run("integrity", "pacman -Qkk samurai-miniforge samurai-python312", ["0 altered files"])
        c.run("runs", "python3.12 -c 'import ssl, sqlite3, venv; print(\"PY-OK\")'; /opt/miniforge/bin/conda --version; "
              "ls /var/cache/samurai/upstream/work /var/cache/samurai/upstream/ready; "
              "du -sh /var/cache/samurai", ["PY-OK", "conda "])
        # a newer samurai-upstream brings newer pins: simulated on the installed recipes
        c.run("bump", "cd /usr/share/samurai/upstream/recipes && sed -i 's/^pkgrel=1$/pkgrel=2/' "
              "samurai-miniforge/PKGBUILD samurai-python312/PKGBUILD && samurai upstream check",
              ["samurai-miniforge 26.9.4.2-1 -> 26.9.4.2-2"])
        c.run("update", "samurai update --noconfirm --ack-news; echo UPDATE-RC=$?; "
              "grep -E 'stage 6b|upstream|WARNING' $(ls -t /var/log/samurai/update-*.log | head -1) | tail -20",
              ["stage 6b", "samurai-miniforge 26.9.4.2-2: installed", "samurai-python312 3.12.16-2: installed"],
              absent=["UPDATE-RC=1", "UPDATE-RC=4", "were not updated"], timeout=1500)
        c.run("after-update", "pacman -Q samurai-miniforge samurai-python312; /opt/miniforge/bin/conda --version; "
              "grep -c /opt/miniforge /proc/mounts; samurai upstream update",
              ["samurai-miniforge 26.9.4.2-2", "conda ", "match their pinned"])
        # The repository as it is once published without these packages (the live [samurai] may
        # still carry the old files, and a repository package wins over a recipe). [samurai] is the
        # last section; [samurai-local] keeps this tree's packages.
        c.run("repo-without-them", "sed -i '/^\\[samurai\\]$/,$d' /etc/pacman.conf && pacman-conf --repo-list "
              "&& echo REPOS-END", ["samurai-local\nREPOS-END"])
        # adopt: a default the stored profile selects and the machine lacks
        c.run("adopt-preview", "sed -i 's/^python = .*/python = [\"3.12\", \"3.13\"]/' "
              "/var/lib/samurai/install-profile.toml && samurai adopt --preview --with-upgrade",
              ["built here from the official upstream release", "samurai-python313"], timeout=300)
        c.run("adopt", "samurai adopt --yes --with-upgrade; echo ADOPT-RC=$?; pacman -Q samurai-python313; "
              "pacman -Qm", ["ADOPT-RC=0", "samurai upstream: samurai-python313 3.13.18-1: installed",
                             "samurai-python313 3.13.18-1"], timeout=900)
        # the app catalog offers them from the recipe, below every repository
        c.run("apps", "samurai apps install @gaming --dry-run --skip-unavailable",
              ["built here from the official upstream release (1): samurai-proton-ge"], timeout=300)
        # the large one, the way a user adds it later
        c.run("proton", "samurai upstream install --noconfirm samurai-proton-ge; echo RC=$?; "
              "ls /usr/share/steam/compatibilitytools.d/*/compatibilitytool.vdf; "
              "pacman -Qkk samurai-proton-ge; df -h / | tail -1",
              ["RC=0", "GE-Proton11-14/compatibilitytool.vdf", "0 altered files"], timeout=1500)
        c.run("remove", "pacman -Rns --noconfirm samurai-proton-ge && samurai adopt --preview --with-upgrade; "
              "samurai upstream list", ["absent"], timeout=300)
        c.run("failed-units", "systemctl --failed --no-legend; echo UNITS-END")
        c.ga.close()
        assert not c.failures, "\n".join(c.failures)
        vm.stop()
    except BaseException:
        vm.stop()
        raise
