"""konsole-shell is the default terminal's command: the shell must be new-session's argument."""
import os
import pathlib
import subprocess

SCRIPT = pathlib.Path(__file__).resolve().parents[2] / "dashboard" / "console" / "konsole-shell"


def test_shell_belongs_to_new_session(tmp_path):
    log = tmp_path / "calls"
    fake = tmp_path / "tmux"
    fake.write_text(f'#!/bin/sh\nfor a in "$@"; do printf "%s\\n" "$a"; done >>"{log}"; echo END >>"{log}"\n')
    fake.chmod(0o755)
    env = {"PATH": f"{tmp_path}:{os.environ['PATH']}", "SHELL": "/bin/myshell"}
    subprocess.run(["sh", str(SCRIPT)], env=env, check=True)
    args = log.read_text().split("END\n")[-2].split("\n")
    start = args.index("new-session")
    assert args[start + 1] == "-s" and args[start + 3] == "/bin/myshell"
    assert args.count("/bin/myshell") == 1
