"""``samurai-disk``: the one door to the disk code (ADR-0012).

  samurai-disk probe [--json]               the disks, their partitions and fingerprints
  samurai-disk preview PROFILE [--json]     what a (possibly unfinished) layout would do
  samurai-disk wizard --out FILE ...        ask the disk questions in a terminal
  samurai-disk check PROFILE --rundir DIR   root: plan and check everything, write nothing
  samurai-disk apply PROFILE --rundir DIR   root: partition, format and mount at --target
  samurai-disk finalize --rundir DIR        root: fstab, crypttab and keys after pacstrap
  samurai-disk boot-entry --rundir DIR --bootloader NAME
                                            root: the firmware boot entry
  samurai-disk migrate-recover DEV [--dry-run]
                                            root: undo the renames of a cut-off migration
  samurai-disk migrate-done DEV             root: the migration finished

``probe``, ``preview`` and ``wizard`` change nothing and need no root. The LUKS passphrase is
read from stdin by ``apply``; it is never an argument, a variable of the environment or a file.
"""
from __future__ import annotations

import argparse
import json
import os
import pathlib
import re
import sys
import tempfile
import tomllib
from dataclasses import asdict

from . import bootentry, checks, execute, inventory as inv, plan as planning, wizard
from .request import RequestError
from .run import CommandError, Runner

KERNEL_RE = re.compile(r"^[a-z0-9][a-z0-9-]{0,63}$")
FAILURES = (planning.PlanError, RequestError, execute.ApplyError, CommandError, OSError,
            UnicodeDecodeError, tomllib.TOMLDecodeError, KeyError)


def log(line: str) -> None:
    print(f"samurai-disk: {line}", flush=True)


def memory_mib() -> int:
    try:
        for line in pathlib.Path("/proc/meminfo").read_text().splitlines():
            if line.startswith("MemTotal:"):
                return int(line.split()[1]) // 1024
    except (OSError, ValueError, IndexError):
        pass
    return 0


def load_profile(path: str) -> tuple[dict, planning.Context]:
    profile = tomllib.loads(pathlib.Path(path).read_text(encoding="utf-8"))
    boot = profile.get("boot", {})
    kernels = tuple(boot.get("kernels", ["linux"]))
    # they become file names on the boot partition
    if not all(isinstance(k, str) and KERNEL_RE.match(k) for k in kernels):
        raise planning.PlanError("boot.kernels must be kernel package names")
    context = planning.Context(kernels=kernels,
                               bootloader=boot.get("bootloader", "limine"),
                               memory_mib=memory_mib())
    return profile.get("disk", {}), context


def read_inventory(path: str) -> inv.Inventory:
    """The live machine, or (previews and tests only) a saved lsblk answer."""
    if path:
        return inv.parse(pathlib.Path(path).read_text(encoding="utf-8"))
    return inv.probe()


def describe_disks(inventory: inv.Inventory) -> list[dict]:
    out = []
    for disk in inventory.disks:
        out.append({
            "path": disk.path, "size": disk.size, "size_text": inv.format_size(disk.size),
            "model": disk.model, "transport": disk.transport, "removable": disk.removable,
            "table_type": disk.table_type, "blocked": disk.blocked,
            "table": disk.fingerprint(), "layout": planning.current_layout(disk),
            "partitions": [{**asdict(p), "description": p.describe(), "esp": p.esp,
                            "size_text": inv.format_size(p.size)} for p in disk.partitions]})
    return out


def preview(table: dict, inventory: inv.Inventory, context: planning.Context) -> dict:
    result: dict = {"error": "", "incomplete": "", "text": "", "destroys": [], "changes": [],
                    "keeps": [], "warnings": [], "disabled": [], "layout": [], "before": [],
                    "needs_passphrase": False}
    disk = inventory.disk(str(table.get("device", "")))
    if disk is not None:
        result["before"] = planning.current_layout(disk)
    try:
        plan = planning.build(table, inventory, context, draft=True)
    except (planning.PlanError, RequestError) as e:
        result["error"] = str(e)
        return result
    for key in ("destroys", "changes", "keeps", "warnings", "disabled", "incomplete"):
        result[key] = getattr(plan, key)
    result.update(text=plan.text(), layout=planning.planned_layout(plan),
                  needs_passphrase=plan.needs_passphrase)
    return result


def checked_plan(path: str, runner: Runner) -> tuple[planning.Plan, checks.CheckResult]:
    table, context = load_profile(path)
    inventory = inv.probe()
    plan = planning.build(table, inventory, context)
    return plan, checks.check(plan, context, inventory, runner)


def write_private(path: pathlib.Path, text: str) -> None:
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w", encoding="utf-8") as handle:
        handle.write(text)


def env_text(values: dict[str, str]) -> str:
    for key, value in values.items():
        if "\n" in value:
            raise execute.ApplyError(f"{key} is not a single line")
    return "".join(f"{key}={value}\n" for key, value in values.items())


def cmd_check(args: argparse.Namespace) -> int:
    plan, _ = checked_plan(args.profile, Runner(log))
    print(plan.text())
    write_private(pathlib.Path(args.rundir) / "disk-check.env", env_text({
        "SAMURAI_NEEDS_PASSPHRASE": "1" if plan.needs_passphrase else "0",
        "SAMURAI_TABLE": plan.disk.fingerprint(),
    }))
    return 0


def cmd_apply(args: argparse.Namespace) -> int:
    rundir = pathlib.Path(args.rundir)
    runner = Runner(log)
    secrets = execute.Secrets(keyfile=args.keyfile or "")
    plan, checked = checked_plan(args.profile, runner)
    if plan.disk.fingerprint() != args.expect_table:
        raise planning.PlanError(f"{plan.disk.path} changed after it was checked: start again")
    if plan.request.auto_unlock_keyfile and not secrets.keyfile:
        raise planning.PlanError("auto_unlock_keyfile needs --keyfile")
    if plan.needs_passphrase:
        # one line, without its newline; read before the first write
        secrets.passphrase = sys.stdin.buffer.readline().rstrip(b"\n")
        if len(secrets.passphrase) < 8:
            raise planning.PlanError("passphrase too short (minimum 8 characters)")
    executor = execute.Executor(plan, checked, runner, secrets, rundir, args.target)
    log(f"applying the layout to {plan.disk.path}")
    state = executor.apply()
    write_private(rundir / "disk.env", env_text(state.facts))
    write_private(rundir / "disk-state.json", json.dumps(asdict(state)))
    return 0


def cmd_finalize(args: argparse.Namespace) -> int:
    rundir = pathlib.Path(args.rundir)
    data = json.loads((rundir / "disk-state.json").read_text())
    data["keys"] = [tuple(k) for k in data["keys"]]
    execute.finalize(execute.State(**data), rundir, pathlib.Path(args.target))
    return 0


def cmd_boot_entry(args: argparse.Namespace) -> int:
    facts = json.loads((pathlib.Path(args.rundir) / "disk-state.json").read_text())["facts"]
    loader = bootentry.loader_for(args.bootloader, facts["SAMURAI_ESP_SHARED"] == "1")
    if not loader:
        log(f"{args.bootloader} writes its own firmware boot entry")
        return 0
    bootentry.create(Runner(log), facts["SAMURAI_ESP_DISK"], facts["SAMURAI_ESP_PARTNUM"],
                     facts["SAMURAI_ESP_PARTUUID"], loader)
    log(f"firmware boot entry {bootentry.LABEL} -> {loader}")
    return 0


def cmd_migrate_state(args: argparse.Namespace) -> int:
    """``migrate-recover`` / ``migrate-done`` on the old system's btrfs partition."""
    runner = Runner(log)
    top = pathlib.Path(tempfile.mkdtemp(prefix="samurai-disk-"))
    dry = args.command == "migrate-recover" and args.dry_run
    runner.run(["mount", "-o", "subvolid=5" + (",ro" if dry else ""), args.device, str(top)])
    try:
        if args.command == "migrate-done":
            execute.write_migrate_state(top, execute.finished_migrate_state(execute.read_migrate_state(top)))
            runner.run(["sync"])
        else:
            print(env_text(execute.recover_migration(top, runner, dry)), end="")
    finally:
        runner.run(["umount", str(top)])
        top.rmdir()
    return 0


def cmd_probe(args: argparse.Namespace) -> int:
    disks = describe_disks(read_inventory(args.inventory))
    if args.json:
        print(json.dumps(disks))
        return 0
    for disk in disks:
        print(f"{disk['path']}  {disk['size_text']}  {disk['model']}  "
              f"[{disk['table_type'] or 'no table'}]  table = \"{disk['table']}\""
              + (f"  ({disk['blocked']})" if disk["blocked"] else ""))
        for part in disk["partitions"]:
            print(f"    {part['description']}  partuuid = \"{part['partuuid']}\"")
    return 0


def cmd_preview(args: argparse.Namespace) -> int:
    table, context = load_profile(args.profile)
    if args.memory:
        context = planning.Context(context.kernels, context.bootloader, args.memory)
    result = preview(table, read_inventory(args.inventory), context)
    if args.json:
        print(json.dumps(result))
    else:
        print(result["error"] or result["text"])
        if result["incomplete"]:
            print(f"Not finished: {result['incomplete']}")
    return 1 if result["error"] or result["incomplete"] else 0


def cmd_wizard(args: argparse.Namespace) -> int:
    context = planning.Context(tuple(args.kernel or ["linux"]), args.bootloader, memory_mib())
    text = wizard.run(read_inventory(args.inventory), context)
    write_private(pathlib.Path(args.out), text)
    return 0


def parser() -> argparse.ArgumentParser:
    top = argparse.ArgumentParser(prog="samurai-disk", description=__doc__,
                                  formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = top.add_subparsers(dest="command", required=True)
    probe = sub.add_parser("probe")
    probe.add_argument("--json", action="store_true")
    probe.add_argument("--inventory", default="")
    probe.set_defaults(run=cmd_probe, root=False)
    view = sub.add_parser("preview")
    view.add_argument("profile")
    view.add_argument("--json", action="store_true")
    view.add_argument("--inventory", default="")
    view.add_argument("--memory", type=int, default=0)
    view.set_defaults(run=cmd_preview, root=False)
    ask = sub.add_parser("wizard")
    ask.add_argument("--out", required=True)
    ask.add_argument("--bootloader", default="limine")
    ask.add_argument("--kernel", action="append")
    ask.add_argument("--inventory", default="")
    ask.set_defaults(run=cmd_wizard, root=False)
    for name, run in (("check", cmd_check), ("apply", cmd_apply)):
        command = sub.add_parser(name)
        command.add_argument("profile")
        command.add_argument("--rundir", required=True)
        if name == "apply":
            command.add_argument("--target", default="/mnt")
            command.add_argument("--keyfile", default="")
            command.add_argument("--expect-table", required=True)
        command.set_defaults(run=run, root=True)
    done = sub.add_parser("finalize")
    done.add_argument("--rundir", required=True)
    done.add_argument("--target", default="/mnt")
    done.set_defaults(run=cmd_finalize, root=True)
    entry = sub.add_parser("boot-entry")
    entry.add_argument("--rundir", required=True)
    entry.add_argument("--bootloader", required=True)
    entry.set_defaults(run=cmd_boot_entry, root=True)
    for name in ("migrate-recover", "migrate-done"):
        command = sub.add_parser(name)
        command.add_argument("device")
        if name == "migrate-recover":
            command.add_argument("--dry-run", action="store_true")
        command.set_defaults(run=cmd_migrate_state, root=True)
    return top


def main(argv: list[str] | None = None) -> int:
    args = parser().parse_args(argv)
    if args.root and os.geteuid() != 0:
        print(f"samurai-disk {args.command} must run as root", file=sys.stderr)
        return 2
    try:
        return args.run(args)
    except FAILURES as e:
        print(f"FATAL: disk: {e}", file=sys.stderr, flush=True)
        return 1
    except (KeyboardInterrupt, EOFError):
        print("FATAL: disk: aborted", file=sys.stderr)
        return 1
