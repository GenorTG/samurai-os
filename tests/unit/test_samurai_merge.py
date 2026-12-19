# SPDX-FileCopyrightText: 2026 Samurai OS contributors
# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
"""samurai-merge: the walk through pending files and what the root helper refuses."""
import os
import subprocess
from pathlib import Path

import pytest

MERGE = Path(__file__).resolve().parents[2] / "dashboard/merge"


def script(path, body):
    path.write_text("#!/bin/sh\n" + body)
    path.chmod(0o755)
    return str(path)


@pytest.fixture
def system(tmp_path):
    etc = tmp_path / "etc"
    etc.mkdir()
    (etc / "a.conf").write_text("mine\n")
    (etc / "a.conf.pacnew").write_text("theirs\n")
    (etc / "secret").write_text("no\n")
    pacdiff = script(tmp_path / "pacdiff", f"ls {etc}/*.pacnew 2>/dev/null\n")
    env = {**os.environ, "SAMURAI_MERGE_PACDIFF": pacdiff, "XDG_RUNTIME_DIR": str(tmp_path),
           "SAMURAI_MERGE_ROOT": f"bash {MERGE / 'samurai-merge-root'}",
           # "merge" one line into the kept side
           "SAMURAI_MERGE_MELD": script(tmp_path / "meld", 'echo merged >> "$5"\n')}
    return tmp_path, etc, env


def run_merge(tmp_path, env, answer):
    env["SAMURAI_MERGE_DIALOG"] = script(
        tmp_path / "dialog", f'case "$*" in *--yesnocancel*) exit {answer};; esac\nexit 0\n')
    subprocess.run(["bash", str(MERGE / "samurai-merge")], env=env, check=True, timeout=30)


def test_save_writes_the_kept_side_and_removes_pacnew(system):
    tmp_path, etc, env = system
    run_merge(tmp_path, env, 0)
    assert (etc / "a.conf").read_text() == "mine\nmerged\n"
    assert (etc / "a.conf.samurai-bak").read_text() == "mine\n"
    assert not (etc / "a.conf.pacnew").exists()
    assert not list(tmp_path.glob("samurai-merge.*"))   # private copies are gone


@pytest.mark.parametrize("answer", [1, 2])
def test_skip_and_stop_change_nothing(system, answer):
    tmp_path, etc, env = system
    run_merge(tmp_path, env, answer)
    assert (etc / "a.conf").read_text() == "mine\n"
    assert (etc / "a.conf.pacnew").exists()


@pytest.mark.parametrize("args", [["read", "secret"], ["apply", "a.conf"], ["apply", "secret.pacnew"]])
def test_root_helper_refuses_anything_not_pending(system, args):
    _, etc, env = system
    done = subprocess.run(["bash", str(MERGE / "samurai-merge-root"), args[0], str(etc / args[1])],
                          env=env, input="x", capture_output=True, text=True)
    assert done.returncode == 2 and done.stdout == ""
    assert (etc / "a.conf").read_text() == "mine\n"
