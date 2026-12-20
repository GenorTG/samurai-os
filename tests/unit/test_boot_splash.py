"""Boot screen (live medium and installed system) and the network requirement of the
installers: static contracts and the shell blocks run against fakes. The behaviour on a
booted machine is tests/vm/test_boot_splash.py and test_installer_network.py."""
from __future__ import annotations

import importlib.machinery
import importlib.util
import os
import pathlib
import re
import shutil
import subprocess
import sys
import tomllib

import pytest

REPO = pathlib.Path(__file__).resolve().parents[2]
ISO = REPO / "iso"
THEME = REPO / "pkgbuilds" / "samurai-branding"
POSTINSTALL = (REPO / "installer" / "samurai-postinstall").read_text()
INSTALL = (REPO / "installer" / "samurai-install").read_text()
sys.path.insert(0, str(REPO / "installer" / "gui"))

from samurai_installer import model, system  # noqa: E402


def load(name: str, path: pathlib.Path):
    loader = importlib.machinery.SourceFileLoader(name, str(path))
    spec = importlib.util.spec_from_loader(name, loader)
    module = importlib.util.module_from_spec(spec)
    sys.modules[name] = module
    loader.exec_module(module)
    return module


planner = load("samurai_profile_plan_splash", REPO / "installer" / "samurai-profile-plan")


# ------------------------------------------------------------------ live medium menus
def menu_lines() -> list[tuple[str, str]]:
    """(where, kernel command line) of every entry that starts our kernel."""
    out = []
    for path in sorted((ISO / "efiboot" / "loader" / "entries").glob("*samurai*.conf")):
        out.append((path.name, re.search(r"(?m)^options\s+(.*)$", path.read_text()).group(1)))
    for path, prefix in ((ISO / "syslinux" / "archiso_sys-linux.cfg", r"APPEND "),
                         (ISO / "grub" / "grub.cfg", r"\s+linux /%INSTALL_DIR%\S+ "),
                         (ISO / "grub" / "loopback.cfg", r"\s+linux /%INSTALL_DIR%\S+ ")):
        for line in re.findall(rf"(?m)^{prefix}(.*)$", path.read_text()):
            out.append((path.name, line))
    return out


def test_every_menu_offers_the_boot_screen_and_a_way_to_see_the_messages():
    for name in ("01-samurai-linux.conf", "archiso_sys-linux.cfg", "grub.cfg", "loopback.cfg"):
        lines = [line.split() for where, line in menu_lines() if where == name]
        splash = [words for words in lines if "splash" in words]
        assert splash, name
        for words in splash:
            # a serial console on the command line turns the graphical splash off otherwise
            assert {"quiet", "plymouth.ignore-serial-consoles", "plymouth.use-simpledrm"} <= set(words), name
    verbose = [line.split() for _, line in menu_lines() if "plymouth.enable=0" in line.split()]
    assert len(verbose) >= 6      # systemd-boot (3), syslinux (2), grub (2) and loopback (2)
    for words in verbose:
        assert "splash" not in words and "quiet" not in words
    for where, line in menu_lines():
        assert ("splash" in line.split()) != ("plymouth.enable=0" in line.split()), (where, line)
        assert "%KERNEL_PARAMS%" in line, where


def test_the_screen_is_the_primary_console_on_the_live_medium():
    params = re.search(r'(?m)^kernel_params_x86_64="(.*)"$', (ISO / "profiledef.sh").read_text()).group(1)
    consoles = re.findall(r"console=(\S+)", params)
    # the LAST console= is /dev/console: boot status and errors must reach the monitor
    assert consoles == ["ttyS0,115200", "tty1"]


def test_live_initramfs_runs_plymouth_before_the_loading_messages():
    text = (ISO / "airootfs" / "etc" / "mkinitcpio.conf.d" / "archiso.conf").read_text()
    hooks = re.search(r"HOOKS=\((.*?)\)", text).group(1).split()
    assert hooks.index("udev") < hooks.index("plymouth") < hooks.index("archiso") < hooks.index("samurai-loading")
    for kind in ("hooks", "install"):
        assert (ISO / "airootfs" / "etc" / "initcpio" / kind / "samurai-loading").is_file()
    assert "plymouth" in (ISO / "packages.x86_64").read_text().split()


def test_a_failed_live_boot_is_never_left_behind_the_boot_screen():
    hook = (ISO / "airootfs" / "etc" / "initcpio" / "hooks" / "samurai-loading").read_text()
    body = hook[hook.index("launch_interactive_shell() {"):]
    assert body.index("plymouth --wait quit") < body.index("sh -i")


def test_the_theme_is_complete_and_selected_on_the_live_medium():
    assert "Theme=samurai" in (ISO / "airootfs" / "etc" / "plymouth" / "plymouthd.conf").read_text()
    theme = (THEME / "samurai.plymouth").read_text()
    assert "ModuleName=two-step" in theme and "ImageDir=/usr/share/plymouth/themes/samurai" in theme
    sources = re.search(r"(?ms)^source=\((.*?)\)", (THEME / "PKGBUILD").read_text()).group(1).split()
    images = {p.name for p in THEME.glob("*.png")}
    assert images <= set(sources) and "samurai.plymouth" in sources
    assert {"entry.png", "bullet.png", "lock.png", "watermark.png", "header-image.png",
            "throbber-0001.png"} <= images
    build = (REPO / "ci" / "build-iso.sh").read_text()
    assert "pkgbuilds/samurai-branding/samurai.plymouth" in build
    for path in [*(ISO / "efiboot").rglob("*.conf"), *(ISO / "syslinux").glob("*.cfg"),
                 *(ISO / "grub").glob("*.cfg")]:
        if "%SAMURAI_EDITION%" in path.read_text():
            assert path.parent.name in ("entries", "syslinux", "grub"), path   # covered by the sed


# ------------------------------------------------------------------ profile and planner
def profile(desktop: str = "kde", **boot) -> dict:
    data = tomllib.loads((REPO / "installer" / "profile-default.toml").read_text())
    data["packages"]["desktop"] = desktop
    data["boot"].pop("splash", None)
    data["boot"].update(boot)
    return data


@pytest.mark.parametrize("data, wanted", [
    (profile(splash=True), True),
    (profile(splash=False), False),
    (profile(), False),                      # saved profiles and `samurai adopt`: unchanged
    (profile(desktop="none", splash=True), False),
])
def test_the_planner_installs_the_boot_screen_only_when_asked_with_a_desktop(data, wanted):
    catalog = planner.load_catalog(str(REPO / "catalog"))
    names = {p["name"] for p in planner.build_plan(data, catalog)["packages"]}
    assert ({"plymouth", "samurai-branding"} <= names) is wanted
    assert ("plymouth" in names) is wanted


def test_the_release_default_and_the_offline_medium_include_it():
    assert tomllib.loads((REPO / "installer" / "profile-default.toml").read_text())["boot"]["splash"] is True
    closure = planner.offline_closure(planner.load_catalog(str(REPO / "catalog")))
    assert {"plymouth", "samurai-branding"} <= set(closure)


@pytest.mark.parametrize("changes, wanted", [
    ({}, True), ({"boot_splash": False}, False), ({"desktop": "none"}, False)])
def test_the_wizard_writes_the_choice_and_reads_it_back(changes, wanted):
    choices = model.Choices(disk="/dev/vda", username="alex", **changes)
    text = model.to_toml(choices)
    assert tomllib.loads(text)["boot"]["splash"] is wanted
    assert model.from_toml(text, model.Choices()).boot_splash is wanted


@pytest.mark.parametrize("value, ok", [("true", True), ("false", True), ('"yes"', False)])
def test_the_validator_accepts_only_a_boolean(tmp_path, value, ok):
    text = model.to_toml(model.Choices(disk="/dev/vda", username="alex", timezone="UTC"))
    path = tmp_path / "p.toml"
    path.write_text(text.replace("splash = true", f"splash = {value}"))
    done = subprocess.run([sys.executable, str(REPO / "installer" / "validate-profile.py"), str(path)],
                          capture_output=True, text=True, check=False)
    if ok and re.search("timezone|keyboard|locale", done.stderr):
        pytest.skip(f"host lacks the data file: {done.stderr.strip()}")
    assert (done.returncode == 0) is ok, done.stderr
    if not ok:
        assert "boot.splash" in done.stderr


# ------------------------------------------------------------------ installed system
def block(text: str, start: str, end: str) -> str:
    return text[text.index(start):text.index(end)]


def postinstall_keyboard_and_cmdline(tmp_path: pathlib.Path, keymap: str, splash: int,
                                     nvidia: str = "0", compiles: bool = True) -> tuple[str, str, str]:
    """Run postinstall's own keyboard and command line blocks against a fixed table."""
    table = tmp_path / "kbd-model-map"
    table.write_text("# consolelayout xlayout xmodel xvariant xoptions\n"
                     "de-latin1 de pc105 - terminate:ctrl_alt_bksp\n"
                     "ru us,ru pc105 , grp:shifts_toggle\n"
                     "dvorak us pc105 dvorak -\n")
    symbols = tmp_path / "symbols"
    symbols.mkdir(exist_ok=True)
    (symbols / "pl").write_text("")
    keyboard = block(POSTINSTALL, "### graphical keyboard layout ###", "### desktop (spec 14")
    keyboard = keyboard.replace("/usr/share/systemd/kbd-model-map", str(table)) \
        .replace("/usr/share/X11/xkb/symbols", str(symbols)) \
        .replace("/etc/vconsole.conf", str(tmp_path / "vconsole.conf"))
    cmdline = block(POSTINSTALL, "# KOPTS_SPLASH starts a normal entry", 'case "$BLDR" in\nlimine)')
    (tmp_path / "vconsole.conf").write_text(f"KEYMAP={keymap}\n")
    xkbcli = f"xkbcli() {{ return {0 if compiles else 1}; }}"
    script = (f"set -euo pipefail\nlog() {{ :; }}\n{xkbcli}\nKB={keymap}\nSPLASH={splash}\nNVIDIA={nvidia}\nESP_SHARED=0\nBLDR=limine\n"
              f"{keyboard}\nKOPTS='root=UUID=x rw'\n{cmdline}\n"
              'printf "%s\\n%s\\n" "$KOPTS" "$KOPTS_SPLASH"\n')
    out = subprocess.run(["bash", "-c", script], capture_output=True, text=True, check=True).stdout
    plain, with_splash = out.splitlines()[-2:]
    return (tmp_path / "vconsole.conf").read_text(), plain, with_splash


@pytest.mark.parametrize("keymap, lines", [
    ("de-latin1", ["XKBLAYOUT=de", "XKBMODEL=pc105", "XKBOPTIONS=terminate:ctrl_alt_bksp"]),
    ("pl", ["XKBLAYOUT=pl"]),                                    # not in the table
    ("dvorak", ["XKBLAYOUT=us", "XKBMODEL=pc105", "XKBVARIANT=dvorak"]),
    ("ru", ["XKBLAYOUT=us,ru", "XKBMODEL=pc105", "XKBVARIANT=,", "XKBOPTIONS=grp:shifts_toggle"]),
])
def test_the_passphrase_prompt_gets_the_chosen_layout(tmp_path, keymap, lines):
    conf, plain, splash = postinstall_keyboard_and_cmdline(tmp_path, keymap, splash=1)
    assert conf.splitlines() == [f"KEYMAP={keymap}", *lines]
    assert "plymouth.use-legacy-input" not in splash
    assert plain == "root=UUID=x rw"
    assert splash.split()[2:] == ["quiet", "splash", "loglevel=3", "rd.udev.log_level=3",
                                  "systemd.show_status=auto"]


def test_a_keymap_without_a_graphical_layout_is_read_through_the_console(tmp_path):
    conf, _, splash = postinstall_keyboard_and_cmdline(tmp_path, "oddmap", splash=1)
    assert conf == "KEYMAP=oddmap\n"
    assert "plymouth.use-legacy-input" in splash.split()


def test_a_layout_that_does_not_compile_is_read_through_the_console(tmp_path):
    conf, _, splash = postinstall_keyboard_and_cmdline(tmp_path, "de-latin1", splash=1, compiles=False)
    assert conf == "KEYMAP=de-latin1\n"
    assert "plymouth.use-legacy-input" in splash.split()


# ------------------------------------------------------------------ live initramfs hook
BUSYBOX = shutil.which("busybox")


def run_live_hook(tmp_path: pathlib.Path, body: str) -> str:
    """The live hook under busybox ash (what the initramfs runs), with a fake plymouth."""
    hook = (ISO / "airootfs" / "etc" / "initcpio" / "hooks" / "samurai-loading").read_text()
    hook = hook.replace("/run/archiso", f"{tmp_path}/run").replace("/dev/console", f"{tmp_path}/console")
    (tmp_path / "hook").write_text(hook)
    script = (f'set -u\nplymouth() {{ echo "$*" >>"{tmp_path}/said"; }}\n'
              'sh() { echo "SHELL $*"; }\narchisobasedir=arch; arch=x86_64\n'
              f'. "{tmp_path}/hook"\n{body}\n')
    (tmp_path / "console").write_text("")
    done = subprocess.run([BUSYBOX, "ash", "-c", script], capture_output=True, text=True,
                          check=True, timeout=60)
    return done.stdout


@pytest.mark.skipif(not BUSYBOX, reason="no busybox on this host")
def test_the_live_hook_reports_the_copy_to_memory(tmp_path):
    source = tmp_path / "run" / "bootmnt" / "arch" / "x86_64"
    source.mkdir(parents=True)
    (source / "airootfs.sfs").write_bytes(b"x" * 100_000)
    copy = tmp_path / "run" / "copytoram"
    copy.mkdir()
    run_live_hook(tmp_path, f"""run_hook
for size in 25000 75000 100000; do head -c $size /dev/zero >{copy}.part; mv {copy}.part {copy}/airootfs.sfs; sleep 2; done
run_latehook
[ -z "$_samurai_progress_pid" ]""")
    said = (tmp_path / "said").read_text()
    percents = [int(p) for p in re.findall(r"into memory: (\d+)%", said)]
    assert percents == [24, 74, 99], said
    assert said.index("Loading Samurai OS") < said.index("into memory") < said.index("Starting the live")


@pytest.mark.skipif(not BUSYBOX, reason="no busybox on this host")
def test_the_live_hook_uncovers_the_emergency_shell(tmp_path):
    out = run_live_hook(tmp_path, "run_hook\nlaunch_interactive_shell")
    assert "SHELL -i" in (out + (tmp_path / "console").read_text())
    assert "--wait quit" in (tmp_path / "said").read_text()


def test_nvidia_draws_on_the_firmware_framebuffer_and_no_splash_adds_nothing(tmp_path):
    assert "plymouth.use-simpledrm" in postinstall_keyboard_and_cmdline(tmp_path, "pl", 1, "1")[2]
    _, plain, splash = postinstall_keyboard_and_cmdline(tmp_path, "pl", splash=0)
    assert plain == splash == "root=UUID=x rw"


def test_normal_entries_get_the_boot_screen_fallback_entries_do_not():
    limine = block(POSTINSTALL, "bootloader: Limine", "grub)\n")
    normal, fallback = limine.split("for k in \"${KERNEL_ARR[@]}\"; do")[1:3]
    assert '"$KOPTS_SPLASH"' in normal and '"$KOPTS"' in fallback
    assert "initramfs-%s-fallback.img" in fallback
    systemd = block(POSTINSTALL, "bootloader: systemd-boot", "refind)\n")
    assert systemd.index('"$KOPTS_SPLASH"') < systemd.index('"$KOPTS"\n')
    # the hook is added before the final initramfs build
    assert POSTINSTALL.index("plymouth-set-default-theme samurai") < POSTINSTALL.index('mkinitcpio --preset "$k"')


def test_the_plymouth_hook_goes_before_encryption(tmp_path):
    sed = re.search(r"\|\| (sed -i '.*sd-vconsole.*') \"\$HOOKS_CONF\"", POSTINSTALL).group(1)
    for hooks in ("base systemd autodetect keyboard sd-vconsole sd-encrypt block filesystems fsck",
                  "base systemd autodetect keyboard sd-vconsole block filesystems fsck"):
        conf = tmp_path / "10-samurai.conf"
        conf.write_text(f"HOOKS=({hooks})\nMODULES=(vfat)\n")
        subprocess.run(["bash", "-c", f'{sed} "{conf}"'], check=True)
        words = re.search(r"HOOKS=\((.*)\)", conf.read_text()).group(1).split()
        assert words[words.index("sd-vconsole") + 1] == "plymouth"
        assert words.count("plymouth") == 1


# ------------------------------------------------------------------ network requirement
def network_functions(tmp_path: pathlib.Path, body: str, reachable: str = "", carried: bool = False) -> str:
    """Run samurai-install's network block with fake pacman-conf and curl."""
    fake = tmp_path / "bin"
    fake.mkdir(exist_ok=True)
    (fake / "pacman-conf").write_text("#!/bin/sh\necho https://one.test/core\necho https://two.test/core\n")
    (fake / "curl").write_text(f'#!/bin/sh\nfor a; do u=$a; done\necho "$u" >>"{tmp_path}/asked"\n'
                               f'case "$u" in *"{reachable or "nothing-answers"}"*) exit 0 ;; esac\nexit 7\n')
    for tool in fake.iterdir():
        tool.chmod(0o755)
    cache = tmp_path / "cache"
    cache.mkdir(exist_ok=True)
    if carried:
        (cache / "samurai-offline.db").write_text("")
    functions = block(INSTALL, "### Network requirement ###", "### Wizard input helpers") \
        .replace("OFFLINE_DIR=/usr/share/samurai/pkg-cache", f"OFFLINE_DIR={cache}")
    script = ('set -euo pipefail\nwarn_banner() { echo "WARN $*"; }\ndie() { echo "DIE $*"; exit 1; }\n'
              f"{functions}\n{body}\n")
    done = subprocess.run(["bash", "-c", script], capture_output=True, text=True, check=False,
                          env={**os.environ, "PATH": f"{fake}:{os.environ['PATH']}"}, input="q\n")
    return done.stdout


def test_a_package_server_must_answer(tmp_path):
    check = 'package_server_reachable "$M" && echo YES || echo NO'
    assert network_functions(tmp_path, f"M=auto; {check}").strip() == "NO"
    assert network_functions(tmp_path, f"M=auto; {check}", reachable="two.test").strip() == "YES"
    pinned = f"M=https://archive.test/2026/; {check}"
    assert network_functions(tmp_path, pinned, reachable="two.test").strip() == "NO"
    assert network_functions(tmp_path, pinned, reachable="archive.test").strip() == "YES"
    assert "https://archive.test/2026/core/os/x86_64/core.db" in (tmp_path / "asked").read_text()


@pytest.mark.parametrize("desktop, mirror, carried, wanted", [
    ("kde", "auto", True, "YES"), ("none", "auto", True, "YES"), ("kde", "auto", False, "NO"),
    ("gnome", "auto", True, "NO"), ("none", "https://a.test", True, "NO")])
def test_what_the_medium_carries(tmp_path, desktop, mirror, carried, wanted):
    out = network_functions(tmp_path, f"medium_carries {desktop} {mirror} && echo YES || echo NO",
                            carried=carried)
    assert out.strip() == wanted


def test_the_attended_installer_asks_before_the_questions(tmp_path):
    out = network_functions(tmp_path, "wait_for_network")
    assert "online edition" in out and "nothing was changed" in out
    assert "yes" in network_functions(tmp_path, "wait_for_network", reachable="one.test")
    assert network_functions(tmp_path, "wait_for_network", carried=True) == ""


def test_the_network_is_checked_before_the_disk_is_touched():
    check = INSTALL.index('if ! medium_carries "$DESKTOP" "$ARCH_MIRROR"')
    assert check < INSTALL.index('read -r -p "Proceed?') < INSTALL.index('"$DISKTOOL" apply "$PROFILE"')


@pytest.mark.parametrize("nmcli, route, state", [
    ("full\n", "", "online"), ("limited\n", "default via x", "limited"),
    ("portal\n", "default via x", "portal"), ("none\n", "default via x", "offline"),
    ("unknown\n", "default via x", "online"), ("", "", "offline")])
def test_network_states(monkeypatch, nmcli, route, state):
    monkeypatch.setattr(system, "run", lambda argv, timeout=15.0: nmcli if argv[0] == "nmcli" else route)
    assert system.network_state() == state
