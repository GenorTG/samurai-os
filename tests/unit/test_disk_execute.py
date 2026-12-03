"""The executor against real GPT tables in image files, edited by the real ``sfdisk``;
every other command is recorded, not run. Proves what the engine promises: partitions a
plan does not name keep their entry and their bytes."""
from __future__ import annotations

import hashlib
import os
import pathlib
import shutil
import subprocess

import pytest

from diskfake import MiB, image_inventory, uid
from samurai_disk import checks, execute, inventory as inv, plan as planning
from samurai_disk.run import CommandError, Runner

SFDISK = shutil.which("sfdisk") or "/usr/sbin/sfdisk"
pytestmark = pytest.mark.skipif(not pathlib.Path(SFDISK).exists(), reason="sfdisk not installed")
IMAGE_MIB = 64 * 1024                       # sparse: only the written blocks take space
CTX = planning.Context(kernels=("linux",), bootloader="limine")
# number, start MiB, size MiB, type, file system the inventory reports
LAYOUT = [(1, 1, 2048, inv.ESP_TYPE, "vfat"), (2, 2049, 16, inv.MSR_TYPE, ""),
          (3, 2065, 20 * 1024, inv.WINDOWS_DATA_TYPE, "ntfs"),
          (4, 2065 + 20 * 1024, 4096, inv.LINUX_TYPE, "ext4")]


class ImageRunner(Runner):
    """sfdisk runs for real on the image; the rest is only written down."""

    def __init__(self, image: pathlib.Path):
        super().__init__()
        self.image = image
        self.calls: list[tuple[list[str], bytes | None]] = []

    def run(self, argv, stdin=None, ok=(0,)):
        self.calls.append((argv, stdin))
        if argv[0] != "sfdisk":
            if argv[0] == "cryptsetup" and argv[1] == "luksFormat":
                assert stdin or "--key-file" in argv
            return ""
        argv = [SFDISK, *[a for a in argv[1:] if a not in ("--lock",)]]
        return super().run(argv, stdin=stdin, ok=ok)

    def capture(self, argv):
        self.calls.append((argv, None))
        if argv[0] == "sfdisk":
            return super().capture([SFDISK, *argv[1:]])
        if argv[0] == "blkid" and "--match-token" in argv:
            return "/dev/other1\n"
        return {"blkid": "1111-2222\n", "blockdev": "512\n", "lsblk": "img\n",
                "cryptsetup": "aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee\n"}[argv[0]]

    def ran(self, program: str) -> list[list[str]]:
        return [argv for argv, _ in self.calls if argv[0] == program]


@pytest.fixture
def machine(tmp_path):
    image = tmp_path / "disk.img"
    with image.open("wb") as handle:
        handle.truncate(IMAGE_MIB * MiB)
    script = "label: gpt\n\n" + "".join(
        f"start={start * 2048}, size={size * 2048}, type={kind}, uuid={uid(n)}, name=\"p{n}\"\n"
        for n, start, size, kind, _ in LAYOUT)
    subprocess.run([SFDISK, "--quiet", str(image)], input=script.encode(), check=True)
    # recognisable data at the start, middle and end of every partition
    with image.open("r+b") as handle:
        for n, start, size, _, _ in LAYOUT:
            for offset in (0, size // 2, size - 1):
                handle.seek((start + offset) * MiB)
                handle.write(f"partition-{n}-{offset}".encode() * 1000)
    return image


def digest(image: pathlib.Path, start_mib: int, size_mib: int) -> str:
    """Hash of a byte range of the sparse image: every block that holds data, with its
    position (the holes of a 20 GiB partition need not be read)."""
    low, high = start_mib * MiB, (start_mib + size_mib) * MiB
    total = hashlib.sha256()
    with image.open("rb") as handle:
        position = low
        while position < high:
            try:
                data = os.lseek(handle.fileno(), position, os.SEEK_DATA)
            except OSError:
                break
            if data >= high:
                break
            hole = min(os.lseek(handle.fileno(), data, os.SEEK_HOLE), high)
            block = os.pread(handle.fileno(), hole - data, data)
            if block.strip(b"\0"):
                total.update(f"{data}:{block.rstrip(bytes(1)).__len__()}".encode())
                total.update(block.rstrip(bytes(1)))
            position = hole
    return total.hexdigest()


def entries(image: pathlib.Path) -> dict[str, tuple]:
    found = checks.read_table(ImageRunner(image), str(image))
    return {p["uuid"].lower(): (p["start"], p["size"], p["type"].lower(), p.get("name"))
            for p in found["partitions"]}


def inventory_of(image: pathlib.Path) -> inv.Inventory:
    found = checks.read_table(ImageRunner(image), str(image))
    return image_inventory(image, found, {uid(n): fs for n, *_, fs in LAYOUT if fs})


def prepare(image: pathlib.Path, tmp_path: pathlib.Path, layout: str, partitions=None,
            keyfile: str = "", **disk):
    machine_ = inventory_of(image)
    request = {"device": str(image), "layout": layout, **disk}
    if layout != "erase":
        request["table"] = machine_.disks[0].fingerprint()
    if partitions:
        request["partitions"] = partitions
    plan = planning.build(request, machine_, CTX)
    runner = ImageRunner(image)
    checked = checks.CheckResult(table=checks.check_table(plan, runner))
    rundir = tmp_path / "run"
    rundir.mkdir()
    target = tmp_path / "mnt"
    executor = execute.Executor(plan, checked, runner,
                                execute.Secrets(passphrase=b"correct horse", keyfile=keyfile),
                                rundir, str(target))
    (target / "boot").mkdir(parents=True)
    return executor, runner, plan


def test_alongside_preserves_every_existing_partition_byte_for_byte(machine, tmp_path):
    before = entries(machine)
    hashes = {n: digest(machine, start, size) for n, start, size, *_ in LAYOUT}
    executor, runner, plan = prepare(machine, tmp_path, "alongside", swap="partition",
                                     swap_size_gib=2)
    state = executor.apply()
    after = entries(machine)
    assert {k: after[k] for k in before} == before
    assert len(after) == len(before) + 3
    assert {n: digest(machine, start, size) for n, start, size, *_ in LAYOUT} == hashes
    new = {executor.nodes[n.partuuid] for n in plan.create}
    for program in ("wipefs", "mkfs.fat", "mkfs.btrfs", "mkswap"):
        for argv in runner.ran(program):
            assert argv[-1] in new or argv[-1].startswith("/dev/mapper/samurai-"), argv
    assert state.facts["SAMURAI_ESP_SHARED"] == "0"
    assert state.crypttab and "/dev/urandom" in state.crypttab[0]


def test_manual_delete_create_keep_touches_only_listed_entries(machine, tmp_path):
    before = entries(machine)
    keep = {n: digest(machine, start, size) for n, start, size, *_ in LAYOUT if n != 3}
    executor, runner, plan = prepare(machine, tmp_path, "manual", [
        {"action": "delete", "partuuid": uid(3)},
        {"action": "keep", "partuuid": uid(4), "mount": "/home"},
        {"action": "create", "mount": "/", "filesystem": "ext4", "size_mib": 0, "encrypt": True},
        {"action": "create", "mount": "/boot", "filesystem": "fat32", "size_mib": 2048},
        {"action": "create", "filesystem": "unformatted", "size_mib": 100},
    ])
    executor.apply()
    after = entries(machine)
    assert uid(3) not in after
    assert {k: after[k] for k in (uid(1), uid(2), uid(4))} == {
        k: before[k] for k in (uid(1), uid(2), uid(4))}
    assert {n: digest(machine, start, size) for n, start, size, *_ in LAYOUT if n != 3} == keep
    formatted = [argv[-1] for argv in runner.ran("mkfs.fat") + runner.ran("mkfs.ext4")]
    assert executor.nodes[uid(4)] not in formatted
    raw = next(v for v in plan.volumes if v.filesystem == "unformatted")
    assert executor.nodes[raw.partuuid] not in [a[-1] for a in runner.ran("wipefs")]
    assert [argv[-1] for argv in runner.ran("mkfs.ext4")] == ["/dev/mapper/samurai-root"]


def test_resize_changes_only_the_size_of_that_entry(machine, tmp_path):
    before = entries(machine)
    executor, runner, _ = prepare(machine, tmp_path, "alongside", shrink=uid(3),
                                  shrink_to_gib=4, encryption=False)
    executor.apply()
    after = entries(machine)
    start, size, kind, name = before[uid(3)]
    assert after[uid(3)] == (start, 4 * 1024 * 2048, kind, name)
    assert {k: after[k] for k in (uid(1), uid(2), uid(4))} == {
        k: before[k] for k in (uid(1), uid(2), uid(4))}
    # the file system shrinks before its table entry does
    order = [argv for argv, _ in runner.calls
             if argv[0] == "ntfsresize" or (argv[0] == "sfdisk" and "-N" in argv)]
    assert order[0][0] == "ntfsresize" and order[1][0] == "sfdisk"


def test_erase_builds_exactly_the_planned_table_and_formats(machine, tmp_path):
    executor, runner, plan = prepare(machine, tmp_path, "erase")
    state = executor.apply()
    after = entries(machine)
    assert set(after) == {n.partuuid for n in plan.create}
    luks = [argv for argv in runner.ran("cryptsetup") if argv[1] == "luksFormat"]
    assert len(luks) == 1
    for option in ("--pbkdf", "argon2id", "--key-size", "512", "luks2"):
        assert option in luks[0]
    # the root volume has one key slot: the passphrase
    assert not [argv for argv in runner.ran("cryptsetup") if argv[1] == "luksAddKey"]
    assert not any(b"correct horse" in " ".join(argv).encode() for argv, _ in runner.calls)
    mounts = [argv for argv in runner.ran("mount")]
    assert any("fmask=0077,dmask=0077" in argv for argv in mounts)
    assert any("subvol=@snapshots,compress=zstd:1,noatime,discard=async" in argv
               for argv in mounts)
    assert state.facts["SAMURAI_ROOT_FSTYPE"] == "btrfs" and not state.crypttab


def test_encrypted_data_partition_gets_a_key_on_the_root(machine, tmp_path):
    executor, runner, _ = prepare(machine, tmp_path, "manual", [
        {"action": "delete", "partuuid": uid(3)},
        {"action": "format", "partuuid": uid(4), "mount": "/home", "filesystem": "btrfs",
         "encrypt": True},
        {"action": "create", "mount": "/", "filesystem": "btrfs", "size_mib": 0, "encrypt": True},
        {"action": "keep", "partuuid": uid(1), "mount": "/boot"},
    ])
    state = executor.apply()
    added = [argv for argv in runner.ran("cryptsetup") if argv[1] == "luksAddKey"]
    assert len(added) == 1 and added[0][-2] == executor.nodes[uid(4)]
    assert state.crypttab[0].startswith("samurai-home UUID=")
    key = tmp_path / "run" / "samurai-home.key"
    assert key.stat().st_mode & 0o777 == 0o600 and len(key.read_bytes()) == 4096
    # /home is its own partition: no @home subvolume
    created = [argv[-1] for argv in runner.ran("btrfs")]
    assert not any(path.endswith("/@home") for path in created)
    # a kept boot partition is shared: marker written, nothing formatted there
    assert state.facts["SAMURAI_ESP_SHARED"] == "1" and not runner.ran("mkfs.fat")
    assert "root=" in (tmp_path / "mnt/boot/EFI/samurai/install-owner").read_text()

    target = tmp_path / "newroot"
    (target / "etc").mkdir(parents=True)
    (target / "etc/fstab").write_text("# genfstab\n")
    execute.finalize(state, tmp_path / "run", target)
    assert (target / "etc/cryptsetup-keys.d/samurai-home.key").stat().st_mode & 0o777 == 0o600
    assert "samurai-home UUID=" in (target / "etc/crypttab").read_text()
    assert not key.exists()
    assert (target / "var/log/samurai/partition-table-before-install.sfdisk").read_text()


@pytest.mark.parametrize("swap, filesystem, command, line", [
    ("file", "btrfs", "btrfs", "/swap/swapfile none swap"),
    ("file", "ext4", "mkswap", "/swapfile none swap"),
    ("none", "btrfs", None, None)])
def test_swap_choices(machine, tmp_path, swap, filesystem, command, line):
    extra = {"swap_size_gib": 2} if swap == "file" else {}
    executor, runner, _ = prepare(machine, tmp_path, "erase", swap=swap, filesystem=filesystem,
                                  **extra)
    state = executor.apply()
    target = tmp_path / "newroot"
    (target / "etc").mkdir(parents=True)
    (target / "etc/fstab").write_text("")
    execute.finalize(state, tmp_path / "run", target)
    if command:
        assert any("mkswapfile" in argv or "--file" in argv for argv in runner.ran(command))
        assert line in (target / "etc/fstab").read_text()
    assert (target / execute.ZRAM_MASK).exists() == (swap == "none")


def test_a_table_that_differs_from_the_plan_stops_before_formatting(machine, tmp_path):
    executor, runner, _ = prepare(machine, tmp_path, "alongside")
    original = executor.edit_table

    def tamper():
        original()
        subprocess.run([SFDISK, "--quiet", "--no-reread", "--delete", str(machine), "4"],
                       check=True)
    executor.edit_table = tamper
    with pytest.raises(execute.ApplyError, match="not what was planned"):
        executor.apply()
    assert not runner.ran("mkfs.fat") and not runner.ran("cryptsetup")


def test_a_table_that_differs_from_the_review_is_refused(machine, tmp_path):
    machine_ = inventory_of(machine)
    plan = planning.build({"device": str(machine), "layout": "alongside",
                           "table": machine_.disks[0].fingerprint()}, machine_, CTX)
    subprocess.run([SFDISK, "--quiet", "--no-reread", "--delete", str(machine), "4"], check=True)
    with pytest.raises(planning.PlanError, match="does not match"):
        checks.check_table(plan, ImageRunner(machine))


def test_regions_beyond_the_tables_limit_are_refused(machine):
    # a disk copied to a larger one: the table still ends where the old disk did
    with machine.open("r+b") as handle:
        handle.truncate(IMAGE_MIB * 2 * MiB)
    machine_ = inventory_of(machine)
    plan = planning.build({"device": str(machine), "layout": "alongside",
                           "table": machine_.disks[0].fingerprint()}, machine_, CTX)
    with pytest.raises(planning.PlanError, match="only allows"):
        checks.check_table(plan, ImageRunner(machine))


def test_a_renumbered_table_is_refused(machine):
    machine_ = inventory_of(machine)
    plan = planning.build({"device": str(machine), "layout": "alongside",
                           "table": machine_.disks[0].fingerprint()}, machine_, CTX)

    class Renumbered(ImageRunner):
        def capture(self, argv):
            text = super().capture(argv)
            return text.replace('img4"', 'img9"')
    with pytest.raises(planning.PlanError, match="does not match"):
        checks.check_table(plan, Renumbered(machine))


# ------------------------------------------------------------------ the shared boot partition
def shared_plan(machine, tmp_path):
    _, _, plan = prepare(machine, tmp_path, "alongside", esp=uid(1))
    return plan, inventory_of(machine)


def esp_tree(tmp_path, files: dict[str, str]) -> pathlib.Path:
    root = tmp_path / "esp"
    root.mkdir()
    for name, text in files.items():
        path = root / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text)
    return root


@pytest.mark.parametrize("present", [
    "vmlinuz-linux", "VMLINUZ-LINUX", "initramfs-linux-fallback.img", "intel-ucode.img",
    "limine.conf", "boot/limine/limine.conf", "Limine/limine.conf"])
def test_another_systems_boot_files_are_never_overwritten(machine, tmp_path, present):
    plan, machine_ = shared_plan(machine, tmp_path)
    root = esp_tree(tmp_path, {present: "theirs", "EFI/Microsoft/Boot/bootmgfw.efi": "w"})
    with pytest.raises(planning.PlanError, match="another system"):
        checks.inspect_shared_esp(root, 900 * MiB, CTX, plan, machine_)


def test_a_full_boot_partition_is_refused(machine, tmp_path):
    plan, machine_ = shared_plan(machine, tmp_path)
    root = esp_tree(tmp_path, {"EFI/Microsoft/Boot/bootmgfw.efi": "w"})
    assert checks.inspect_shared_esp(root, 900 * MiB, CTX, plan, machine_) == []
    with pytest.raises(planning.PlanError, match="free"):
        checks.inspect_shared_esp(root, 100 * MiB, CTX, plan, machine_)
    assert checks.foreign_loaders(root) == ["Microsoft"]


def test_only_a_replaced_installs_leftovers_may_be_removed(machine, tmp_path):
    plan, machine_ = shared_plan(machine, tmp_path)
    gone = esp_tree(tmp_path, {"vmlinuz-linux": "old",
                               checks.OWNER_FILE: f"root={uid(77)}\n"})
    assert checks.inspect_shared_esp(gone, 900 * MiB, CTX, plan, machine_) == ["vmlinuz-linux"]
    (gone / checks.OWNER_FILE).write_text(f"root={uid(4)}\n")       # that install stays
    with pytest.raises(planning.PlanError, match="another Samurai"):
        checks.inspect_shared_esp(gone, 900 * MiB, CTX, plan, machine_)


# ------------------------------------------------------------------ busy devices, other ESPs
def test_a_device_the_kernel_calls_busy_stops_the_plan(machine, tmp_path):
    _, _, plan = prepare(machine, tmp_path, "erase")
    asked: list[str] = []
    checks.check_unused(plan, inventory_of(machine), asked.append)
    assert str(machine) in asked and len(asked) == len(LAYOUT) + 1

    def busy(path: str) -> None:
        if path.endswith("img4"):
            raise OSError(16, "Device or resource busy")
    with pytest.raises(planning.PlanError, match="in use"):
        checks.check_unused(plan, inventory_of(machine), busy)


def test_partitions_a_layout_does_not_name_are_not_probed(machine, tmp_path):
    _, _, plan = prepare(machine, tmp_path, "alongside")
    asked: list[str] = []
    checks.check_unused(plan, inventory_of(machine), asked.append)
    assert asked == [str(machine)]


def test_finalize_writes_the_chosen_swap_tuning(tmp_path):
    (tmp_path / "etc").mkdir()
    state = execute.State(zram_size_gib=32, zram_algorithm="lz4", swappiness=60)
    execute.finalize(state, tmp_path, tmp_path)
    zram = (tmp_path / execute.ZRAM_TUNE).read_text()
    assert "[zram0]\nzram-size = 32768\ncompression-algorithm = lz4\n" in zram
    assert "vm.swappiness = 60\n" in (tmp_path / execute.SWAPPINESS_CONF).read_text()
    assert not (tmp_path / execute.ZRAM_MASK).exists()
