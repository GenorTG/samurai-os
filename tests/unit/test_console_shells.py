# SPDX-FileCopyrightText: 2026 Samurai OS contributors
# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
"""Console tabs: the bash / zsh integration (recording, OSC 7, OSC 133) and console.sh's
ssh reconnect into the remote folder."""
import json
import os
import shutil
import subprocess
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[2]
SHELL = ROOT / "desktopd/shell"
CONSOLE = ROOT / "dashboard/plasmoid/contents/code/console.sh"
COMMANDS = "cd /tmp\necho \"hi \\\"x\\\"\"\n echo private\nfalse\nexit\n"


def run_shell(tmp_path, argv, env_extra):
    state = tmp_path / "st/samurai/console"
    state.mkdir(parents=True)
    (state / "abc.recording").touch()
    env = {"PATH": os.environ["PATH"], "HOME": str(tmp_path), "XDG_STATE_HOME": str(tmp_path / "st"),
           "SAMURAI_TAB": "abc", "TERM": "dumb", **env_extra}
    out = subprocess.run(argv, input=COMMANDS, capture_output=True, text=True, env=env, timeout=30).stdout
    lines = (state / "abc.rec").read_text().splitlines() if (state / "abc.rec").exists() else []
    return out, [json.loads(l) for l in lines]


def check(out, rec):
    assert [r["cmd"] for r in rec] == ["cd /tmp", 'echo "hi \\"x\\""', "false"]   # the private one is not there
    assert [r["status"] for r in rec] == [0, 0, 1]
    assert rec[-1]["cwd"] == "/tmp"
    assert "\x1b]7;file://" in out and "/tmp\x07" in out
    assert "\x1b]133;A\x07" in out and "\x1b]133;D;1\x07" in out


def test_bash(tmp_path):
    out, rec = run_shell(tmp_path, ["bash", "--rcfile", str(SHELL / "bashrc"), "-i"], {})
    check(out, rec)


def test_bash_keeps_user_rc(tmp_path):
    (tmp_path / ".bashrc").write_text("PROMPT_COMMAND='echo USER-PC'\n")
    out, rec = run_shell(tmp_path, ["bash", "--rcfile", str(SHELL / "bashrc"), "-i"], {})
    assert "USER-PC" in out
    check(out, rec)


@pytest.mark.skipif(shutil.which("zsh") is None, reason="zsh not installed (checked in an Arch container in CI)")
def test_zsh(tmp_path):
    out, rec = run_shell(tmp_path, ["zsh", "-i"], {"ZDOTDIR": str(SHELL / "zsh"), "SAMURAI_USER_ZDOTDIR": str(tmp_path)})
    check(out, rec)


def test_not_a_console_tab(tmp_path):
    out, rec = run_shell(tmp_path, ["bash", "--rcfile", str(SHELL / "bashrc"), "-i"], {"SAMURAI_TAB": ""})
    assert rec == [] and "\x1b]7;" not in out


def generated(tmp_path, *args, rcwd=None):
    bin_ = tmp_path / "bin"
    bin_.mkdir(exist_ok=True)
    (bin_ / "tmux").write_text('#!/bin/sh\ncase "$*" in *has-session*) exit 1;; esac\nexit 0\n')
    (bin_ / "systemd-run").write_text("#!/bin/sh\nexit 0\n")
    for f in bin_.iterdir():
        f.chmod(0o755)
    state = tmp_path / "st/samurai/console"
    state.mkdir(parents=True, exist_ok=True)
    if rcwd is not None:
        (state / "t1.rcwd").write_text(rcwd)
    env = {"PATH": f"{bin_}:{os.environ['PATH']}", "HOME": str(tmp_path), "XDG_STATE_HOME": str(tmp_path / "st")}
    subprocess.run(["sh", str(CONSOLE), "t1", *args], env=env, check=True, timeout=20)
    return (state / "t1.sh").read_text(), env, bin_


def test_ssh_reconnects_into_the_remote_folder(tmp_path):
    script, env, bin_ = generated(tmp_path, "ssh -p 22 me@host", rcwd="/srv/it's dir")
    (bin_ / "ssh").write_text('#!/bin/sh\nfor a; do printf "[%s]" "$a"; done; echo\n')
    (bin_ / "ssh").chmod(0o755)
    # run one round of the loop: the ssh call, then end at the "Enter" prompt (no stdin)
    out = subprocess.run(["sh", "-c", script], env=env, capture_output=True, text=True, stdin=subprocess.DEVNULL).stdout
    assert "[-t][-p][22][me@host][cd -- '/srv/it'\"'\"'s dir' 2>/dev/null; exec $SHELL -l]" in out
    assert "NOT a session on the remote machine" in script


def test_restored_tab_offers_the_hand_typed_ssh_again(tmp_path):
    state = tmp_path / "st/samurai/console"
    state.mkdir(parents=True)
    (state / "t1.scrollback").write_text("earlier\n")
    (state / "t1.ssh").write_text("ssh me@host")
    script, _, _ = generated(tmp_path)
    assert "Enter: reconnect" in script and "ssh me@host" in script
    assert '[ "$rc" -eq 0 ] && exit 0' in script   # logging out closes the tab


def test_restored_tab_ignores_an_ssh_line_with_shell_syntax(tmp_path):
    state = tmp_path / "st/samurai/console"
    state.mkdir(parents=True)
    (state / "t1.scrollback").write_text("earlier\n")
    (state / "t1.ssh").write_text("ssh me@host;rm -rf x")
    script, _, _ = generated(tmp_path)
    assert "rm -rf" not in script


@pytest.mark.parametrize("command", ["ssh me@host uptime", "ssh me@h;rm -rf x", "ssh 'me@host'"])
def test_ssh_with_own_command_or_syntax_is_left_alone(tmp_path, command):
    script, _, _ = generated(tmp_path, command, rcwd="/srv")
    assert "rdir=" not in script


def test_shell_tabs(tmp_path):
    script, _, _ = generated(tmp_path, "bash")
    assert script.strip().splitlines()[-1].startswith("exec ") and "bash" in script.strip().splitlines()[-1]
