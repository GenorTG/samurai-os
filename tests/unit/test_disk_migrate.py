"""layout = "migrate": keep the old system's btrfs partition, rename its system subvolumes
aside, create Samurai's own and mount the kept ones (docs/MIGRATION.md)."""
from __future__ import annotations

import pathlib

import pytest

from diskfake import disk, machine, part, uid
from samurai_disk import execute, inventory as inv, plan as planning
from samurai_disk.request import RequestError
from samurai_disk.run import Runner

CTX = planning.Context(kernels=("linux",), bootloader="limine", memory_mib=16000)


def garuda():
    """stealth-dragon's shape: a 300 MiB ESP (too small to share), one big btrfs, a swap."""
    return machine(disk("nvme0n1", 1800, [
        part(1, 1, 300, "nvme0n1", parttype=inv.ESP_TYPE, fstype="vfat"),
        part(2, 301, 1700 * 1024, "nvme0n1", fstype="btrfs"),
        part(3, 301 + 1700 * 1024, 68 * 1024, "nvme0n1", parttype=inv.SWAP_TYPE, fstype="swap"),
    ]))


def table(found, **over):
    t = {"device": "/dev/nvme0n1", "layout": "migrate", "encryption": False,
         "table": found.disks[0].fingerprint(), "old_prefix": "@old-garuda",
         "keep_subvolumes": [{"subvol": "@home", "mount": "/home"},
                             {"subvol": "@root", "mount": "/root"}],
         "may_destroy": [uid(3)],
         "partitions": [
             {"action": "keep", "partuuid": uid(2), "mount": "/"},
             {"action": "delete", "partuuid": uid(3)},
             {"action": "create", "mount": "/boot", "filesystem": "fat32", "size_mib": 2048},
         ]}
    t.update(over)
    return t


def test_plan_keeps_the_btrfs_and_replaces_swap_with_an_esp():
    found = garuda()
    plan = planning.build(table(found), found, CTX, new_uuid=lambda: uid(9))
    assert plan.root.partuuid == uid(2) and not plan.root.format
    assert plan.boot.format and plan.boot.new
    assert [p.partuuid for p in plan.lost] == [uid(3)], "only the swap partition is lost"
    text = plan.text()
    assert "RENAME" in text and "@old-garuda" in text and "subvolume @home mounted at /home" in text


@pytest.mark.parametrize("over, why", [
    ({"encryption": True}, "encryption = false"),
    ({"old_prefix": "@"}, "old_prefix"),
    ({"keep_subvolumes": [{"subvol": "@", "mount": "/x"}]}, "not a keepable"),
    ({"keep_subvolumes": [{"subvol": "@home", "mount": "/"}]}, "not allowed"),
    ({"keep_subvolumes": [{"subvol": "@home", "mount": "/home"},
                          {"subvol": "@home", "mount": "/h2"}]}, "twice"),
])
def test_bad_migrate_requests(over, why):
    found = garuda()
    with pytest.raises(RequestError, match=why):
        planning.build(table(found, **over), found, CTX)


def test_root_must_be_kept_btrfs():
    found = garuda()
    t = table(found)
    t["partitions"][0] = {"action": "format", "partuuid": uid(2), "mount": "/", "filesystem": "btrfs"}
    with pytest.raises(RequestError, match="keep"):
        planning.build(t, found, CTX)


class Recorder(Runner):
    def __init__(self):
        super().__init__()
        self.calls = []

    def run(self, argv, stdin=None, ok=(0,)):
        self.calls.append(argv)
        return ""


def test_executor_renames_aside_and_mounts_kept(tmp_path):
    found = garuda()
    plan = planning.build(table(found), found, CTX, new_uuid=lambda: uid(9))
    ex = execute.Executor.__new__(execute.Executor)
    ex.plan, ex.runner, ex.target = plan, Recorder(), tmp_path
    ex.state = execute.State()
    # the old top level as `mount subvolid=5` shows it
    for name in ("@", "@home", "@root", "@srv", "@cache", "@log", "@tmp"):
        (tmp_path / name).mkdir()
    subs = ex._migrate_subvolumes("/dev/nvme0n1p2")      # pylint: disable=protected-access
    moves = [c[2:] for c in ex.runner.calls if c[0] == "mv"]
    assert [str(tmp_path / "@"), str(tmp_path / "@old-garuda")] in moves
    assert [str(tmp_path / "@log"), str(tmp_path / "@old-garuda_log")] in moves
    assert not any("@home" in m[0] for m in moves), "kept subvolumes are never renamed"
    created = [pathlib.Path(c[-1]).name for c in ex.runner.calls if c[:3] == ["btrfs", "subvolume", "create"]]
    assert "@" in created and "@home" not in created and "@root" not in created
    assert ("@home", "/home", 0) in subs and ("@root", "/root", 0) in subs
    assert ex.state.facts["SAMURAI_MIGRATE_OLD_ROOT"] == "@old-garuda"
    assert ex.runner.calls[-1][0] == "umount"


def test_executor_refuses_a_second_migration(tmp_path):
    found = garuda()
    plan = planning.build(table(found), found, CTX, new_uuid=lambda: uid(9))
    ex = execute.Executor.__new__(execute.Executor)
    ex.plan, ex.runner, ex.target, ex.state = plan, Recorder(), tmp_path, execute.State()
    for name in ("@", "@home", "@root", "@old-garuda"):
        (tmp_path / name).mkdir()
    with pytest.raises(execute.ApplyError, match="earlier migration"):
        ex._migrate_subvolumes("/dev/nvme0n1p2")          # pylint: disable=protected-access
    assert not any(c[0] == "mv" for c in ex.runner.calls)
    assert ex.runner.calls[-1][0] == "umount", "the top level is unmounted on failure too"


def test_unlisted_destruction_is_refused():
    found = garuda()
    with pytest.raises(planning.PlanError, match="refuses to touch"):
        planning.build(table(found, may_destroy=[]), found, CTX)
    t = table(found)
    t["partitions"].append({"action": "delete", "partuuid": uid(1)})   # the old ESP
    with pytest.raises(planning.PlanError, match="nvme0n1p1"):
        planning.build(t, found, CTX)


def test_safety_snapshots_first(tmp_path):
    found = garuda()
    plan = planning.build(table(found), found, CTX, new_uuid=lambda: uid(9))
    ex = execute.Executor.__new__(execute.Executor)
    ex.plan, ex.runner, ex.target, ex.state = plan, Recorder(), tmp_path, execute.State()
    for name in ("@", "@home", "@root"):
        (tmp_path / name).mkdir()
    ex.migrate_snapshots()
    snaps = [c for c in ex.runner.calls if c[:3] == ["btrfs", "subvolume", "snapshot"]]
    assert [c[3] for c in snaps] == ["-r"] * 3
    assert [pathlib.Path(c[-1]).name for c in snaps] == ["@migrate-safety", "@migrate-safety_home", "@migrate-safety_root"]
    assert ex.runner.calls[0][0] == "mkdir" and ex.runner.calls[-1][0] == "umount"
    (tmp_path / "@migrate-safety").mkdir()
    (tmp_path / execute.MIGRATE_STATE).unlink()      # not one this migration recorded
    ex.runner = Recorder()
    with pytest.raises(execute.ApplyError, match="earlier attempt"):
        ex.migrate_snapshots()


def test_second_migration_does_not_inherit_the_first_ones_renames(tmp_path):
    found = garuda()
    plan = planning.build(table(found), found, CTX, new_uuid=lambda: uid(9))
    ex = execute.Executor.__new__(execute.Executor)
    ex.plan, ex.runner, ex.target, ex.state = plan, Recorder(), tmp_path, execute.State()
    for name in ("@", "@home", "@root"):
        (tmp_path / name).mkdir()
    stale = {"done": True, "renames": [["@", "@old-first"]], "created": ["@"], "snapshots": []}
    execute.write_migrate_state(tmp_path, stale)
    ex.migrate_snapshots()
    state = execute.read_migrate_state(tmp_path)
    assert state["done"] is False and not state.get("renames") and not state.get("created")
    # and migrate-done clears the lists of the run it finishes
    done = execute.finished_migrate_state({"done": False, "renames": [["@", "@o"]], "created": ["@"]})
    assert done == {"done": True, "renames": [], "created": []}
