"""samurai-session: "Samurai" and "Your KDE" keep separate desktop-shape files (docs/MIGRATION.md)."""
from __future__ import annotations

import os
import pathlib
import subprocess

import pytest

from conftest import REPO

SCRIPT = REPO / "pkgbuilds" / "samurai-settings-kde" / "samurai-session"
APPLETS = "plasma-org.kde.plasma.desktop-appletsrc"

pytestmark = pytest.mark.skipif(os.geteuid() == 0, reason="start/capture refuse root")


def run(home: pathlib.Path, *args: str, ok: bool = True) -> subprocess.CompletedProcess:
    # the "Plasma" this test starts: prints the session and the panels it would load
    fake = home / "fake-startplasma"
    fake.write_text(f"#!/bin/sh\necho STARTED=$SAMURAI_SESSION\n"
                    f"cat {home}/.config/{APPLETS} 2>/dev/null || echo NO-PANELS\n")
    fake.chmod(0o755)
    env = {"PATH": "/usr/bin:/bin", "HOME": str(home), "SAMURAI_SESSION_EXEC": str(fake)}
    p = subprocess.run(["bash", str(SCRIPT), *args], env=env, capture_output=True, text=True, timeout=30)
    assert (p.returncode == 0) == ok, p.stderr
    return p


@pytest.fixture
def home(tmp_path):
    cfg = tmp_path / ".config"
    cfg.mkdir()
    (cfg / APPLETS).write_text("garuda panels\n")
    (cfg / "kdeglobals").write_text("[KDE]\nLookAndFeelPackage=Sweet\n")
    (cfg / "kwinrc").write_text("garuda kwin\n")
    (cfg / "dolphinrc").write_text("shared app setting\n")
    return tmp_path


def test_migrated_user_switches_between_both_desktops(home):
    cfg = home / ".config"
    assert "kept the current desktop" in run(home, "capture", "your-kde").stdout
    # first Samurai login: the old shape is put aside, Samurai starts from its defaults
    out = run(home, "start", "samurai").stdout
    assert "STARTED=samurai" in out and "NO-PANELS" in out
    assert not (cfg / "kdeglobals").exists() and not (cfg / "kwinrc").exists()
    assert (cfg / "dolphinrc").read_text() == "shared app setting\n"
    # Samurai builds its panels (simulated) and the user changes a shared app setting
    (cfg / APPLETS).write_text("samurai panels\n")
    (cfg / "dolphinrc").write_text("changed in samurai\n")
    # back to Your KDE: the old panels, theme and window manager return byte for byte
    out = run(home, "start", "your-kde").stdout
    assert "STARTED=your-kde" in out and "garuda panels" in out
    assert (cfg / "kdeglobals").read_text() == "[KDE]\nLookAndFeelPackage=Sweet\n"
    assert (cfg / "kwinrc").read_text() == "garuda kwin\n"
    assert (cfg / "dolphinrc").read_text() == "changed in samurai\n"   # apps are shared
    # and Samurai again: its own panels, not a rebuilt default
    assert "samurai panels" in run(home, "start", "samurai").stdout
    assert not (cfg / "kwinrc").exists()
    status = run(home, "status").stdout
    assert "active: samurai" in status and "your-kde: kept copy" in status
    store = home / ".local/share/samurai/sessions"
    assert oct(store.stat().st_mode & 0o777) == "0o700"


def test_first_samurai_login_arms_the_layout_only_when_installed(home):
    # /etc/skel's autostart entry is absent here: nothing is armed and nothing fails
    run(home, "capture", "your-kde")
    run(home, "start", "samurai")
    assert not (home / ".config/autostart").exists() or not any((home / ".config/autostart").iterdir())


def test_same_session_again_changes_nothing(home):
    out = run(home, "start", "samurai").stdout      # a fresh install: already Samurai
    assert "garuda panels" in out
    assert not (home / ".local/share/samurai/sessions/samurai").exists()


def test_bad_arguments_and_root_only_default(home, tmp_path):
    run(home, "start", "gnome", ok=False)
    run(home, "capture", "", ok=False)
    p = run(home, "default", "your-kde", ok=False)
    assert "needs root" in p.stderr
    # no HOME at all (root through arch-chroot or qga): the argument check still answers,
    # never "HOME: unbound variable"
    p = subprocess.run(["bash", str(SCRIPT), "default", "your-kde"], env={"PATH": "/usr/bin:/bin"},
                       capture_output=True, text=True, timeout=30)
    assert "unbound" not in p.stderr and "needs root" in p.stderr


def test_session_entries_and_packaging():
    pkg = REPO / "pkgbuilds" / "samurai-settings-kde"
    for f, name, arg in [("samurai-session.desktop", "Samurai", "samurai"),
                         ("samurai-your-kde.desktop", "Your KDE", "your-kde")]:
        text = (pkg / f).read_text()
        assert f"Name={name}\n" in text and f"Exec=/usr/bin/samurai-session start {arg}\n" in text
    build = (pkg / "PKGBUILD").read_text()
    assert "/usr/share/wayland-sessions/samurai-your-kde.desktop" in build
    # the Samurai restyling never runs in the user's own desktop
    assert 'SAMURAI_SESSION:-}" = your-kde' in (pkg / "samurai-theme-once").read_text()
    assert '"SAMURAI_SESSION") == "your-kde"' in (pkg / "samurai-plasma-layout").read_text()
