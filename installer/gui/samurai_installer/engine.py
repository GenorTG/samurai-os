"""The wizard's only door to the install engine: the validator, the planner, the app
catalog and the password hash. All fixed argv; secrets travel on stdin only."""
from __future__ import annotations

import json
import os
import pathlib
import subprocess
import tempfile
from dataclasses import dataclass


@dataclass(frozen=True)
class Tools:
    """Where the engine's programs live (the live ISO by default; tests override)."""
    validator: tuple[str, ...] = ("/usr/local/bin/validate-profile.py",)
    planner: tuple[str, ...] = ("/usr/local/bin/samurai-profile-plan",)
    apps: tuple[str, ...] = ("/usr/local/bin/samurai-apps",)
    openssl: tuple[str, ...] = ("openssl",)
    disk: tuple[str, ...] = ("/usr/lib/samurai-installer/disk/samurai-disk",)

    @staticmethod
    def from_checkout(repo: pathlib.Path) -> "Tools":
        py = "python3"
        return Tools(validator=(py, str(repo / "installer" / "validate-profile.py")),
                     planner=(py, str(repo / "installer" / "samurai-profile-plan")),
                     apps=(py, str(repo / "updates" / "samurai-apps")),
                     disk=(py, str(repo / "installer" / "disk" / "samurai-disk")))


class EngineError(RuntimeError):
    pass


def _run(argv: list[str], stdin: str | None = None) -> subprocess.CompletedProcess[str]:
    try:
        return subprocess.run(argv, input=stdin, capture_output=True, text=True, timeout=60,
                              check=False)
    except (OSError, subprocess.SubprocessError) as e:
        raise EngineError(f"cannot run {argv[0]}: {e}") from e


def hash_password(tools: Tools, password: str) -> str:
    done = _run([*tools.openssl, "passwd", "-6", "-stdin"], stdin=password + "\n")
    value = done.stdout.strip()
    if done.returncode != 0 or not value.startswith("$6$"):
        raise EngineError("could not hash the password")
    return value


def _with_profile(text: str, argv: list[str]) -> subprocess.CompletedProcess[str]:
    """Run ``argv <file>`` on a private (0600) temporary copy of the profile."""
    runtime = os.environ.get("XDG_RUNTIME_DIR") or None
    with tempfile.TemporaryDirectory(prefix="samurai-installer-", dir=runtime) as directory:
        path = pathlib.Path(directory) / "install-profile.toml"
        write_private(path, text)
        return _run([*argv, str(path)])


def validate(tools: Tools, text: str) -> str:
    """"" when the validator accepts the profile, else its reason."""
    done = _with_profile(text, list(tools.validator))
    if done.returncode == 0:
        return ""
    reason = done.stderr.strip().splitlines()
    return reason[-1].removeprefix("VALIDATION ERROR: ") if reason else "validation failed"


def plan(tools: Tools, text: str, offline: bool, nvidia: bool, amd: bool,
         cuda_gpu: bool = False) -> dict:
    argv = [*tools.planner, "--json"]
    argv += ["--offline"] if offline else []
    argv += ["--nvidia"] if nvidia else []
    argv += ["--amd"] if amd else []
    argv += ["--cuda-gpu"] if cuda_gpu else []
    done = _with_profile(text, argv)
    try:
        if done.returncode != 0:
            raise ValueError(done.stderr.strip())
        return json.loads(done.stdout)
    except ValueError as e:
        raise EngineError(f"the planner failed: {e}") from e


def disk_probe(tools: Tools, inventory: str = "") -> dict[str, dict]:
    """Every disk with its partitions, free space and fingerprint, by device path."""
    argv = [*tools.disk, "probe", "--json"]
    argv += ["--inventory", inventory] if inventory else []
    done = _run(argv)
    try:
        return {d["path"]: d for d in json.loads(done.stdout)}
    except (ValueError, KeyError, TypeError) as e:
        raise EngineError(f"cannot read the disks: {done.stderr.strip() or e}") from e


def disk_preview(tools: Tools, text: str, inventory: str = "", memory: int = 0) -> dict:
    """What the profile's disk layout would do (``samurai-disk preview``, no root, no
    writes). The result's "error" and "incomplete" say why it cannot be installed."""
    argv = [*tools.disk, "preview", "--json"]
    argv += ["--inventory", inventory] if inventory else []
    argv += ["--memory", str(memory)] if memory else []
    done = _with_profile(text, argv)
    try:
        result = json.loads(done.stdout)
        result["error"], result["incomplete"]  # noqa: B018 (shape check)
        return result
    except (ValueError, KeyError, TypeError) as e:
        raise EngineError(f"the disk planner failed: {done.stderr.strip() or e}") from e


def catalog(tools: Tools) -> list[dict]:
    """Catalog apps: [{id, name, category, category_name, packages, description, owner,
    included, docker_conflict}]. The last three come from the planner: ``owner`` names the page
    that decides an app, ``included`` ("all" | "desktop" | "kde") one that is always there."""
    # list --json needs pacman for install states; on the live medium it is there
    done = _run([*tools.apps, "list", "--json"])
    cats = _run([*tools.apps, "categories", "--json"])
    owners = _run([*tools.planner, "--app-owners"])
    try:
        ownership = json.loads(owners.stdout)
        owned, included = ownership["owned"], ownership["included"]
        conflicts = ownership["docker_conflicts"]
        apps = json.loads(done.stdout)["apps"]
        names = {c["id"]: c["name"] for c in json.loads(cats.stdout)["categories"]}
    except (ValueError, KeyError, TypeError) as e:
        raise EngineError(f"the app catalog is unusable: {done.stderr.strip() or e}") from e
    return [{"id": a["id"], "name": a["name"], "category": a["category"],
             "category_name": names.get(a["category"], a["category"]),
             "packages": ", ".join(p["name"] for p in a.get("packages", [])),
             "description": a.get("description", ""), "owner": owned.get(a["id"], ""),
             "included": included.get(a["id"], ""), "docker_conflict": a["id"] in conflicts}
            for a in apps]


def write_private(path: pathlib.Path, text: str) -> None:
    """Atomically write a 0600 file (profiles may carry a password hash)."""
    fd, tmp = tempfile.mkstemp(prefix=".profile-", dir=path.parent)   # created 0600
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as handle:
            handle.write(text)
        os.replace(tmp, path)
    except BaseException:
        pathlib.Path(tmp).unlink(missing_ok=True)
        raise
