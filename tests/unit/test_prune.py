"""ci/prune.py keeps the newest ISO per flavour and everything that is not a rebuildable artefact."""
import os
import pathlib
import subprocess
import sys

PRUNE = pathlib.Path(__file__).resolve().parents[2] / "ci" / "prune.py"


def make(repo, rel, age):
    path = repo / rel
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text("x")
    os.utime(path, (1_000_000 - age, 1_000_000 - age))
    return path


def test_retention(tmp_path):
    old = make(tmp_path, "build/a/samurai-os-1-offline-x86_64.iso", 200)
    new = make(tmp_path, "build/b/samurai-os-2-offline-x86_64.iso", 100)
    online = make(tmp_path, "build/c/samurai-os-1-online-x86_64.iso", 300)
    log = make(tmp_path, "build/a/build.log", 200)
    disk = make(tmp_path, ".vm/test.qcow2", 1)
    run = [sys.executable, str(PRUNE), "--repo", str(tmp_path)]
    subprocess.run(run, check=True)
    assert old.exists() and disk.exists()           # dry run
    subprocess.run([*run, "--isos-only", "--apply"], check=True)
    assert not old.exists() and new.exists() and online.exists() and disk.exists()
    subprocess.run([*run, "--apply"], check=True)
    assert not disk.exists() and new.exists() and log.exists()
