"""The graphical wizard's disk choices: the [disk] table they write is what the planner
and the validator read."""
from __future__ import annotations

import tomllib

import pytest

from conftest import REPO, load_script
from diskfake import disk, machine, part, uid, windows_parts

import sys

sys.path.insert(0, str(REPO / "installer" / "gui"))

from samurai_disk import plan as planning, request  # noqa: E402
from samurai_installer import disks, model  # noqa: E402

MACHINE = machine(disk(parts=windows_parts()))
TABLE = MACHINE.disks[0].fingerprint()


def choices(**changes) -> model.Choices:
    return model.Choices(disk="/dev/vda", username="alex", table=TABLE, **changes)


def disk_of(c: model.Choices) -> dict:
    return tomllib.loads(model.to_toml(c))["disk"]


@pytest.mark.parametrize("changes", [
    {}, {"filesystem": "ext4", "swap": "partition", "swap_size_gib": 16, "hibernate": True},
    {"swap": "none", "encryption": False}, {"layout": "alongside"},
    {"layout": "alongside", "swap": "file", "size_gib": 60, "hibernate": True},
    {"layout": "alongside", "shrink": uid(3), "shrink_to_gib": 40}])
def test_every_guided_choice_plans(changes):
    table = disk_of(choices(**changes))
    request.parse(table)
    planning.build(table, MACHINE, planning.Context())


def test_default_choices_are_the_default_erase():
    assert disk_of(model.Choices(disk="/dev/vda")) == {
        "device": "/dev/vda", "layout": "erase", "encryption": True,
        "auto_unlock_keyfile": False, "swap": "zram", "filesystem": "btrfs"}


def test_mode_specific_keys_do_not_leak():
    c = choices(layout="erase", shrink=uid(3), shrink_to_gib=9, size_gib=5, esp=uid(1),
                partitions=[{"action": "delete", "partuuid": uid(3)}])
    assert not {"shrink", "esp", "size_gib", "partitions"} & set(disk_of(c))


def entries_for_manual(encryption: bool = True) -> list[dict]:
    entries: list[dict] = []
    entries.append(disks.new_entry(2, "btrfs", "/boot", 0, "btrfs", encryption))
    entries.append(disks.new_entry(0, "ext4", "/", 0, "btrfs", encryption))
    entries.append(disks.new_entry(8, "ext4", "swap", 0, "btrfs", encryption))
    return entries


@pytest.mark.parametrize("encryption", [True, False])
def test_manual_editor_entries_plan_and_follow_the_encryption_choice(encryption):
    entries = entries_for_manual(True)          # edited before the box was unticked
    entries = disks.with_action(entries, uid(4), "delete", 800, "btrfs", encryption)
    c = choices(layout="manual", encryption=encryption, partitions=entries)
    table = disk_of(c)
    assert table["swap"] == "partition" and "filesystem" not in table
    by_mount = {e.get("mount"): e for e in table["partitions"]}
    assert by_mount["/boot"]["filesystem"] == "fat32" and "encrypt" not in by_mount["/boot"]
    assert by_mount["/"]["encrypt"] is encryption and by_mount["swap"]["encrypt"] is encryption
    planning.build(table, MACHINE, planning.Context())


def test_row_edits_keep_entries_valid():
    m = machine(disk(parts=[part(1, 1, 60 * 1024, fstype="ext4")]))
    entries = disks.with_action([], uid(1), "format", 60 * 1024, "btrfs", True)
    entry = disks.with_field(entries[0], "mount", "/boot", "btrfs", True)
    assert entry["filesystem"] == "fat32" and "encrypt" not in entry
    entry = disks.with_field(entry, "mount", "/home", "btrfs", True)
    assert entry["filesystem"] == "btrfs" and entry["encrypt"] is True
    entry = disks.with_field(entry, "encrypt", False, "btrfs", True)
    assert entry["encrypt"] is False
    entry = disks.with_field(entry, "filesystem", "swap", "btrfs", True)
    assert entry["mount"] == "swap" and entry["encrypt"] is True
    entry = disks.with_field(entry, "filesystem", "unformatted", "btrfs", True)
    assert "mount" not in entry and "encrypt" not in entry
    entry = disks.with_field(entry, "filesystem", "xfs", "btrfs", True)
    resize = disks.with_action(entries, uid(1), "resize", 60 * 1024, "btrfs", True)[0]
    resize = disks.with_field(resize, "size_gib", 30, "btrfs", True)
    assert resize == {"action": "resize", "partuuid": uid(1), "size_mib": 30 * 1024}
    assert disks.with_action(entries, uid(1), "", 0, "btrfs", True) == []
    for e in (entry, resize):
        request.parse({"device": "/dev/vda", "layout": "manual",
                       "table": m.disks[0].fingerprint(), "partitions": [e]}, draft=True)


def test_a_saved_profile_never_brings_partitions_or_fingerprints():
    original = choices(layout="manual", swap="file", swap_size_gib=4,
                       partitions=entries_for_manual())
    loaded = model.from_toml(model.to_toml(original))
    assert (loaded.layout, loaded.partitions, loaded.table) == ("manual", [], "")


def test_validator_reads_the_manual_profile(tmp_path):
    validator = load_script(REPO / "installer" / "validate-profile.py", "validate_disk_t")
    text = model.to_toml(choices(layout="manual", partitions=entries_for_manual()),
                         password_hash="")
    validator.validate_disk(tomllib.loads(text)["disk"])


def test_advanced_swap_keys_only_when_they_differ():
    table = disk_of(choices(swap="file", zram_size_gib=32, zram_algorithm="lz4", swappiness=60))
    assert (table["zram_size_gib"], table["zram_algorithm"], table["swappiness"]) == (32, "lz4", 60)
    off = disk_of(choices(swap="file", zram=False, zram_size_gib=32))
    assert off["zram"] is False and "zram_size_gib" not in off
    assert "zram" not in disk_of(choices(swap="zram", zram=False))
    assert not {"zram", "zram_size_gib", "swappiness"} & set(disk_of(choices(swap="none", swappiness=9)))
