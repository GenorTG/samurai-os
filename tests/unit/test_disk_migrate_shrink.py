"""A migration without a swap partition: room for the new boot partition is taken from the end
of the old btrfs partition, and a cut-off run can be undone (docs/MIGRATION.md)."""
from __future__ import annotations

import json
import os
import pathlib

import pytest

from diskfake import MiB, disk, machine, part, uid
from samurai_disk import checks, execute, inventory as inv, plan as planning
from samurai_disk.run import CommandError, Runner

CTX = planning.Context(kernels=("linux",), bootloader="limine", memory_mib=64000)
ROOT_START, ROOT_SIZE, DISK_BYTES = 618496 * 512, 1023892856320, 2000409264 * 512


def fan_dragon(*extra: dict, root_size: int = ROOT_SIZE):
    """fan-dragon as measured 2026-12-20: 300 MiB ESP, one btrfs to the end, a data disk."""
    root = part(2, 0, 1, "nvme0n1", fstype="btrfs")
    root.update(start=ROOT_START // 512, size=root_size)
    nvme = disk("nvme0n1", 1, [
        part(1, 2, 300, "nvme0n1", parttype=inv.ESP_TYPE, fstype="vfat"), root, *extra])
    nvme["size"] = DISK_BYTES
    sata = disk("sda", 932, [part(1, 1, 900 * 1024, "sda", fstype="btrfs", label="AI",
                                  partuuid=11)])
    return machine(nvme, sata)


def table(found, **over):
    t = {"device": "/dev/nvme0n1", "layout": "migrate", "encryption": False,
         "table": found.disk("/dev/nvme0n1").fingerprint(), "old_prefix": "@old-garuda",
         "keep_subvolumes": [{"subvol": "@home", "mount": "/home"}], "may_destroy": [],
         "esp_from_root": True,
         "partitions": [{"action": "keep", "partuuid": uid(2), "mount": "/"},
                        {"action": "create", "mount": "/boot", "filesystem": "fat32",
                         "size_mib": 4096}]}
    t.update(over)
    return t


def build(found, **over):
    return planning.build(table(found, **over), found, CTX, new_uuid=lambda: uid(9))


def test_plan_shrinks_btrfs_and_puts_the_esp_in_the_freed_room():
    plan = build(fan_dragon())
    (shrink,), (esp,) = plan.shrink, plan.create
    assert shrink.part.partuuid == uid(2)
    assert shrink.size % MiB == 0 and 4096 * MiB <= ROOT_SIZE - shrink.size < 4098 * MiB
    assert esp.start == ROOT_START + shrink.size and esp.size == 4096 * MiB
    assert esp.start + esp.size <= DISK_BYTES - 34 * 512
    assert not plan.delete and not plan.lost and not plan.root.format
    assert any("/dev/nvme0n1p1" in k for k in plan.keeps), "the old ESP is not touched"
    assert plan.boot.partuuid == uid(9)
    assert "SHRINK" in plan.text()
    assert any("smaller at its end" in w for w in plan.warnings)


def test_free_space_is_used_without_shrinking():
    """A run cut off after the shrink: the room is there already."""
    plan = build(fan_dragon(root_size=ROOT_SIZE - 4098 * MiB))
    assert not plan.shrink and plan.create[0].size == 4096 * MiB


def test_an_esp_of_an_earlier_attempt_is_used_again():
    end = ((ROOT_START + ROOT_SIZE) // MiB - 4098) * MiB
    old = part(3, end // MiB, 4096, "nvme0n1", parttype=inv.ESP_TYPE, partlabel="esp")
    found = fan_dragon(old, root_size=end - ROOT_START)
    plan = build(found)
    assert not plan.shrink and not plan.create
    assert plan.boot.partuuid == uid(3) and plan.boot.format and not plan.shared_esp
    assert [p.partuuid for p in plan.lost] == [uid(3)]


def test_only_a_btrfs_root_is_shrunk():
    found = fan_dragon()
    root = next(p for p in found.disk("/dev/nvme0n1").partitions if p.partuuid == uid(2))
    object.__setattr__(root, "fstype", "ext4")
    with pytest.raises(planning.PlanError, match="only a btrfs"):
        build(found)


class Fake(Runner):
    """Records every command; answers the btrfs queries of a healthy file system."""

    def __init__(self, free=140 << 30, devices=1, fail=""):
        super().__init__()
        self.calls, self.free, self.devices, self.fail = [], free, devices, fail

    def run(self, argv, stdin=None, ok=(0,)):
        self.calls.append(argv)
        line = " ".join(argv)
        if self.fail and self.fail in line:
            raise CommandError(argv, 1, "injected")
        if "filesystem show" in line:
            return f"Label: none  uuid: x\n\tTotal devices {self.devices} FS bytes used 1\n"
        if "filesystem usage" in line:
            return f"    Free (estimated):   {self.free}\t(min: {self.free})\n"
        return ""


def test_checks_before_anything_is_written():
    plan = build(fan_dragon())
    runner = Fake()
    checks.check_resize(plan.shrink[0], runner)
    text = [" ".join(c) for c in runner.calls]
    assert text[0] == "btrfs check --readonly /dev/nvme0n1p2"
    assert any(c.startswith("mount -t btrfs -o ro") for c in text)
    assert not any("resize" in c for c in text)
    for bad, why in ((Fake(free=12 << 30), "free"), (Fake(devices=2), "several devices"),
                     (Fake(fail="check --readonly"), "cannot be resized safely"),
                     (Fake(fail="device stats"), "cannot be resized safely")):
        with pytest.raises(planning.PlanError, match=why):
            checks.check_resize(plan.shrink[0], bad)


def executor(plan, runner, tmp_path):
    ex = execute.Executor.__new__(execute.Executor)
    ex.plan, ex.runner, ex.target, ex.state = plan, runner, tmp_path, execute.State()
    ex.disk, ex.checked = plan.disk.path, checks.CheckResult(table={"sectorsize": 512})
    return ex


def test_file_system_shrinks_before_its_partition(tmp_path):
    plan = build(fan_dragon())
    runner = Fake()
    executor(plan, runner, tmp_path).edit_table()
    text = [" ".join(c) for c in runner.calls]
    size = plan.shrink[0].size
    fs = next(i for i, c in enumerate(text) if c.startswith("btrfs filesystem resize"))
    entry = next(i for i, c in enumerate(text) if " -N 2 " in c)
    grow = next(i for i, c in enumerate(text) if c.startswith("btrfs filesystem resize max"))
    add = next(i for i, c in enumerate(text) if "--append" in c)
    assert str(size - execute.BTRFS_MARGIN) in text[fs]
    assert fs < entry < grow < add
    assert "btrfs check --readonly /dev/nvme0n1p2" in text[grow:add]


def test_a_failed_shrink_leaves_the_partition_alone(tmp_path):
    plan = build(fan_dragon())
    runner = Fake(fail="filesystem resize")
    with pytest.raises(CommandError):
        executor(plan, runner, tmp_path).edit_table()
    assert not any(c[0] == "sfdisk" for c in runner.calls)
    assert runner.calls[-1][0] == "umount"


class Moves(Fake):
    """``mv`` and ``btrfs subvolume`` act on plain directories."""

    def run(self, argv, stdin=None, ok=(0,)):
        out = super().run(argv, stdin, ok)
        if argv[0] == "mv":
            os.rename(argv[2], argv[3])
        elif argv[:3] == ["btrfs", "subvolume", "create"]:
            os.mkdir(argv[3])
        elif argv[:3] == ["btrfs", "subvolume", "snapshot"]:
            os.mkdir(argv[5])
        return out


def old_top(tmp_path: pathlib.Path) -> pathlib.Path:
    for name in ("@", "@home", "@cache", "@log"):
        (tmp_path / name).mkdir()
        (tmp_path / name / "mine").write_text(name)
    (tmp_path / "@" / "etc").mkdir()
    (tmp_path / "@" / "etc/fstab").write_text("old\n")
    return tmp_path


def test_a_cut_off_migration_gets_its_names_back(tmp_path):
    top = old_top(tmp_path)
    plan = build(fan_dragon())
    ex = executor(plan, Moves(), top)
    ex.migrate_snapshots()
    ex._migrate_subvolumes("/dev/nvme0n1p2")             # pylint: disable=protected-access
    assert (top / "@old-garuda/mine").read_text() == "@"
    assert not (top / "@/mine").exists(), "Samurai's new, empty root"
    # what a preview sees: nothing is written
    seen = execute.recover_migration(top, Moves(), dry_run=True)
    assert seen == {"SAMURAI_MIGRATE_INTERRUPTED": "1", "SAMURAI_OLD_ROOT": "@old-garuda"}
    assert (top / "@old-garuda").is_dir()
    execute.recover_migration(top, Moves())
    for name in ("@", "@home", "@cache", "@log"):
        assert (top / name / "mine").read_text() == name
    assert (top / "@samurai-failed").is_dir() and (top / "@samurai-failed_docker").is_dir()
    assert not (top / "@docker").exists() and not (top / "@old-garuda").exists()
    # a second attempt takes fresh snapshots and keeps the first ones
    ex = executor(plan, Moves(), top)
    ex.migrate_snapshots()
    assert (top / "@migrate-safety").is_dir() and (top / "@migrate-safety-2").is_dir()
    ex._migrate_subvolumes("/dev/nvme0n1p2")             # pylint: disable=protected-access
    assert (top / "@old-garuda/mine").read_text() == "@"


def test_a_cut_between_two_renames(tmp_path):
    top = old_top(tmp_path)
    execute.write_migrate_state(top, {"done": False, "created": ["@", "@cache", "@log"],
                                      "renames": [["@", "@old-garuda"],
                                                  ["@cache", "@old-garuda_cache"],
                                                  ["@log", "@old-garuda_log"]]})
    os.rename(top / "@", top / "@old-garuda")             # only the first rename happened
    execute.recover_migration(top, Moves())
    for name in ("@", "@cache", "@log"):
        assert (top / name / "mine").read_text() == name, "nothing that was original moved"
    assert not list(top.glob("@samurai-failed*"))


def test_a_finished_migration_is_never_undone(tmp_path):
    top = old_top(tmp_path)
    (top / "@old-garuda").mkdir()
    execute.write_migrate_state(top, {"done": True, "renames": [["@", "@old-garuda"]]})
    runner = Moves()
    assert execute.recover_migration(top, runner)["SAMURAI_MIGRATE_INTERRUPTED"] == "0"
    assert not runner.calls
    assert json.loads((top / execute.MIGRATE_STATE).read_text())["done"]
