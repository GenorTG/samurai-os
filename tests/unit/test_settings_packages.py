"""Settings packages: KDE defaults tool, panel layout script, checksums, pinned keys."""
from __future__ import annotations

import configparser
import json
import tomllib
import re
import shutil
import subprocess

import pytest

from conftest import REPO, load_script

KDE = REPO / "pkgbuilds" / "samurai-settings-kde"
CHAOTIC_FPR = "EF925EA60F33D0CB85C44AD13056513887B78AEB"


@pytest.fixture(scope="module")
def defaults():
    return load_script(KDE / "samurai-kde-defaults", "samurai_kde_defaults")


@pytest.fixture(scope="module")
def layout():
    return load_script(KDE / "samurai-plasma-layout", "samurai_plasma_layout")


def ini(path):
    parser = configparser.RawConfigParser(strict=True)
    parser.optionxform = str
    parser.read(path)
    return parser


def test_apply_writes_spec_defaults(defaults, tmp_path):
    assert defaults.main(["apply", "--root", str(tmp_path)]) == 0
    kwin = ini(tmp_path / "etc/xdg/kwinrc")
    for effect in ("blur", "wobblywindows", "magiclamp", "squash", "maximize", "dimscreen", "logout"):
        assert kwin["Plugins"][f"{effect}Enabled"] == "false", effect
    assert "overviewEnabled" not in kwin["Plugins"]
    globals_ = ini(tmp_path / "etc/xdg/kdeglobals")
    assert globals_["KDE"]["AnimationDurationFactor"] == "0"
    assert globals_["KDE"]["LookAndFeelPackage"] == "org.samurai.desktop"
    assert ini(tmp_path / "etc/xdg/baloofilerc")["General"]["only basic indexing"] == "true"
    assert ini(tmp_path / "etc/xdg/konsolerc")["Desktop Entry"]["DefaultProfile"] == "Samurai.profile"


def test_theme_has_one_source_in_the_system_layer():
    """KDE reads LookAndFeelPackage from [KDE]; a copy under [General] is ignored
    and the desktop came up light (2026-11-26). Only /etc/xdg carries the theme."""
    assert "etc/skel/.config/kdeglobals" not in (KDE / "PKGBUILD").read_text()
    postinstall = (REPO / "installer" / "samurai-postinstall").read_text()
    assert "skel/.config/kdeglobals" not in postinstall


def test_toggle_off_restores_kde_defaults_and_keeps_other_keys(defaults, tmp_path):
    kwinrc = tmp_path / "etc/xdg/kwinrc"
    kwinrc.parent.mkdir(parents=True)
    kwinrc.write_text("# admin file\n[Windows]\nBorderlessMaximizedWindows=true\n\n[Plugins]\nshakecursorEnabled=false\n")
    defaults.main(["apply", "--root", str(tmp_path)])
    defaults.main(["apply", "--root", str(tmp_path), "--effects", "default", "--widgets", "off"])
    text = kwinrc.read_text()
    assert "# admin file" in text and "BorderlessMaximizedWindows=true" in text
    assert "shakecursorEnabled=false" in text and "blurEnabled" not in text
    assert "AnimationDurationFactor" not in (tmp_path / "etc/xdg/kdeglobals").read_text()
    # the choice is remembered: a package upgrade re-applies it
    defaults.main(["apply", "--root", str(tmp_path)])
    assert "blurEnabled" not in kwinrc.read_text()
    state = defaults.load_state(tmp_path)
    assert state == {"theme": "breeze", "reduced_effects": False, "monitor_widgets": False}


def test_apply_is_idempotent(defaults, tmp_path):
    defaults.main(["apply", "--root", str(tmp_path)])
    before = {p: p.read_text() for p in (tmp_path / "etc").rglob("*") if p.is_file()}
    defaults.main(["apply", "--root", str(tmp_path)])
    assert before == {p: p.read_text() for p in (tmp_path / "etc").rglob("*") if p.is_file()}


def test_bad_state_is_refused(defaults, tmp_path):
    state = tmp_path / "etc/samurai/kde.toml"
    state.parent.mkdir(parents=True)
    state.write_text('theme = "otto"\n')
    with pytest.raises(SystemExit):
        defaults.main(["status", "--root", str(tmp_path)])


def test_sensor_and_socket_parsing(layout):
    sensors = "cpu/all/usage  CPU\ngpu/gpu1/usage Usage\ngpu/gpu0/usage Usage\ngpu/gpu0/temperature T\ngpu/all/usage All\n"
    assert layout.parse_gpus(sensors) == ["gpu0", "gpu1"]
    assert layout.parse_gpus("") == []
    assert layout.count_sockets("# comment\n0\n0\n1\n1\n") == 2
    assert layout.count_sockets("") == 1


def test_widgets_one_per_device(layout):
    widgets = layout.monitors(["gpu0", "gpu1"], 1)
    assert [w["title"] for w in widgets] == ["CPU", "GPU0", "GPU1"]
    assert widgets[0]["sensors"] == ["cpu/all/usage", "cpu/all/averageFrequency", "cpu/all/averageTemperature"]
    assert widgets[2]["sensors"] == ["gpu/gpu1/usage", "gpu/gpu1/temperature"]
    assert widgets[2]["labels"] == {"gpu/gpu1/usage": "GPU1", "gpu/gpu1/temperature": "T"}


def test_layout_script_matches_spec(layout):
    script = layout.layout_script(layout.monitors([], 1))
    top, bottom = script.split("var bottom = new Panel;")
    for widget in ("kickoff", "pager", "systemtray", "digitalclock", "showdesktop", "systemmonitor"):
        assert f"org.kde.plasma.{widget}" in top, widget
    assert "taskmanager" not in top
    assert re.findall(r'addWidget\("([^"]+)"\)', bottom) == ["org.kde.plasma.taskmanager"]
    assert 'writeConfig("groupingStrategy", 0)' in bottom and 'lengthMode = "fill"' in bottom
    assert "systemmonitor" not in layout.layout_script([]).split("var monitors = []")[0]
    node = shutil.which("node")
    if node:   # syntax check of the generated JavaScript
        subprocess.run([node, "--check", "-"], input=script, text=True, check=True)


def test_samurai_login_screen_and_wallpaper_are_wired(defaults, layout, tmp_path):
    pkgbuild = (KDE / "PKGBUILD").read_text()
    conf = (KDE / "zz-samurai.conf").read_text()
    assert "Current=samurai" in conf
    # an X11 greeter dies on Xorg 26.1 with legacy NVIDIA drivers (2026-12-20)
    assert "DisplayServer=wayland" in conf and "CompositorCommand=kwin_wayland" in conf
    # sddm reads this directory alphabetically; its default.conf empties Current= (2026-12-03)
    assert "zz-samurai.conf" > "default.conf" and "sddm.conf.d/zz-samurai.conf" in pkgbuild
    for name in ("sddm-Main.qml", "sddm-metadata.desktop", "background.png", "logo.png", "wallpaper.jpg"):
        assert (KDE / name).is_file() and name in pkgbuild, name
    defaults.main(["apply", "--root", str(tmp_path)])
    lock = (tmp_path / "etc/xdg/kscreenlockerrc").read_text()
    assert "[Greeter][Wallpaper][org.kde.image][General]\nImage=file:///usr/share/wallpapers/Samurai/" in lock
    assert "usr/share/wallpapers/Samurai" in pkgbuild
    assert "wallpaperPlugin" in layout.build_script(True)
    assert "wallpaperPlugin" not in layout.build_script(False)


def test_exe_files_open_with_wine():
    wine = REPO / "pkgbuilds" / "samurai-wine"
    claimed = set(re.search(r"(?m)^MimeType=(.*);$", (wine / "samurai-wine.desktop").read_text()).group(1).split(";"))
    defaults = ini(wine / "mimeapps.list")["Default Applications"]
    assert set(defaults) == claimed
    assert "application/vnd.microsoft.portable-executable" in claimed   # what *.exe is typed as today
    assert set(defaults.values()) == {"samurai-wine.desktop"}


def test_local_source_checksums_are_current():
    result = subprocess.run(["python3", str(REPO / "ci" / "update-pkg-sums.py"), "--check"],
                            capture_output=True, text=True)
    assert result.returncode == 0, result.stdout + result.stderr


def test_every_package_ships_the_license():
    for pkgbuild in (REPO / "pkgbuilds").glob("*/PKGBUILD"):
        text = pkgbuild.read_text()
        assert "usr/share/licenses/$pkgname" in text, pkgbuild.parent.name
        assert re.search(r"(?m)^pkgrel=\d+$", text) and "epoch=" not in text, pkgbuild.parent.name


def test_downloaded_sources_are_pinned():
    """A repackaged upstream binary never skips verification."""
    for pkgbuild in (REPO / "pkgbuilds").glob("*/PKGBUILD"):
        text = pkgbuild.read_text()
        assert "'SKIP'" not in text and "(SKIP)" not in text, pkgbuild.parent.name


def test_chaotic_key_is_pinned_everywhere():
    for path in ("ci/chaotic-bootstrap.sh", "installer/samurai-postinstall"):
        assert CHAOTIC_FPR in (REPO / path).read_text(), path
    target = (REPO / "installer" / "pacman.conf.target").read_text()
    block = target.split("[chaotic-aur]\n", 1)[1]
    assert block.startswith("SigLevel = Required DatabaseOptional\nInclude = /etc/pacman.d/chaotic-mirrorlist")


@pytest.mark.skipif(shutil.which("gpg") is None, reason="gpg not installed")
def test_vendored_chaotic_key_is_the_pinned_one():
    key = REPO / "iso" / "airootfs" / "usr" / "share" / "samurai" / "chaotic-key.asc"
    out = subprocess.run(["gpg", "--batch", "--show-keys", "--with-colons", str(key)],
                         capture_output=True, text=True, check=True).stdout.splitlines()
    primaries = [i for i, line in enumerate(out) if line.startswith("pub:")]
    assert len(primaries) == 1
    fpr = next(line for line in out[primaries[0]:] if line.startswith("fpr:")).split(":")[9]
    assert fpr == CHAOTIC_FPR


def test_terminal_greeting_and_prompt_are_shipped():
    shell = REPO / "pkgbuilds" / "samurai-settings-shell"
    pkgbuild = (shell / "PKGBUILD").read_text()
    for name in ("samurai-greet", "fish_greeting.fish", "fastfetch.jsonc", "starship.toml", "logo.ans"):
        assert (shell / name).is_file() and name in pkgbuild, name
    assert "vendor_functions.d/fish_greeting.fish" in pkgbuild     # a user's own function wins
    assert "set -g fish_greeting" not in (shell / "samurai.fish").read_text()
    for rc in ("samurai.fish", "samurai.bash"):
        assert ".config/starship.toml" in (shell / rc).read_text(), rc
    json.loads((shell / "fastfetch.jsonc").read_text())
    tomllib.loads((shell / "starship.toml").read_text())
    assert "ColorScheme=Samurai" in (KDE / "Samurai.profile").read_text()


def test_global_theme_is_complete():
    pkgbuild = (KDE / "PKGBUILD").read_text()
    defaults = (KDE / "lnf-defaults").read_text()
    assert "ColorScheme=Samurai" in defaults and "Theme=org.samurai.desktop" in defaults
    colors = ini(KDE / "Samurai.colors")
    assert colors["General"]["ColorScheme"] == "Samurai"
    assert colors["Colors:Selection"]["BackgroundNormal"] == "240,106,79"
    json.loads((KDE / "lnf-metadata.json").read_text())
    for name in ("Samurai.colors", "lnf-defaults", "lnf-Splash.qml", "samurai-theme-once"):
        assert name in pkgbuild, name


@pytest.mark.parametrize("answer,changed,asked_again", [(0, True, False), (1, False, False), (134, False, True)])
def test_wallpaper_changes_only_after_a_yes(tmp_path, answer, changed, asked_again):
    log = tmp_path / "log"
    bin_dir = tmp_path / "bin"
    bin_dir.mkdir()
    for name, code in (("kreadconfig6", 0), ("plasma-apply-lookandfeel", 0), ("plasma-apply-colorscheme", 0),
                       ("plasma-apply-wallpaperimage", 0), ("kdialog", answer)):
        shim = bin_dir / name
        shim.write_text(f"#!/bin/sh\necho {name} >> {log}\nexit {code}\n")
        shim.chmod(0o755)
    env = {"PATH": f"{bin_dir}:/usr/bin:/bin", "HOME": str(tmp_path)}
    for _ in range(2):
        subprocess.run(["sh", str(KDE / "samurai-theme-once")], env=env, check=False)
    calls = log.read_text().split()
    assert ("plasma-apply-wallpaperimage" in calls) is changed
    assert calls.count("kdialog") == (2 if asked_again else 1)
    assert calls.count("plasma-apply-lookandfeel") == 1
    assert "[Wallpaper]" not in (KDE / "lnf-defaults").read_text()   # the theme alone never changes it


def test_a_new_user_is_not_asked(tmp_path):
    autostart = tmp_path / ".config" / "autostart"
    autostart.mkdir(parents=True)
    (autostart / "samurai-plasma-layout.desktop").write_text("")
    bin_dir = tmp_path / "bin"
    bin_dir.mkdir()
    for name in ("kreadconfig6", "plasma-apply-lookandfeel", "plasma-apply-colorscheme", "kdialog"):
        (bin_dir / name).write_text(f"#!/bin/sh\necho {name} >> {tmp_path}/log\n")
        (bin_dir / name).chmod(0o755)
    subprocess.run(["sh", str(KDE / "samurai-theme-once")], check=True,
                   env={"PATH": f"{bin_dir}:/usr/bin:/bin", "HOME": str(tmp_path)})
    assert "kdialog" not in (tmp_path / "log").read_text()


def _contrast(a: str, b: str) -> float:
    def lum(rgb):
        channels = [int(c) / 255 for c in rgb.split(",")]
        r, g, b_ = [c / 12.92 if c <= 0.04045 else ((c + 0.055) / 1.055) ** 2.4 for c in channels]
        return 0.2126 * r + 0.7152 * g + 0.0722 * b_
    low, high = sorted((lum(a), lum(b)))
    return (high + 0.05) / (low + 0.05)


@pytest.mark.parametrize("name,floor", [("Samurai", 3.3), ("SamuraiLight", 4.5)])
def test_both_schemes_are_readable(name, floor):
    # the dark floor is low for Breeze's own red on the dark surfaces, unchanged here
    colors = ini(KDE / f"{name}.colors")
    assert colors["General"]["ColorScheme"] == name
    for group, keys in colors.items():
        if not group.startswith("Colors:"):
            continue
        for background in ("BackgroundNormal", "BackgroundAlternate"):
            # alternates of buttons and selections are tints behind plain text only
            roles = ["ForegroundNormal"]
            if background == "BackgroundNormal" and group != "Colors:Selection":
                roles += ["ForegroundInactive", "ForegroundLink", "ForegroundPositive", "ForegroundNegative"]
            if background == "BackgroundAlternate" and group in ("Colors:Button", "Colors:Selection", "Colors:Complementary"):
                continue
            for role in roles:
                ratio = _contrast(keys[role], keys[background])
                assert ratio >= floor, (name, group, role, background, round(ratio, 2))


def test_light_theme_is_complete_and_dark_stays_default():
    pkgbuild = (KDE / "PKGBUILD").read_text()
    light = (KDE / "lnf-light-defaults").read_text()
    assert "ColorScheme=SamuraiLight" in light and "Theme=breeze\n" in light
    assert json.loads((KDE / "lnf-light-metadata.json").read_text())["KPlugin"]["Id"] == "org.samurai.desktop.light"
    for name in ("SamuraiLight.colors", "SamuraiLight.colorscheme", "lnf-light-defaults", "lnf-light-metadata.json"):
        assert name in pkgbuild, name
    assert '"org.samurai.desktop"}' in (KDE / "samurai-kde-defaults").read_text()


@pytest.mark.parametrize("own,dark_after_light", [(None, None), ("mine\n", "mine\n")])
def test_konsole_follows_the_scheme_without_touching_a_users_file(tmp_path, own, dark_after_light):
    theme_sh = REPO / "dashboard" / "plasmoid" / "contents" / "code" / "theme.sh"
    config = tmp_path / ".config"
    config.mkdir()
    target = tmp_path / ".local/share/konsole/Samurai.colorscheme"
    if own:
        target.parent.mkdir(parents=True)
        target.write_text(own)
    shim = tmp_path / "gsettings"
    shim.write_text("#!/bin/sh\n")
    shim.chmod(0o755)
    env = {"PATH": f"{tmp_path}:/usr/bin:/bin", "HOME": str(tmp_path),
           "SAMURAI_KONSOLE_LIGHT": str(KDE / "SamuraiLight.colorscheme")}
    for scheme, expected in (("SamuraiLight", own or (KDE / "SamuraiLight.colorscheme").read_text()),
                             ("Samurai", dark_after_light)):
        (config / "kdeglobals").write_text((KDE / f"{scheme}.colors").read_text())
        subprocess.run(["sh", str(theme_sh), "colors"], env=env, check=True, capture_output=True)
        assert (target.read_text() if target.exists() else None) == expected
