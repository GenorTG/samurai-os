#!/usr/bin/env python3
"""Delete rebuildable build/VM leftovers of this checkout. Logs, notes and source stay.

    ci/prune.py                 dry run
    ci/prune.py --apply         delete
    --keep PATH (repeatable)    never delete this file or folder
    --keep-isos N               ISOs kept per flavour (default 1, env SAMURAI_KEEP_ISOS)
    --isos-only                 only remove superseded ISOs (what a finished build runs)
Kept automatically: the newest ISO of each flavour, build/srcdest (download cache), and anything a
running process has open. Folders owned by another user are listed, not forced.
"""
from __future__ import annotations

import argparse
import fnmatch
import os
import pathlib
import shutil
import subprocess
import sys

ROOTS = ("build", "dist", ".vm", ".tmp")
FILES = ("*.iso", "*.iso.[0-9]*", "*.qcow2", "*.img", "*.raw", "*.ppm", "*.pkg.tar.zst",
         "*.pkg.tar.zst.sig", "*.run", "*.tar.gz", "*.tar")
DIRS = ("work", "offline-pkgs", "target", "*target", "cargo-home", "repo", "repo.*", "lp",
        "assets-*", "mig-*", "localpkgs-*", "promote.*")


def busy() -> list[str]:
    """Paths under this user's running processes (open files and command lines)."""
    found: set[str] = set()
    for proc in pathlib.Path("/proc").glob("[0-9]*"):
        if int(proc.name) == os.getpid():
            continue
        try:
            found.update(a for a in (proc / "cmdline").read_bytes().decode(errors="ignore").replace(",", "\0")
                         .replace("=", "\0").split("\0") if a.startswith("/"))
            found.add(os.readlink(proc / "cwd"))
            for fd in (proc / "fd").iterdir():
                found.add(os.readlink(fd))
        except OSError:
            continue
    return list(found)


def size(path: pathlib.Path) -> int:
    out = subprocess.run(["du", "-s", "-B1", str(path)], capture_output=True, text=True).stdout
    return int(out.split()[0]) if out else 0


def all_isos(repo: pathlib.Path) -> list[pathlib.Path]:
    """Newest first. mkarchiso's work folders are not searched."""
    found = [*repo.glob("build/samurai-os-*.iso"), *repo.glob("build/*/samurai-os-*.iso")]
    return sorted(found, key=lambda p: p.stat().st_mtime, reverse=True)


def newest_isos(repo: pathlib.Path, count: int = 1) -> set[pathlib.Path]:
    kept: dict[str, list[pathlib.Path]] = {}
    for iso in all_isos(repo):
        flavour = kept.setdefault("offline" if "-offline-" in iso.name else "online", [])
        if len(flavour) < count:
            flavour.append(iso)
    return {iso for isos in kept.values() for iso in isos}


def candidates(repo: pathlib.Path):
    for root in ROOTS:
        base = repo / root
        if not base.is_dir():
            continue
        for current, dirs, files in os.walk(base):
            here = pathlib.Path(current)
            for name in list(dirs):
                if name == "srcdest" or (here / name).is_symlink():
                    dirs.remove(name)
                elif any(fnmatch.fnmatch(name, p) for p in DIRS):
                    dirs.remove(name)
                    yield here / name
            for name in files:
                if any(fnmatch.fnmatch(name, p) for p in FILES):
                    yield here / name


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--apply", action="store_true")
    parser.add_argument("--keep", action="append", default=[])
    parser.add_argument("--keep-isos", type=int, default=int(os.environ.get("SAMURAI_KEEP_ISOS", "1")))
    parser.add_argument("--isos-only", action="store_true")
    parser.add_argument("--repo", default=str(pathlib.Path(__file__).resolve().parents[1]))
    args = parser.parse_args(argv)
    repo = pathlib.Path(args.repo).resolve()
    keep = {pathlib.Path(k).resolve() for k in args.keep} | newest_isos(repo, max(1, args.keep_isos))
    used = busy()
    freed = 0
    blocked: list[pathlib.Path] = []
    for path in all_isos(repo) if args.isos_only else candidates(repo):
        text = str(path)
        if any(k == path or path in k.parents or k in path.parents for k in keep):
            continue
        if any(u == text or u.startswith(text + "/") for u in used):
            print(f"in use, kept: {path}")
            continue
        if path.is_dir() and path.stat().st_uid != os.getuid():
            blocked.append(path)
            continue
        bytes_ = size(path)
        if args.apply:
            try:
                shutil.rmtree(path) if path.is_dir() else path.unlink()
            except PermissionError:
                blocked.append(path)
                bytes_ -= size(path)
        freed += bytes_
        if bytes_ > 100_000_000:
            print(f"{'deleted' if args.apply else 'would delete'} {bytes_ / 1e9:6.1f} GB  {path}")
    print(f"{'freed' if args.apply else 'would free'}: {freed / 1e9:.1f} GB")
    for path in blocked:
        print(f"needs root: {path}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
