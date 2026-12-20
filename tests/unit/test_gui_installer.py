"""Graphical installer (installer/gui): the profile it writes, the facts it parses, the
progress markers it relies on and the root helper's request handling. No Qt needed."""
from __future__ import annotations

import importlib.machinery
import importlib.util
import json
import pathlib
import shutil
import stat
import subprocess
import sys
import threading
import tomllib

import pytest

REPO = pathlib.Path(__file__).resolve().parents[2]
GUI = REPO / "installer" / "gui"
sys.path.insert(0, str(GUI))

from samurai_installer import engine, model, progress, system  # noqa: E402

TOOLS = engine.Tools.from_checkout(REPO)


def load_helper():
    path = str(GUI / "samurai-installer-helper")
    loader = importlib.machinery.SourceFileLoader("samurai_installer_helper", path)
    spec = importlib.util.spec_from_loader(loader.name, loader)
    module = importlib.util.module_from_spec(spec)
    loader.exec_module(module)
    return module


helper = load_helper()


def choices(**changes) -> model.Choices:
    base = model.Choices(disk="/dev/vda", username="alex", timezone="UTC")
    for key, value in changes.items():
        assert key in model.field_names()
        setattr(base, key, value)
    return base


# ------------------------------------------------------------------ profile
@pytest.mark.parametrize("changes", [
    {},
    {"encryption": False},
    {"desktop": "none", "gaming_enabled": True},
    {"desktop": "gnome"},
    {"gaming_enabled": False},
    {"python": ["3.13", "3.10"], "conda": "none", "docker": "rootless", "ollama": True},
    {"ai_clis": ["aider"], "browsers": ["brave", "firefox"], "apps": ["vlc"]},
    {"kernels": ["linux"], "default_kernel": "linux", "bootloader": "grub", "firewall": "ufw",
     "reverse_proxy": "caddy", "ssh_server": True, "tailscale": False, "nvidia": "no"},
])
def test_every_wizard_profile_passes_the_validator(changes):
    reason = engine.validate(TOOLS, model.to_toml(choices(**changes), "$6$abc$" + "a" * 86))
    if reason.startswith(("unknown timezone", "keyboard layout", "locale ")):
        pytest.skip(f"host lacks the data file: {reason}")
    assert reason == ""


def test_profile_writes_every_section_and_the_default_kernel_first():
    profile = tomllib.loads(model.to_toml(choices(default_kernel="linux-zen")))
    assert profile["boot"]["kernels"] == ["linux-zen", "linux-cachyos"]
    assert set(profile) == {"version", "system", "disk", "boot", "user", "packages", "kde",
                            "gaming", "development", "network", "security", "hardware", "repos"}
    assert profile["disk"]["auto_unlock_keyfile"] is False
    assert "password_hash" not in profile["user"]


def test_no_desktop_drops_desktop_only_choices():
    profile = tomllib.loads(model.to_toml(choices(desktop="none")))
    assert "kde" not in profile
    assert profile["packages"]["browsers"] == []
    assert profile["gaming"] == {"enabled": False}


@pytest.mark.parametrize("evil", ['a"\n[user]\nname = "root', "x\\", "tab\there", "del\x7f",
                                  "zażółć"])
def test_toml_strings_cannot_break_out(evil):
    profile = tomllib.loads(model.to_toml(choices(hostname=evil)))
    assert profile["system"]["hostname"] == evil
    assert profile["user"]["name"] == "alex"


def test_saved_profile_loads_back_without_the_disk():
    original = choices(bootloader="systemd-boot", gaming_enabled=False, python=["3.12"],
                       kernels=["linux", "linux-lts"], default_kernel="linux-lts", apps=["vlc"])
    loaded = model.from_toml(model.to_toml(original), model.Choices())
    assert loaded.disk == ""
    assert model.to_toml(loaded) == model.to_toml(model.Choices(
        **{**original.as_dict(), "disk": ""}))


def test_loading_keeps_what_no_page_edits():
    original = choices(install=["samurai-keyring", "htop"],
                       arch_mirror="https://archive.archlinux.org/repos/2026/08/15")
    loaded = tomllib.loads(model.to_toml(model.from_toml(model.to_toml(original))))
    assert loaded["packages"]["install"] == ["samurai-keyring", "htop"]
    assert loaded["repos"]["arch_mirror"] == original.arch_mirror


def test_password_is_hashed_on_stdin():
    value = engine.hash_password(TOOLS, "correct horse")
    assert value.startswith("$6$") and "correct" not in value


def test_saved_files_are_private(tmp_path):
    target = tmp_path / "p.toml"
    target.write_text("old")
    target.chmod(0o644)
    engine.write_private(target, "version = 1\n")
    assert stat.S_IMODE(target.stat().st_mode) == 0o600
    assert list(tmp_path.iterdir()) == [target]


@pytest.mark.parametrize("value, ok", [("alex", True), ("Alex", False), ("root", False),
                                       ("live", False), ("-x", False), ("", False)])
def test_username_check(value, ok):
    assert (model.username_error(value) == "") is ok


def test_secret_check():
    assert model.secret_error("short", "short", "Passphrase", 8)
    assert model.secret_error("long enough", "different!!", "Passphrase", 8)
    assert model.secret_error("line\nbreak!!", "line\nbreak!!", "Passphrase", 8)
    assert model.secret_error(" spaces kept ", " spaces kept ", "Passphrase", 8) == ""


# ------------------------------------------------------------------ machine facts
def lsblk(*devices) -> str:
    return json.dumps({"blockdevices": list(devices)})


def disk(name, size=64 * system.GIB, **extra):
    return {"name": name, "path": f"/dev/{name}", "size": size, "type": "disk", "ro": False,
            "rm": False, "mountpoints": [None], **extra}


def test_disks_block_the_live_medium_busy_and_small_disks():
    stick = disk("sdb", children=[{"name": "sdb1", "path": "/dev/sdb1", "size": 5,
                                   "type": "part", "mountpoints": [None]}])
    busy = disk("sdc", children=[{"name": "sdc1", "size": 5, "type": "part",
                                  "mountpoints": ["/mnt/x"]}])
    found = {d.path: d for d in system.parse_disks(lsblk(
        disk("vda"), stick, busy, disk("sdd", size=8 * system.GIB), disk("zram0"),
        {"name": "sr0", "type": "rom", "size": 100}), live_source="/dev/sdb1")}
    assert set(found) == {"/dev/vda", "/dev/sdb", "/dev/sdc", "/dev/sdd"}
    assert found["/dev/vda"].blocked == ""
    assert "booted" in found["/dev/sdb"].blocked
    assert "mounted" in found["/dev/sdc"].blocked
    assert "small" in found["/dev/sdd"].blocked.lower()


def test_garbage_lsblk_output_means_no_disks():
    assert system.parse_disks("") == [] == system.parse_disks("{}")


def test_gpus_locales_keymaps_parsing():
    line = ('0000:01:00.0 "VGA compatible controller [0300]" "NVIDIA Corporation [10de]" '
            '"GA102 [2204]" -r a1 "X [1043]" "Y [87b3]"')
    assert system.parse_gpus(line)[0]["nvidia"] is True
    assert system.parse_gpus('00:1f.0 "ISA bridge [0601]" "Intel [8086]" "x [1]"') == []
    assert system.parse_locales("#en_US.UTF-8 UTF-8  \n# comment line here\n"
                                "#sr_RS@latin UTF-8\npl_PL.UTF-8 UTF-8\n#en_US ISO-8859-1\n"
                                ) == ["en_US.UTF-8", "pl_PL.UTF-8"]
    assert system.parse_xkb_map("# h\npl2\tpl\tpc105\t-\tx\nuk gb pc105 - x\n")["uk"] == ("gb", "")


# ------------------------------------------------------------------ progress
def test_every_progress_marker_is_printed_by_the_engine():
    sources = "".join((REPO / "installer" / name).read_text() for name in
                      ("samurai-install", "samurai-postinstall",
                       "disk/samurai_disk/execute.py"))
    missing = [s.marker for s in progress.STAGES if s.marker not in sources]
    assert missing == []
    assert [s.percent for s in progress.STAGES] == sorted(s.percent for s in progress.STAGES)


def test_progress_moves_forward_and_keeps_the_first_error():
    p = progress.Progress()
    assert p.feed("2026 partitioning /dev/vda")
    assert p.feed("2026 identity: hostname=x")
    assert not p.feed("2026 partitioning /dev/vda")
    assert p.percent == 42
    p.feed("2026 FATAL: base install failed")
    p.feed("FATAL: later")
    assert p.error == "base install failed"


# ------------------------------------------------------------------ root helper
def test_progress_says_when_it_waits_for_the_network():
    state = progress.Progress()
    state.feed("2026-12-01 samurai-install: installing base system")
    assert state.feed("samurai-fetch: waiting for network: no connection while downloading x")
    assert state.waiting and state.label == "Installing the base system"
    assert not state.feed("samurai-fetch: waiting for network: still offline after 30 s")
    assert state.feed("samurai-fetch: network is back after 41 s, continuing")
    assert not state.waiting
    state.feed("samurai-fetch: waiting for network: no connection")
    assert state.feed("samurai-fetch: giving up: no network for 900 s.") and not state.waiting


def test_progress_markers_match_the_downloader():
    fetcher = (REPO / "installer" / "samurai-fetch").read_text()
    for marker in (progress.OFFLINE_MARKER, *progress.ONLINE_MARKERS):
        assert marker.removeprefix("samurai-fetch: ") in fetcher
    assert 'PREFIX = "samurai-fetch: "' in fetcher


def test_progress_pauses_until_answered():
    state = progress.Progress()
    assert state.feed("samurai-fetch: paused: no network for 900 s. Nothing downloaded so far is lost.")
    assert state.paused.startswith("no network for 900 s") and not state.waiting
    assert state.feed("samurai-fetch: continuing: retrying the download") and not state.paused
    state.feed("samurai-fetch: paused: x")
    assert state.feed("samurai-fetch: aborting: the installation was stopped") and not state.paused
    fetcher = (REPO / "installer" / "samurai-fetch").read_text()
    for marker in (progress.PAUSE_MARKER, *progress.RESUME_MARKERS):
        assert marker.removeprefix("samurai-fetch: ").strip() in fetcher


def test_helper_relays_only_known_answers(tmp_path):
    answer = tmp_path / "answer" / "answer"
    seen = []

    class Stream:
        lines = [b"retry\n", b"rm -rf /\n", b""]

        def readline(self, _limit):
            if answer.exists():
                seen.append(answer.read_text())
            return self.lines.pop(0)

    helper.relay_answers(Stream(), answer)
    assert seen == ["retry\n", "retry\n"]          # the junk line changed nothing
    assert answer.read_text() == "abort\n"          # the wizard went away
    assert stat.S_IMODE(answer.stat().st_mode) == 0o600
    assert helper.ENVIRONMENT["SAMURAI_INSTALL_ASK"] == "1"
    assert str(helper.ANSWER) == "/run/samurai-install/answer/answer"
    assert 'ANSWER_DIR=$RUNDIR/answer' in (REPO / "installer" / "samurai-install").read_text()


def test_helper_exits_cleanly_while_its_stdin_stays_open(tmp_path):
    """The wizard keeps the channel open for answers: the helper must still end normally."""
    script = tmp_path / "run.py"
    script.write_text(
        "import importlib.machinery, importlib.util, pathlib, sys, threading\n"
        f"loader = importlib.machinery.SourceFileLoader('h', {str(GUI / 'samurai-installer-helper')!r})\n"
        "h = importlib.util.module_from_spec(importlib.util.spec_from_loader('h', loader))\n"
        "sys.modules['h'] = h; loader.exec_module(h)\n"
        "stdin = open(0, 'rb', buffering=0, closefd=False)\n"
        "stdin.readline(100)\n"
        f"threading.Thread(target=h.relay_answers, args=(stdin, pathlib.Path({str(tmp_path / 'a' / 'a')!r})),"
        " daemon=True).start()\n"
        "import time; time.sleep(0.3); sys.exit(0)\n")
    process = subprocess.Popen([sys.executable, "-B", str(script)], stdin=subprocess.PIPE,
                               stderr=subprocess.PIPE)
    process.stdin.write(b"{}\n")
    process.stdin.flush()
    assert process.wait(timeout=30) == 0, process.stderr.read()
    process.stdin.close()


def test_the_answer_channel_is_decided_outside_a_subshell():
    driver = (REPO / "installer" / "samurai-install").read_text()
    assert "$(ask_channel)" not in driver and "ASK_CHANNEL='tty'" in driver


@pytest.mark.parametrize("ask", ["0", "1"])
def test_the_engine_starts(tmp_path, ask):
    """Executes the top of samurai-install under `set -u` (a variable used before it was
    defined passed every syntax check and killed the install at once, 2026-12-01)."""
    script = (REPO / "installer" / "samurai-install").read_text()
    for old, new in (("LOG=/var/log/samurai/install.log", f"LOG={tmp_path}/install.log"),
                     ("RUNDIR=/run/samurai-install ", f"RUNDIR={tmp_path}/run "),
                     ("mkdir -p /var/log/samurai\n", "")):
        assert script.count(old) == 1, old
        script = script.replace(old, new)
    path = tmp_path / "samurai-install"
    path.write_text(script)
    done = subprocess.run(["bash", str(path), "--profile", str(tmp_path / "missing.toml"), "--yes"],
                          capture_output=True, text=True, timeout=30, check=False,
                          env={"PATH": "/usr/bin:/bin", "SAMURAI_INSTALL_ASK": ask})
    assert done.returncode == 1 and "profile not found" in done.stderr, done.stderr
    assert "unbound variable" not in done.stderr
    assert (tmp_path / "run" / "answer").is_dir()


def request(profile="[disk]\nencryption = true\n", passphrase="long enough") -> str:
    return json.dumps({"profile": profile, "passphrase": passphrase})


def test_helper_accepts_a_good_request():
    assert helper.parse_request(request())[1] == "long enough"
    assert helper.parse_request(request("[disk]\nencryption = false\n", ""))[1] == ""


@pytest.mark.parametrize("raw", [
    "not json", "[]", json.dumps({"profile": "x"}),
    json.dumps({"profile": "", "passphrase": "long enough", "argv": ["sh"]}),
    request(passphrase="short"), request(passphrase="two\nlines-here"),
    request("[disk]\nencryption = false\n", "unexpected passphrase"),
    request(profile="x" * (300 * 1024)),
])
def test_helper_refuses(raw):
    with pytest.raises((ValueError, tomllib.TOMLDecodeError)):
        helper.parse_request(raw)


def test_helper_feeds_the_passphrase_on_stdin_and_follows_the_log(tmp_path, capsys):
    log = tmp_path / "install.log"
    log.write_text("old run\n")
    backend = tmp_path / "backend"
    backend.write_text(
        "#!/usr/bin/env bash\nset -eu\n[ \"$1 $3\" = '--profile --yes' ]\n"
        "IFS= read -r a; IFS= read -r b; [ \"$a\" = \"$b\" ]\n"
        f"echo \"partitioning /dev/vda\" >> {log}\n"
        f"printf '%s' \"$a\" > {tmp_path}/seen\n"
        "echo done-on-stdout\necho umask=$(umask)\n! env | grep -q 'two  words'\nexit 3\n")
    backend.chmod(0o755)
    status = helper.run_backend(tmp_path / "p.toml", " two  words ", helper.Output(),
                                backend=str(backend), log=log)
    out = capsys.readouterr().out
    assert status == 3
    assert (tmp_path / "seen").read_text() == " two  words "
    assert "partitioning /dev/vda" in out and "done-on-stdout" in out
    assert "old run" not in out and "two  words" not in out
    # the new system's directories must not inherit a private umask
    assert "umask=0022" in out


def test_helper_profile_copy_is_private_even_over_a_planted_link(tmp_path):
    target = tmp_path / "victim"
    target.write_text("keep")
    path = tmp_path / "install-profile.toml"
    path.symlink_to(target)
    helper.write_private(path, "version = 1\n")
    assert target.read_text() == "keep" and not path.is_symlink()
    assert stat.S_IMODE(path.stat().st_mode) == 0o600


def test_follow_handles_partial_lines(tmp_path, capsys):
    log = tmp_path / "log"
    log.write_bytes(b"one\ntwo without newline")
    done = threading.Event()
    done.set()
    helper.follow(log, 0, done, helper.Output())
    assert capsys.readouterr().out == "one\ntwo without newline\n"


@pytest.mark.skipif(shutil.which("bash") is None, reason="needs bash")
def test_backend_reads_secrets_verbatim():
    """samurai-install must not trim spaces from the passphrase or password it reads: the
    boot prompt takes them literally."""
    source = (REPO / "installer" / "samurai-install").read_text()
    reads = [line.strip() for line in source.splitlines() if "read -r -s" in line]
    assert len(reads) == 4
    assert all(line.startswith("IFS= read -r -s") for line in reads), reads


# ------------------------------------------------------------------ live medium wiring
def test_live_medium_ships_what_it_refers_to():
    airootfs = REPO / "iso" / "airootfs"
    profiledef = (REPO / "iso" / "profiledef.sh").read_text()
    sudoers = (airootfs / "etc/sudoers.d/10-samurai-live").read_text()
    rule = next(line for line in sudoers.splitlines() if line.startswith("live "))
    commands = [part.strip() for part in rule.split("NOPASSWD:")[1].split(",")]
    # the installer rules are fixed commands without arguments; rescue has subcommands
    assert commands == [
        '/usr/lib/samurai-installer/samurai-installer-helper ""',
        '/usr/local/bin/samurai-install ""', "/usr/local/bin/samurai-rescue"]
    assert '["/usr/lib/samurai-installer/rescue-terminal"]="0:0:755"' in profiledef
    for name in ("samurai-installer", "samurai-installer-helper"):
        assert (GUI / name).stat().st_mode & 0o111
        assert f'["/usr/lib/samurai-installer/{name}"]="0:0:755"' in profiledef
    packages = (REPO / "iso" / "packages.x86_64").read_text().split()
    assert {"plasma-desktop", "sddm", "pyside6", "qqc2-desktop-style", "networkmanager",
            "konsole"} <= set(packages)
    build = (REPO / "ci" / "build-iso.sh").read_text()
    assert "installer/gui" in build
    # the disk tool: shipped where samurai-install, the validator and the wizard look
    assert "installer/disk" in build
    assert '["/usr/lib/samurai-installer/disk/samurai-disk"]="0:0:755"' in profiledef
    assert (REPO / "installer" / "disk" / "samurai-disk").stat().st_mode & 0o111
    assert "DISKTOOL=/usr/lib/samurai-installer/disk/samurai-disk" in (
        REPO / "installer" / "samurai-install").read_text()
    for entry in (airootfs / "usr/share/samurai-installer/live-skel/Desktop").iterdir():
        assert "Exec=" in entry.read_text()
    polkit = (airootfs / "etc/polkit-1/rules.d/50-samurai-live.rules").read_text()
    granted = polkit.split("var allowed = [")[1].split("]")[0]
    assert "ignore-inhibit" not in granted and 'subject.user === "live"' in polkit


# ------------------------------------------------------------------ install script guards
def test_initramfs_hook_is_masked_after_the_base_install_only():
    """2026-12-02: the package-set and app transactions rebuilt every initramfs (6 builds). The base
    transaction must keep the hook (it makes the presets and copies vmlinuz: masking it broke
    postinstall's explicit build in a VM run); the target mask follows it and postinstall removes it."""
    install = (REPO / "installer" / "samurai-install").read_text()
    post = (REPO / "installer" / "samurai-postinstall").read_text()
    mask = "ln -sf /dev/null /mnt/etc/pacman.d/hooks/90-mkinitcpio-install.hook"
    assert install.index("pacstrap -K /mnt") < install.index(mask)
    assert install.index(mask) < install.index("running samurai-postinstall")
    assert post.index('mkinitcpio --preset "$k"') < post.index("rm -f /etc/pacman.d/hooks/90-mkinitcpio-install.hook")


def test_a_busy_encrypted_root_mapping_cannot_fail_a_finished_install():
    """2026-12-02: `cryptsetup close` right after the unmount said "still in use" and aborted an
    install that had completed. The close retries, then closes lazily; DONE is still logged."""
    install = (REPO / "installer" / "samurai-install").read_text()
    tail = install[install.index("umount -R /mnt\nif [ \"$DEVICE_ENCRYPT\""):]
    assert "cryptsetup close --deferred" in tail
    assert tail.index("cryptsetup close --deferred") < tail.index('log "DONE"')


def test_progress_reads_pacman_without_a_terminal():
    """Lines as a laptop install logged them: the counter stuck at "Downloaded 0 of 956"."""
    from samurai_installer.progress import Progress
    state = Progress()
    state.feed("2026-12-02 samurai-postinstall: packages: 46 selected")
    state.feed("Packages (3) a-1-1  b-1-1  c-1-1")
    state.feed("Total Download Size:  3637.16 MiB")
    assert state.counters == "3.6 GiB to download"
    state.feed(" qt6-webengine-6.140.0-2-x86_64 downloading...")
    state.feed(" noto-fonts-cjk-20240730-1-any downloading...")
    assert state.counters == "Downloading package 2 of 3  ·  3.6 GiB in total"
    state.feed("checking available disk space...")
    assert state.counters == ""
    before = state.percent
    state.feed("installing qt6-webengine...")
    assert state.counters == "Installed 1 of 3 packages" and state.percent > before
    state.feed("    telegram-desktop: sharing via Telegram")
    assert state.label == "Installing the desktop and your software"
    state.feed("Packages (64) d-1-1")
    assert state.counters == ""
    state.feed("2026-12-02T13:18:11+00:00 desktop: kde")
    assert state.label == "Setting up the desktop"


def test_default_browser_follows_the_chosen_browsers():
    m = model
    c = choices()
    c.browsers = ["firefox", "ungoogledChromium"]
    c.default_browser = "ungoogledChromium"
    assert m.profile_tables(c)["packages"]["default_browser"] == "ungoogledChromium"
    c.browsers = ["ungoogledChromium"]
    c.default_browser = "firefox"                      # not installed any more
    assert m.profile_tables(c)["packages"]["default_browser"] == "ungoogledChromium"
    c.browsers = []
    assert "default_browser" not in m.profile_tables(c)["packages"]
    back = m.from_toml('version = 1\n[packages]\ndesktop = "kde"\nbrowsers = ["firefox", "ungoogledChromium"]\ndefault_browser = "ungoogledChromium"\n')
    assert back.default_browser == "ungoogledChromium"


# ------------------------------------------------------------------ migration requests
def test_migration_requests_map_to_fixed_engine_commands():
    assert helper.parse_migrate(json.dumps({"profile": "", "passphrase": ""})) is None
    assert helper.parse_migrate('{"migrate": "preview"}') == ("preview", "")
    assert helper.parse_migrate('{"migrate": "run", "host": "stealth-dragon"}') == ("run", "stealth-dragon")
    assert helper.parse_migrate('{"migrate": "run", "host": "a", "remove_old_swap": true}') == ("run-remove-swap", "a")
    assert helper.parse_migrate('{"migrate": "run", "host": "a", "remove_old_swap": false}') == ("run", "a")
    assert helper.migrate_argv("run-remove-swap", "a", "/b")[-1] == "--remove-old-swap"
    assert helper.migrate_argv("preview", "", "/b") == ["/b", "--migrate", "auto", "--preview-json"]
    assert helper.migrate_argv("run", "h1", "/b") == ["/b", "--migrate", "auto", "--yes",
                                                      "--confirm-host", "h1"]


@pytest.mark.parametrize("raw", [
    '{"migrate": "run"}',                                   # no name: never --yes alone
    '{"migrate": "run", "host": ""}',
    '{"migrate": "run", "host": "a b"}',
    '{"migrate": "run", "host": "--profile=/x"}',           # no option smuggling
    '{"migrate": "run", "host": "-yes"}',
    '{"migrate": "run", "host": "h", "profile": "x"}',
    '{"migrate": "preview", "host": "h"}',
    '{"migrate": "wipe"}',
])
def test_bad_migration_requests_are_refused(raw):
    with pytest.raises(ValueError):
        helper.parse_migrate(raw)
