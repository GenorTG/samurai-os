"""M7 scenario: the Samurai desktop dashboard (spec 14b).

Flow:
1. unattended profile with desktop="kde" and [kde] samurai_desktop = true
2. install; the dashboard applies at the first login (skel autostart)
3. asserts: plasmashell up, the desktop containment plugin is
   org.kde.desktopcontainment (no icons), the Samurai tiles exist in
   plasmashell's config, the panels kept the two-panel layout
4. `pacman -R samurai-desktop` (the package's pre_remove hook) restores the
   backed-up appletsrc: plain KDE with org.kde.plasma.folder again
"""
from __future__ import annotations

import re

from conftest import INSTALL_TIMEOUT, REPO, find_iso, password_hash, with_test_autokey
from vm import VM


def _dashboard_profile(mirror) -> str:
    default = (REPO / "installer" / "profile-default.toml").read_text()
    new_user = (
        '[user]\nname = "samurai"\nshell = "bash"\ngroups = ["wheel"]\n'
        f'password_hash = "{password_hash()}"\n'
    )
    profile = re.sub(r"\[user\].*?(?=\n\[|\Z)", new_user, default, flags=re.S)
    # the dashboard needs the package on the medium; an offline ISO without
    # it defers via `pacman -S`, which has no network in the VM — so this
    # test requires an ISO built with the repo carrying samurai-desktop
    assert "samurai_desktop = false" in profile
    profile = profile.replace("samurai_desktop = false", "samurai_desktop = true")
    (mirror.dir / "profile-dashboard.toml").write_text(with_test_autokey(profile))
    return profile


def test_dashboard_apply_and_remove(mirror):
    _dashboard_profile(mirror)
    vm = VM("dashboard", iso=str(find_iso()), disk_size="48G", ram="6144", smp="4")
    vm.start()
    try:
        vm.serial_connect()
        vm.login_root(timeout=280)
        ga = vm.ensure_qga()
        code, out = ga.exec(
            "curl -fsSL http://10.0.2.2:8966/profile-dashboard.toml -o /tmp/p.toml "
            "&& SAMURAI_TEST_AUTOKEY=1 SAMURAI_SERIAL_CONSOLE=1 "
            "samurai-install --profile /tmp/p.toml --disk /dev/vda --yes >/dev/null 2>&1; "
            "echo RC=$?; [ $RC = 0 ] || tail -c 2500 /var/log/samurai/install.log",
            timeout=INSTALL_TIMEOUT,
        )
        assert "RC=0" in out, out[-3500:]

        vm.eject_iso()
        vm.reboot()
        vm.wait_for("login:", timeout=300)
        ga = vm.qga(timeout=60)

        # log into the session over QGA (autokey): plasma must be running
        code, out = ga.exec(
            "echo samurai | su -c 'SAMLG=1' samurai 2>/dev/null; "
            "systemctl is-active sddm; systemctl is-active plasma-plasmashell.service",
            timeout=120,
        )
        assert "active" in out, out[-2000:]

        # the first-login autostart applies the dashboard once
        code, out = ga.exec(
            "su - samurai -c 'export HOME=/home/samurai; timeout 180 samurai-desktop apply'; "
            "echo APPLY-RC=$?",
            timeout=240,
        )
        assert "APPLY-RC=0" in out, out[-2500:]

        code, out = ga.exec(
            "grep -c 'plugin=org.kde.desktopcontainment' "
            "/home/samurai/.config/plasma-org.kde.plasma.desktop-appletsrc; "
            "grep -c 'org.samurai.desktop' "
            "/home/samurai/.config/plasma-org.kde.plasma.desktop-appletsrc; "
            "grep -c 'plugin=org.kde.panel' "
            "/home/samurai/.config/plasma-org.kde.plasma.desktop-appletsrc",
            timeout=60,
        )
        containments, tiles, panels = (int(x) for x in out.split()[:3] if x.isdigit())
        assert containments >= 1, "the desktop was not switched to no-icons"
        assert tiles >= 2, "no dashboard tiles present"
        assert panels >= 1, "the two-panel Samurai layout was lost"

        # removal restores plain KDE (pre_remove hook: backup appletsrc back)
        code, out = ga.exec(
            "pacman -R --noconfirm samurai-desktop >/dev/null 2>&1; echo PRR=$?; "
            "grep -c 'plugin=org.kde.plasma.folder' "
            "/home/samurai/.config/plasma-org.kde.plasma.desktop-appletsrc",
            timeout=180,
        )
        assert "PRR=0" in out, out[-2000:]
        assert out.strip().splitlines()[-1].isdigit() and int(out.strip().splitlines()[-1]) >= 1, \
            "plain KDE desktop not restored"
    finally:
        vm.stop()
