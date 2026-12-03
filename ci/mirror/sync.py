#!/usr/bin/env python3
"""Mirror the published [samurai] channels from GitHub Releases into a static web root.

  ci/mirror/sync.py WEBROOT [--keyring pkgbuilds/samurai-keyring/build-key.txt]

Layout served: WEBROOT/samurai/x86_64 and WEBROOT/samurai-testing/x86_64 (symlinks to the
current snapshot). A snapshot goes live only when every file has the size GitHub reports and
the database signature verifies against our key; the swap is one rename, so a client never
sees a database from one build with packages from another. Python stdlib + gpg.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import os
import pathlib
import shutil
import subprocess
import sys
import tempfile
import urllib.request

REPO = "GenorTG/samurai-repo"
CHANNELS = {"x86_64": ("samurai", "samurai.db"), "x86_64-testing": ("samurai-testing", "samurai-testing.db")}


def fetch(url: str):
    return urllib.request.urlopen(urllib.request.Request(url, headers={"User-Agent": "samurai-mirror"}), timeout=120)


def assets(channel: str) -> list[dict]:
    with fetch(f"https://api.github.com/repos/{REPO}/releases/tags/{channel}") as r:
        found = json.load(r)["assets"]
    for a in found:
        if "/" in a["name"] or a["name"].startswith("."):
            raise SystemExit(f"refusing asset name {a['name']!r}")
    return found


def verify(directory: pathlib.Path, db: str, keyring: pathlib.Path) -> None:
    with tempfile.TemporaryDirectory() as home:
        base = ["gpg", "--batch", "--homedir", home]
        subprocess.run([*base, "--import", str(keyring)], check=True, capture_output=True)
        subprocess.run([*base, "--verify", str(directory / f"{db}.sig"), str(directory / db)],
                       check=True, capture_output=True)


def sync(root: pathlib.Path, channel: str, keyring: pathlib.Path) -> str:
    name, db = CHANNELS[channel]
    listing = assets(channel)
    stamp = hashlib.sha256("".join(sorted(f"{a['name']}:{a['id']}:{a['size']}" for a in listing))
                           .encode()).hexdigest()[:16]
    parent = root / name
    parent.mkdir(parents=True, exist_ok=True)
    live, target = parent / "x86_64", parent / f"snapshot-{stamp}"
    if live.is_symlink() and os.readlink(live) == target.name and target.is_dir():
        return f"{channel}: up to date"
    shutil.rmtree(target, ignore_errors=True)
    target.mkdir()
    for a in listing:
        out = target / a["name"]
        old = live / a["name"]
        # package files never change bytes under one name: reuse what we have
        if ".pkg.tar" in a["name"] and old.is_file() and old.stat().st_size == a["size"]:
            os.link(old, out)
            continue
        with fetch(a["browser_download_url"]) as r, out.open("wb") as f:
            shutil.copyfileobj(r, f)
        if out.stat().st_size != a["size"]:
            raise SystemExit(f"{channel}: {a['name']} is incomplete")
    verify(target, db, keyring)
    swap = parent / ".x86_64.new"
    swap.unlink(missing_ok=True)
    swap.symlink_to(target.name)
    os.replace(swap, live)
    for stale in parent.glob("snapshot-*"):
        if stale != target:
            shutil.rmtree(stale, ignore_errors=True)
    return f"{channel}: updated ({len(listing)} files)"


def main() -> int:
    p = argparse.ArgumentParser()
    p.add_argument("webroot", type=pathlib.Path)
    p.add_argument("--keyring", type=pathlib.Path,
                   default=pathlib.Path(__file__).resolve().parents[2] / "pkgbuilds/samurai-keyring/build-key.txt")
    args = p.parse_args()
    for channel in CHANNELS:
        print(sync(args.webroot, channel, args.keyring), flush=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())
