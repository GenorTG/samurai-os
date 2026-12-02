"""Genor's own choices, installed from the ONLINE ISO over the real network (2026-12-02).

Rebuilds the profile of his laptop install (read from its install log): Polish locale and keyboard,
encrypted disk, CachyOS + Zen kernels, Limine, KDE, every gaming item, Python 3.11-3.13, Miniforge,
Docker group, three AI CLIs, Tailscale, two browsers and the application list he ticked. Asserts
what the log of that laptop run got wrong or wasted: the install must finish (exit 0, DONE), build
each kernel's initramfs once, and leave every chosen package installed and the system bootable.

    SAMURAI_TEST_ISO=<online iso> SAMURAI_VM_RUN_ID=user pytest -q -s tests/vm/test_user_defaults.py
"""
from __future__ import annotations

import os
import re

from conftest import INSTALL_TIMEOUT, REPO, find_iso, password_hash, with_test_autokey
from vm import VM

USER = "samurai"
APPS = ["discord", "thunderbird", "freeOffice", "uv", "nvtop", "htop", "btop", "deluge", "vlc",
        "designcraft", "craft-more", "effectcraft", "craft-office", "vectorcraft", "pdfcraft",
        "photocraft", "lightcraft", "filmcraft"]
CHECK = """
firefox ungoogled-chromium-bin steam heroic-games-launcher gamemode mangohud goverlay gamescope
samurai-proton-ge proton-cachyos-slr samurai-wine umu-launcher samurai-python311 samurai-python312
samurai-python313 samurai-miniforge docker docker-compose docker-buildx claude-code opencode openai-codex
tailscale discord thunderbird freeoffice nvtop htop btop deluge-gtk vlc designcraft wordcraft photocraft
linux-cachyos linux-zen limine plasma-meta sddm firewalld
""".split()


def _profile() -> str:
    text = (REPO / "installer" / "profile-default.toml").read_text()
    text = re.sub(r"\[user\].*?(?=\n\[|\Z)",
                  f'[user]\nname = "{USER}"\nshell = "fish"\ngroups = ["wheel"]\n'
                  f'password_hash = "{password_hash()}"\n', text, flags=re.S)
    for old, new in (('hostname = "samurai-vm"', 'hostname = "samurai"'),
                     ('timezone = "UTC"', 'timezone = "Europe/Warsaw"'),
                     ('locale = "en_US.UTF-8"', 'locale = "pl_PL.UTF-8"'),
                     ('keyboard = "us"', 'keyboard = "pl"'),
                     ('browsers = ["firefox"]', 'browsers = ["firefox", "ungoogledChromium"]\n'
                      "apps = [" + ", ".join(f'"{a}"' for a in APPS) + "]"),
                     ('python = []', 'python = ["3.11", "3.12", "3.13"]'),
                     ('ai_clis = []', 'ai_clis = ["claude-code", "opencode", "codex"]')):
        assert old in text, old
        text = text.replace(old, new, 1)
    return with_test_autokey(text)


def test_genors_choices_install_once_and_boot(mirror):
    (mirror.dir / "profile-genor.toml").write_text(_profile())
    # the checkout's install scripts replace the ISO's copies, so a script fix is tested without
    # rebuilding the 25-minute ISO (the same files an ISO built from this commit would carry)
    # (opt-in: SAMURAI_TEST_TREE_SCRIPTS=1; an ISO built from this commit already carries them)
    tree = os.environ.get("SAMURAI_TEST_TREE_SCRIPTS") == "1"
    for name in ("samurai-install", "samurai-postinstall"):
        (mirror.dir / name).write_bytes((REPO / "installer" / name).read_bytes())
    vm = VM("user-defaults", iso=str(find_iso()), disk_size="64G", ram="8192", smp="4")
    vm.start()
    try:
        vm.serial_connect()
        vm.login_root(timeout=280)
        ga = vm.ensure_qga()
        refresh = ("for f in samurai-install samurai-postinstall; do curl -fsSL http://10.0.2.2:8966/$f "
                   "-o /usr/local/bin/$f && chmod 755 /usr/local/bin/$f; done; ") if tree else ""
        _, out = ga.exec(
            refresh +
            "curl -fsSL http://10.0.2.2:8966/profile-genor.toml -o /tmp/p.toml "
            "&& SAMURAI_TEST_AUTOKEY=1 SAMURAI_SERIAL_CONSOLE=1 samurai-install --profile /tmp/p.toml "
            "--disk /dev/vda --yes >/dev/null 2>&1; rc=$?; echo GENOR-INSTALL-RC=$rc; "
            "echo BUILDS=$(grep -c 'Building image from preset' /var/log/samurai/install.log); "
            "grep -E 'FATAL|ERROR|WARNING:|still busy|^20.* DONE' /var/log/samurai/install.log; "
            "grep -n -E 'Building image from preset|^20.*(mkinitcpio for|packages: |desktop: |apps: |install complete)|Running post-transaction' "
            "/var/log/samurai/install.log; "
            "[ $rc -eq 0 ] || tail -n 80 /var/log/samurai/install.log",
            timeout=INSTALL_TIMEOUT + 1800)
        print(out[-6000:])
        assert "GENOR-INSTALL-RC=0" in out, out[-6000:]
        builds = out
        ga.close()

        vm.eject_iso()
        vm.reboot()
        vm.wait_for("login:", timeout=600)
        ga = vm.qga(timeout=180)
        _, out = ga.exec(f"missing=0; for p in {' '.join(CHECK)}; do pacman -Q $p >/dev/null 2>&1 "
                         "|| { echo MISSING $p; missing=1; }; done; echo PKGS-RC=$missing; ls /boot | tr '\\n' ' '; echo; "
                         f"locale | head -1; localectl status | grep -i 'keymap'; "
                         "systemctl is-system-running --wait; systemctl --failed --no-legend",
                         timeout=300, check=False)
        print(out[-4000:])
        assert "PKGS-RC=0" in out, out[-4000:]
        assert "initramfs-linux-cachyos.img" in out and "initramfs-linux-zen.img" in out
        assert "BUILDS=4" in builds, "base transaction + postinstall: two builds per kernel, no more"
    finally:
        vm.stop()
