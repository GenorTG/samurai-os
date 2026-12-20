"""installer/samurai-migrate-profile: old root + answers -> a profile the validator accepts."""
from __future__ import annotations

import importlib.machinery
import importlib.util
import os
import pathlib
import subprocess
import sys
import tomllib

REPO = pathlib.Path(__file__).resolve().parents[2]
TOOL = REPO / "installer" / "samurai-migrate-profile"
P1, P2, P3 = ("00000000-0000-4000-8000-000000000002", "00000000-0000-4000-8000-000000000001",
              "00000000-0000-4000-8000-000000000003")
ANSWERS = f'''format = "samurai-migrate-answers/1"
host = "stealth-dragon"

[disk]
device = "/dev/nvme1n1"
root_partuuid = "{P1}"
esp = "replace-swap"
esp_partuuid = "{P3}"
old_prefix = "@old-garuda"
source = "old-root"
btrfs_uuid = "5ad4"
old_root = "@"
new_root = "@samurai"
encryption = "none"

[[disk.keep]]
subvol = "/@home"
mount = "/home"

[apps]
default_browser = "brave"

[desktop]
default = "your-kde"
'''


def tool():
    loader = importlib.machinery.SourceFileLoader("mp", str(TOOL))
    spec = importlib.util.spec_from_loader("mp", loader)
    mod = importlib.util.module_from_spec(spec)
    loader.exec_module(mod)
    return mod


def old_root(tmp: pathlib.Path) -> pathlib.Path:
    r = tmp / "old"
    (r / "etc").mkdir(parents=True)
    (r / "etc/hostname").write_text("stealth-dragon\n")
    (r / "etc/locale.conf").write_text("LANG=en_GB.UTF-8\nLC_TIME=pl_PL.UTF-8\n")
    (r / "etc/vconsole.conf").write_text("KEYMAP=pl\n")
    os.symlink("/usr/share/zoneinfo/Europe/Warsaw", r / "etc/localtime")
    (r / "etc/passwd").write_text("root:x:0:0::/root:/bin/bash\ngenortg:x:1000:1000::/home/genortg:/usr/bin/fish\n")
    (r / "etc/shadow").write_text("root:!:1::::::\ngenortg:$6$salt$hash:1::::::\n")
    return r


def test_profile_from_old_root(tmp_path):
    (tmp_path / "a.toml").write_text(ANSWERS)
    out = tmp_path / "p.toml"
    subprocess.run([sys.executable, str(TOOL), "--answers", str(tmp_path / "a.toml"),
                    "--old-root", str(old_root(tmp_path)), "--table", "0" * 32,
                    "--default", str(REPO / "installer/profile-default.toml"), "--out", str(out)],
                   check=True)
    assert out.stat().st_mode & 0o777 == 0o600
    p = tomllib.loads(out.read_text())
    assert p["system"] == {"hostname": "stealth-dragon", "timezone": "Europe/Warsaw",
                           "locale": "en_GB.UTF-8", "keyboard": "pl"}
    assert p["user"]["name"] == "genortg" and p["user"]["shell"] == "fish"
    assert p["user"]["password_hash"] == "$6$salt$hash"
    d = p["disk"]
    assert d["layout"] == "migrate" and d["old_prefix"] == "@old-garuda" and not d["encryption"]
    assert d["keep_subvolumes"] == [{"subvol": "@home", "mount": "/home"}]
    assert d["partitions"] == [
        {"action": "keep", "partuuid": P1, "mount": "/"},
        {"action": "delete", "partuuid": P3},
        {"action": "create", "mount": "/boot", "filesystem": "fat32", "size_mib": 2048}]
    assert p["packages"]["browsers"] == ["brave"]
    # the rest of the release default survives the round trip
    default = tomllib.loads((REPO / "installer/profile-default.toml").read_text())
    for table in ("boot", "kde", "gaming", "repos", "security", "hardware"):
        assert p[table] == default[table], table
    # and the disk planner accepts the [disk] table
    sys.path.insert(0, str(REPO / "installer/disk"))
    from samurai_disk import request   # noqa: PLC0415
    r = request.parse(d)
    assert r.layout == "migrate" and r.keep_subvolumes == (("@home", "/home"),)


def test_dumper_round_trips_the_default():
    m = tool()
    default = tomllib.loads((REPO / "installer/profile-default.toml").read_text())
    assert tomllib.loads(m.dump(default)) == default


def test_no_room_for_both_systems_is_refused_before_anything(tmp_path, capsys):
    import pytest
    (tmp_path / "usr").mkdir()
    (tmp_path / "usr" / "big").write_bytes(b"x" * 8192)
    mp = tool()
    with pytest.raises(SystemExit):
        mp.check_space(tmp_path, free=mp.SPACE_MARGIN)
    err = capsys.readouterr().err
    assert "not enough free space" in err and "nothing was changed" in err
    assert "BACK UP" in mp.check_space(tmp_path, free=mp.SPACE_MARGIN * 3)


def test_no_swap_partition_takes_the_room_from_the_btrfs(tmp_path):
    text = ANSWERS.replace('"replace-swap"', '"shrink-root"')
    (tmp_path / "a.toml").write_text(text)
    out = tmp_path / "p.toml"
    subprocess.run([sys.executable, str(TOOL), "--answers", str(tmp_path / "a.toml"),
                    "--old-root", str(old_root(tmp_path)), "--table", "0" * 32,
                    "--default", str(REPO / "installer/profile-default.toml"), "--out", str(out)],
                   check=True)
    d = tomllib.loads(out.read_text())["disk"]
    assert d["esp_from_root"] is True and d["may_destroy"] == [] and d["swap"] == "zram"
    assert d["partitions"] == [
        {"action": "keep", "partuuid": P1, "mount": "/"},
        {"action": "create", "mount": "/boot", "filesystem": "fat32", "size_mib": 4096}]
    sys.path.insert(0, str(REPO / "installer/disk"))
    from samurai_disk import request   # noqa: PLC0415
    assert request.parse(d).esp_from_root


def test_only_what_is_installed_again_needs_room(tmp_path):
    mp = tool()
    for rel in ("usr/big", "opt/owned/a", "opt/mine/b", "var/lib/containerd/layer", "swap/swapfile"):
        (tmp_path / rel).parent.mkdir(parents=True, exist_ok=True)
        (tmp_path / rel).write_bytes(os.urandom(1 << 20))
    local = tmp_path / "var/lib/pacman/local/pkg-1"
    local.mkdir(parents=True)
    (local / "files").write_text("%FILES%\nopt/\nopt/owned/\nopt/owned/a\n")
    one = mp.used_bytes(tmp_path / "usr")
    assert mp.package_bytes(tmp_path, "opt") == one, "the unowned /opt file is shared, not copied"
    # room for /usr and the owned /opt file; containerd and the swap file count for nothing
    mp.check_space(tmp_path, free=mp.SPACE_MARGIN + 2 * one)
    import pytest
    with pytest.raises(SystemExit):
        mp.check_space(tmp_path, free=mp.SPACE_MARGIN + one)
