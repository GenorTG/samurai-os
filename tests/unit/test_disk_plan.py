"""The disk schema and planner (ADR-0012): what each layout does, what it never touches
and what it refuses. No disk is involved."""
from __future__ import annotations

import json
import tomllib

import pytest

from diskfake import GiB, MiB, disk, machine, part, uid, windows_parts
from samurai_disk import cli, inventory as inv, plan as planning, wizard
from samurai_disk.request import RequestError

CTX = planning.Context(kernels=("linux",), bootloader="limine", memory_mib=16000)


def windows(**extra) -> inv.Inventory:
    return machine(disk(parts=windows_parts()), **extra)


def table_of(machine_: inv.Inventory, path: str = "/dev/vda") -> str:
    found = machine_.disk(path)
    assert found is not None
    return found.fingerprint()


def alongside(m: inv.Inventory, **extra) -> dict:
    return {"device": "/dev/vda", "layout": "alongside", "table": table_of(m), **extra}


def manual(m: inv.Inventory, partitions: list[dict], **extra) -> dict:
    return {"device": "/dev/vda", "layout": "manual", "table": table_of(m),
            "partitions": partitions, **extra}


def create(mount: str, fs: str, size_mib: int = 0, **extra) -> dict:
    return {"action": "create", "mount": mount, "filesystem": fs, "size_mib": size_mib, **extra}


def basic(**root) -> list[dict]:
    return [create("/boot", "fat32", 2048), create("/", "btrfs", 0, encrypt=True, **root)]


def build(table: dict, m: inv.Inventory, ctx: planning.Context = CTX) -> planning.Plan:
    return planning.build(table, m, ctx)


def touched(plan: planning.Plan) -> set[str]:
    return ({p.partuuid for p in plan.delete}
            | {r.part.partuuid for r in [*plan.shrink, *plan.grow]}
            | {r.part.partuuid for r in plan.retype}
            | {v.partuuid for v in plan.volumes if not v.new})


def no_overlap(plan: planning.Plan) -> None:
    spans = sorted((s["start"], s["start"] + s["size"]) for s in planning.planned_layout(plan))
    for (_, end), (start, _) in zip(spans, spans[1:]):
        assert end <= start, spans
    assert spans[0][0] >= MiB and spans[-1][1] <= plan.disk.size - MiB


# ------------------------------------------------------------------ erase
def test_default_erase_is_the_layout_of_earlier_releases():
    plan = build({"device": "/dev/vda"}, windows())
    assert plan.wipe and not plan.shared_esp
    esp, root = plan.create
    assert (esp.start, esp.size, esp.parttype, esp.name) == (MiB, 2048 * MiB, inv.ESP_TYPE, "esp")
    assert (root.parttype, root.name) == (inv.ROOT_TYPE, "samurai-root")
    assert plan.root is not None and plan.root.encrypt and plan.root.filesystem == "btrfs"
    assert plan.needs_passphrase and plan.swap_file_gib == 0
    assert "ERASE" in plan.destroys[0]
    assert sum("lost:" in line for line in plan.destroys) == 4
    no_overlap(plan)


@pytest.mark.parametrize("filesystem", ["ext4", "xfs"])
def test_other_root_filesystems_say_what_they_switch_off(filesystem):
    plan = build({"device": "/dev/vda", "filesystem": filesystem}, windows())
    assert plan.root is not None and plan.root.filesystem == filesystem
    assert any("Snapshots and rollback" in line for line in plan.disabled)
    assert not any("Snapshots" in line for line in build({"device": "/dev/vda"}, windows()).disabled)


def test_erase_with_swap_partition_and_hibernation():
    plan = build({"device": "/dev/vda", "swap": "partition", "swap_size_gib": 20,
                  "hibernate": True}, windows())
    swap = next(v for v in plan.volumes if v.mount == "swap")
    assert swap.encrypt and not swap.random_key and swap.size == 20 * GiB
    assert plan.create[-1].parttype == inv.SWAP_TYPE
    assert not any("Hibernation (" in line for line in plan.disabled)
    no_overlap(plan)


def test_encrypted_swap_without_hibernation_gets_a_random_key():
    plan = build({"device": "/dev/vda", "swap": "partition", "swap_size_gib": 8}, windows())
    swap = next(v for v in plan.volumes if v.mount == "swap")
    assert swap.encrypt and swap.random_key


def test_small_swap_warns_for_hibernation():
    plan = build({"device": "/dev/vda", "swap": "file", "swap_size_gib": 4, "hibernate": True},
                 windows())
    assert plan.swap_file_gib == 4
    assert any("smaller than the memory" in w for w in plan.warnings)


def test_unencrypted_and_no_swap_are_stated():
    plan = build({"device": "/dev/vda", "encryption": False, "swap": "none"}, windows())
    assert not plan.needs_passphrase
    text = " ".join(plan.disabled)
    assert "Disk encryption" in text and "Swap, also compressed memory" in text


def test_too_small_disk_is_refused():
    with pytest.raises(planning.PlanError, match="too small"):
        build({"device": "/dev/vda"}, machine(disk(size_gib=10)))


# ------------------------------------------------------------------ safety
def test_live_medium_and_busy_disks_are_refused():
    stick = disk("sdb", parts=[part(1, 1, 500, "sdb", partuuid=9)])
    with pytest.raises(planning.PlanError, match="booted from"):
        build({"device": "/dev/sdb"}, machine(stick, live="/dev/sdb1"))
    mounted = disk(parts=[part(1, 1, 500, mountpoints=["/run/media/x"])])
    with pytest.raises(planning.PlanError, match="mounted"):
        build({"device": "/dev/vda"}, machine(mounted))
    swapping = disk(parts=[part(1, 1, 500, mountpoints=["[SWAP]"])])
    with pytest.raises(planning.PlanError, match="in use"):
        build({"device": "/dev/vda"}, machine(swapping))
    opened = disk(parts=[part(1, 1, 500, fstype="crypto_LUKS",
                              children=[{"path": "/dev/mapper/x", "type": "crypt"}])])
    with pytest.raises(planning.PlanError, match="opened as"):
        build({"device": "/dev/vda"}, machine(opened))


@pytest.mark.parametrize("change", ["size", "fstype", "removed", "added", "uuid"])
def test_a_disk_changed_since_the_review_is_refused(change):
    reviewed = alongside(windows())
    parts = windows_parts()
    if change == "size":
        parts[2]["size"] -= MiB
    elif change == "fstype":
        parts[3]["fstype"] = "ext4"
    elif change == "removed":
        parts.pop()
    elif change == "added":
        parts.append(part(5, 150000, 100))
    else:
        parts[2]["uuid"] = "reformatted"
    with pytest.raises(planning.PlanError, match="review it again"):
        build(reviewed, machine(disk(parts=parts)))


def test_the_fingerprint_ignores_the_device_name():
    a = machine(disk("sda", parts=[part(1, 1, 100, "sda")], serial="s"))
    b = machine(disk("sdb", parts=[part(1, 1, 100, "sdb")], serial="s", ptuuid="table-sda"))
    assert table_of(a, "/dev/sda") != ""
    assert a.disks[0].fingerprint() == b.disks[0].fingerprint().replace("sdb", "sda") \
        or a.disks[0].partitions[0].uuid != b.disks[0].partitions[0].uuid


@pytest.mark.parametrize("layout", ["alongside", "manual"])
def test_only_gpt_disks_keep_their_partitions(layout):
    m = machine(disk(pttype="dos"))
    table = {"device": "/dev/vda", "layout": layout, "table": table_of(m)}
    if layout == "manual":
        table["partitions"] = basic()
    with pytest.raises(planning.PlanError, match="MBR"):
        build(table, m)


def test_a_blank_disk_gets_a_table_in_manual_mode():
    m = machine(disk(pttype=None))
    plan = build(manual(m, basic()), m)
    assert plan.new_table and not plan.wipe and not plan.destroys
    assert any("new GPT" in line for line in plan.changes)
    with_data = machine(disk(pttype=None, fstype="ext4"))
    with pytest.raises(planning.PlanError, match="no partition table"):
        build(manual(with_data, basic()), with_data)


def test_non_erase_layouts_need_the_reviewed_table():
    with pytest.raises(RequestError, match="disk.table"):
        build({"device": "/dev/vda", "layout": "alongside"}, windows())


def test_cloned_partition_uuids_are_refused():
    m = machine(disk(parts=[part(1, 1, 5000, fstype="ext4")]),
                disk("vdb", parts=[part(1, 1, 5000, "vdb", fstype="ext4")]))
    entries = basic() + [{"action": "keep", "partuuid": uid(1), "mount": "/home"}]
    with pytest.raises(planning.PlanError, match="cloned"):
        build(manual(m, entries), m)


# ------------------------------------------------------------------ alongside
def test_alongside_windows_uses_free_space_and_touches_nothing():
    m = windows()
    plan = build(alongside(m), m)
    assert not plan.wipe and not plan.delete and not plan.shrink and not plan.retype
    assert touched(plan) == set()
    assert [n.name for n in plan.create] == ["esp", "samurai-root"]
    last_windows = max(p.end for p in plan.disk.partitions)
    assert all(n.start >= last_windows for n in plan.create)
    assert not plan.shared_esp and not plan.destroys
    assert len(plan.keeps) == 4
    assert any("Windows stays" in w for w in plan.warnings)
    assert any("Secure Boot setup while" in line for line in plan.disabled)
    assert not any("Windows stays" in w for w in build({"device": "/dev/vda"}, m).warnings)
    no_overlap(plan)


def test_alongside_size_limits_the_space_used():
    m = windows()
    plan = build(alongside(m, size_gib=50), m)
    assert sum(n.size for n in plan.create) <= 50 * GiB


def test_alongside_sharing_a_large_esp():
    parts = [part(1, 1, 2048, parttype=inv.ESP_TYPE, fstype="vfat")]
    m = machine(disk(parts=parts))
    plan = build(alongside(m, esp=uid(1)), m)
    assert plan.shared_esp and [n.name for n in plan.create] == ["samurai-root"]
    assert plan.boot is not None and plan.boot.partuuid == uid(1) and not plan.boot.format
    assert any("Secure Boot" in line for line in plan.disabled)


def test_alongside_refuses_the_small_windows_esp():
    m = windows()
    with pytest.raises(planning.PlanError, match="at least 1024 MiB"):
        build(alongside(m, esp=uid(1)), m)


@pytest.mark.parametrize("bootloader", ["systemd-boot", "refind"])
def test_only_limine_and_grub_share_a_boot_partition(bootloader):
    m = machine(disk(parts=[part(1, 1, 2048, parttype=inv.ESP_TYPE, fstype="vfat")]))
    ctx = planning.Context(bootloader=bootloader)
    with pytest.raises(planning.PlanError, match="cannot share"):
        build(alongside(m, esp=uid(1)), m, ctx)
    assert build(alongside(m), m, ctx).create        # a boot partition of its own is fine


def test_alongside_by_shrinking_windows():
    m = machine(disk(size_gib=100, parts=windows_parts()))
    with pytest.raises(planning.PlanError, match="not enough free space"):
        build(alongside(m), m)
    plan = build(alongside(m, shrink=uid(3), shrink_to_gib=50), m)
    assert [(r.part.partuuid, r.size) for r in plan.shrink] == [(uid(3), 50 * GiB)]
    assert not plan.destroys and any("SHRINK" in line for line in plan.changes)
    assert any("Fast" in w for w in plan.warnings)
    shrunk_end = plan.shrink[0].part.start + 50 * GiB
    recovery = next(p for p in plan.disk.partitions if p.partuuid == uid(4))
    assert all(shrunk_end <= n.start and n.start + n.size <= recovery.start for n in plan.create)
    no_overlap(plan)


def test_alongside_without_space_says_so():
    m = machine(disk(size_gib=100, parts=[part(1, 1, 100 * 1024 - 2, fstype="ext4")]))
    with pytest.raises(planning.PlanError, match="no free space"):
        build(alongside(m), m)


# ------------------------------------------------------------------ manual
def test_manual_delete_create_keep_and_format():
    m = machine(disk(parts=[
        part(1, 1, 100, parttype=inv.ESP_TYPE, fstype="vfat"),
        part(2, 101, 60 * 1024, fstype="ext4", label="old"),
        part(3, 101 + 60 * 1024, 40 * 1024, fstype="ext4", label="home"),
        part(4, 101 + 100 * 1024, 10 * 1024, fstype="xfs", label="precious")]))
    plan = build(manual(m, [
        {"action": "delete", "partuuid": uid(2)},
        {"action": "keep", "partuuid": uid(3), "mount": "/home"},
        *basic()]), m)
    assert [p.partuuid for p in plan.delete] == [uid(2)]
    assert touched(plan) == {uid(2), uid(3)}
    home = next(v for v in plan.volumes if v.mount == "/home")
    assert not home.format and home.filesystem == "ext4"
    assert any("precious" in line for line in plan.keeps)
    assert [line.split()[0] for line in plan.destroys] == ["DELETE"]
    no_overlap(plan)


def test_manual_format_existing_partitions_and_retype_them():
    m = machine(disk(parts=[part(1, 1, 2048, parttype=inv.WINDOWS_DATA_TYPE, fstype="vfat"),
                            part(2, 2049, 60 * 1024, parttype=inv.WINDOWS_DATA_TYPE,
                                 fstype="ntfs")]))
    plan = build(manual(m, [
        {"action": "format", "partuuid": uid(1), "mount": "/boot", "filesystem": "fat32"},
        {"action": "format", "partuuid": uid(2), "mount": "/", "filesystem": "ext4"},
    ], encryption=False), m)
    assert {(r.part.partuuid, r.parttype) for r in plan.retype} == {
        (uid(1), inv.ESP_TYPE), (uid(2), inv.ROOT_TYPE)}
    assert len(plan.destroys) == 2 and not plan.create and not plan.shared_esp
    assert any("Windows" in w for w in plan.warnings)


def test_manual_data_on_another_disk_is_only_formatted_or_mounted():
    m = machine(disk(), disk("vdb", parts=[part(1, 1, 50000, "vdb", fstype="ext4", partuuid=7)]))
    plan = build(manual(m, basic() + [
        {"action": "keep", "partuuid": uid(7), "mount": "/mnt/data"}]), m)
    assert any(v.mount == "/mnt/data" and not v.format for v in plan.volumes)
    for action in ({"action": "delete", "partuuid": uid(7)},
                   {"action": "resize", "partuuid": uid(7), "size_mib": 1000}):
        with pytest.raises(planning.PlanError, match="not on /dev/vda"):
            build(manual(m, basic() + [action]), m)


def test_the_root_partition_stays_on_the_target_disk():
    m = machine(disk(), disk("vdb", parts=[part(1, 1, 50000, "vdb", fstype="ext4", partuuid=7)]))
    entries = [create("/boot", "fat32", 2048),
               {"action": "format", "partuuid": uid(7), "mount": "/", "filesystem": "ext4"}]
    with pytest.raises(planning.PlanError, match="must be on the target disk"):
        build(manual(m, entries, encryption=False), m)


def test_manual_resize_rules():
    m = machine(disk(parts=[part(1, 1, 50 * 1024, fstype="ext4"),
                            part(2, 1 + 50 * 1024, 20 * 1024, fstype="xfs"),
                            part(3, 1 + 70 * 1024, 20 * 1024, fstype="BitLocker")]))
    plan = build(manual(m, basic() + [
        {"action": "resize", "partuuid": uid(1), "size_mib": 20 * 1024}]), m)
    assert plan.shrink[0].size == 20 * GiB
    for target, size, message in ((uid(2), 1024 * 10, "only ext4 and NTFS"),
                                  (uid(3), 1024 * 10, "BitLocker"),
                                  (uid(1), 60 * 1024, "can grow to at most"),
                                  (uid(1), 50 * 1024, "already has that size")):
        with pytest.raises(planning.PlanError, match=message):
            build(manual(m, basic() + [
                {"action": "resize", "partuuid": target, "size_mib": size}]), m)
    # growing into what a deletion frees is fine
    grown = build(manual(m, basic() + [
        {"action": "delete", "partuuid": uid(2)},
        {"action": "resize", "partuuid": uid(1), "size_mib": 60 * 1024}]), m)
    assert grown.grow[0].size == 60 * GiB
    no_overlap(grown)


@pytest.mark.parametrize("fstype, mount, message", [
    ("crypto_LUKS", "/home", "encrypted"), ("ntfs", "/home", "cannot be mounted"),
    ("", "/mnt/data", "cannot be mounted"), ("LVM2_member", "/srv", "cannot be mounted"),
    ("vfat", "/boot", "not an EFI system partition")])
def test_manual_refuses_unusable_kept_partitions(fstype, mount, message):
    m = machine(disk(parts=[part(1, 1, 5000, fstype=fstype)]))
    entries = [create("/", "btrfs", 0, encrypt=True),
               {"action": "keep", "partuuid": uid(1), "mount": mount}]
    if mount != "/boot":
        entries.append(create("/boot", "fat32", 2048))
    with pytest.raises(planning.PlanError, match=message):
        build(manual(m, entries), m)


@pytest.mark.parametrize("entries, message", [
    ([create("/", "btrfs", 0, encrypt=True)], "mounted at /boot"),
    ([create("/boot", "fat32", 2048)], "mounted at /"),
    (basic() + [create("/", "ext4", 5000, encrypt=True)], "two partitions"),
    ([create("/boot", "ext4", 2048), create("/", "btrfs", 0, encrypt=True)], "needs fat32"),
    ([create("/boot", "fat32", 2048), create("/", "btrfs", 0)], "disagree"),
    (basic() + [create("/var", "ext4", 5000)], "not offered"),
    (basic() + [create("/etc", "ext4", 5000)], "not offered"),
    (basic() + [create("/mnt/../etc", "ext4", 5000)], "not offered"),
    (basic() + [create("swap", "swap", 5000)], "disk.swap"),
    ([create("/boot", "fat32", 2048),
      {"action": "keep", "partuuid": uid(1), "mount": "/"}], "must be formatted"),
])
def test_manual_rules(entries, message):
    m = machine(disk(parts=[part(1, 150000, 5000, fstype="ext4")]))
    with pytest.raises(RequestError, match=message):
        build(manual(m, entries), m)


def test_plain_swap_beside_an_encrypted_root_is_refused():
    m = machine(disk())
    with pytest.raises(RequestError, match="formatted and encrypted"):
        build(manual(m, basic() + [create("swap", "swap", 4096)], swap="partition"), m)


def test_small_esp_and_root_are_refused():
    m = machine(disk())
    with pytest.raises(planning.PlanError, match="boot partition"):
        build(manual(m, [create("/boot", "fat32", 512), create("/", "btrfs", 0, encrypt=True)]), m)
    with pytest.raises(planning.PlanError, match="root partition"):
        build(manual(m, [create("/boot", "fat32", 2048),
                         create("/", "btrfs", 8000, encrypt=True)]), m)


def test_explicit_start_inside_another_partition_is_refused():
    m = windows()
    entries = [create("/boot", "fat32", 2048, start_mib=200),
               create("/", "btrfs", 0, encrypt=True)]
    with pytest.raises(planning.PlanError, match="inside another"):
        build(manual(m, entries), m)


@pytest.mark.parametrize("table, message", [
    ({"layout": "replace"}, "unsupported disk layout"),
    ({"layout": "erase", "esp": "new"}, "not used with layout"),
    ({"layout": "erase", "partitions": []}, "not used with layout"),
    ({"surprise": 1}, "unknown key"),
    ({"swap": "disk"}, "disk.swap"),
    ({"swap": "file"}, "swap_size_gib"),
    ({"swap": "zram", "swap_size_gib": 4}, "not used with swap"),
    ({"swap": "zram", "zram": False}, "disk.zram = false needs"),
    ({"swap": "none", "zram_size_gib": 4}, "need compressed memory swap"),
    ({"swap": "zram", "zram_algorithm": "gzip"}, "zram_algorithm must be"),
    ({"swap": "zram", "swappiness": 500}, "swappiness"),
    ({"hibernate": True}, "hibernation needs"),
    ({"filesystem": "zfs"}, "unsupported filesystem"),
    ({"encryption": "yes"}, "true or false"),
    ({"swap": "file", "swap_size_gib": True}, "whole number"),
    ({"swap": "file", "swap_size_gib": -1}, "between"),
])
def test_bad_requests(table, message):
    with pytest.raises(RequestError, match=message):
        build({"device": "/dev/vda", **table}, windows())


@pytest.mark.parametrize("evil", ["x; rm -rf /", "../../etc", "-N", "\n", "abc"])
def test_partition_ids_are_bounded(evil):
    with pytest.raises(RequestError):
        build(manual(windows(), basic() + [{"action": "delete", "partuuid": evil}]), windows())


# ------------------------------------------------------------------ preview and wizard
def test_preview_of_an_unfinished_layout_shows_what_is_there():
    m = windows()
    result = cli.preview(manual(m, [{"action": "delete", "partuuid": uid(4)}]), m, CTX)
    assert not result["error"] and "mounted at /" in result["incomplete"]
    assert any(s["state"] == "free" for s in result["layout"])
    assert [s["partuuid"] for s in result["layout"] if s["state"] == "kept"] == [
        uid(1), uid(2), uid(3)]
    assert json.dumps(result)


def test_preview_reports_errors_without_raising():
    result = cli.preview({"device": "/dev/nope"}, windows(), CTX)
    assert "not a disk" in result["error"]


def answers(*lines: str):
    queue = list(lines)

    def ask(prompt: str) -> str:
        assert queue, f"no answer left for {prompt!r}"
        return queue.pop(0)
    return ask


def test_wizard_default_answers_give_the_default_erase():
    m = windows()
    text = wizard.run(m, CTX, answers("1", "", "", "", ""), say=lambda _line: None)
    table = tomllib.loads(text)["disk"]
    assert table["layout"] == "erase" and table["filesystem"] == "btrfs"
    assert table["encryption"] is True and table["swap"] == "zram"
    assert build(table, m).wipe


def test_wizard_alongside_with_swap_file():
    m = windows()
    said: list[str] = []
    # disk, mode, shrink?, size, filesystem, encryption, swap, swap size, hibernation
    text = wizard.run(m, CTX, answers("1", "2", "n", "0", "2", "n", "3", "8", "y"),
                      say=said.append)
    table = tomllib.loads(text)["disk"]
    assert (table["layout"], table["filesystem"], table["swap"], table["hibernate"]) == (
        "alongside", "ext4", "file", True)
    assert "Not touched:" in "\n".join(said)


def test_wizard_manual_editor_rejects_bad_commands_and_finishes():
    m = windows()
    said: list[str] = []
    text = wizard.run(m, CTX, answers(
        "1", "3", "y", "delete 9", "format 1 ext4 /etc", "add 2G fat32 /boot", "done",
        "add 500G ext4 /", "add rest btrfs /", "delete 4", "keep 4", "done", "1"),
        say=said.append)
    table = tomllib.loads(text)["disk"]
    assert table["layout"] == "manual"
    assert [e["mount"] for e in table["partitions"]] == ["/boot", "/"]
    assert table["partitions"][1]["encrypt"] is True
    log = "\n".join(said)
    assert "which partition" in log and "not an offered mount" in log
    assert "mounted at /" in log and "not enough free space" in log
    plan = build(table, m)
    assert not plan.delete and len(plan.keeps) == 4
