# SPDX-FileCopyrightText: 2026 Samurai OS contributors
# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
"""Console tabs: pointer moves and wheel turns never reach the shell as text.

A real tmux server, configured by console.sh's own commands, is fed the SGR mouse bytes
QMLTermWidget sends. Before the fix a mouse mode left on in the pane (a crashed htop, a
dropped ssh) made tmux hand `^[[<35;..M` to the shell on every move (2026-12-09)."""
import os
import pty
import re
import select
import shutil
import subprocess
import time
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[2]
CONSOLE = ROOT / "dashboard/plasmoid/contents/code/console.sh"
SHELL = ROOT / "desktopd/shell"
RESET = "\033[?1000l\033[?1002l\033[?1003l\033[?1005l\033[?1006l\033[?1015l"
# motion, wheel up, click press + release (SGR 1006, as QMLTermWidget sends them)
EVENTS = [b"\x1b[<35;10;5M", b"\x1b[<64;10;5M", b"\x1b[<0;10;5M", b"\x1b[<0;10;5m"]
pytestmark = pytest.mark.skipif(not shutil.which("tmux"), reason="tmux not installed")


def tmux_commands():
    """the tmux set commands console.sh runs on the samurai-desktop server"""
    lines = [l for l in CONSOLE.read_text().splitlines()
             if l.startswith('"$tmux_bin" -L samurai-desktop') and " set " in l]
    assert lines, "console.sh no longer configures the server"
    return [re.sub(r'^"\$tmux_bin" -L samurai-desktop (start-server \\; )?', "", l).split(" >/dev/null")[0]
            for l in lines]


def drive(tmp_path, pane_cmd):
    sock = f"samurai-mouse-test-{os.getpid()}-{time.monotonic_ns()}"
    conf = tmp_path / "tmux.conf"
    conf.write_text("\n".join(c.replace(" \\; ", "\n") for c in tmux_commands()) + "\n")
    pid, fd = pty.fork()
    if pid == 0:
        os.environ["TERM"] = "xterm-256color"
        os.execvp("tmux", ["tmux", "-L", sock, "-f", str(conf), "new-session", "-x", "80", "-y", "24", pane_cmd])

    def pump(t):
        end = time.time() + t
        while time.time() < end:
            if select.select([fd], [], [], 0.05)[0]:
                try:
                    os.read(fd, 65536)
                except OSError:
                    return
    try:
        pump(1.5)
        for ev in EVENTS:
            os.write(fd, ev)
            pump(0.3)
        os.write(fd, b"q")       # leave copy mode if the wheel entered it
        pump(0.3)
        os.write(fd, b"END\r")
        pump(0.5)
        flags = subprocess.run(["tmux", "-L", sock, "display", "-p", "-t", "0", "#{mouse_any_flag}"],
                               capture_output=True, text=True).stdout.strip()
        screen = subprocess.run(["tmux", "-L", sock, "capture-pane", "-p", "-t", "0"],
                                capture_output=True, text=True).stdout
        return flags, screen
    finally:
        subprocess.run(["tmux", "-L", sock, "kill-server"], capture_output=True)
        os.close(fd)
        os.waitpid(pid, 0)


def test_server_has_mouse_on():
    assert any("mouse on" in c for c in tmux_commands())


def test_stale_mode_is_reset_and_nothing_is_typed(tmp_path):
    # a program turned SGR any-motion reporting on and died; the shell's prompt then resets it
    flags, screen = drive(tmp_path, f"printf '\\033[?1003h\\033[?1006h'; printf '{RESET}'; cat -v")
    assert flags == "0"
    assert "^[[<" not in screen and "END" in screen


def test_program_that_asks_still_gets_the_mouse(tmp_path):
    flags, screen = drive(tmp_path, "printf '\\033[?1003h\\033[?1006h'; cat -v")
    assert flags == "1"
    assert "^[[<35;10;5M" in screen and "^[[<64;10;5M" in screen


@pytest.mark.parametrize("path", ["bashrc", "zsh/.zshrc"])
def test_shells_reset_mouse_at_every_prompt(path):
    assert "\\033[?1003l\\033[?1005l\\033[?1006l" in (SHELL / path).read_text()


def test_fish_resets_mouse_at_every_prompt():
    assert "\\e[?1003l\\e[?1005l\\e[?1006l" in (ROOT / "desktopd/fish/samurai-console.fish").read_text()


def test_bash_prompt_emits_reset(tmp_path):
    env = {"PATH": os.environ["PATH"], "HOME": str(tmp_path), "SAMURAI_TAB": "abc", "TERM": "dumb",
           "XDG_STATE_HOME": str(tmp_path / "st")}
    out = subprocess.run(["bash", "--rcfile", str(SHELL / "bashrc"), "-i"], input="true\nexit\n",
                         capture_output=True, text=True, env=env, timeout=30).stdout
    assert RESET in out


def test_command_loop_resets_after_the_command(tmp_path):
    from test_console_shells import generated
    script, env, bin_ = generated(tmp_path, "ssh me@host")
    (bin_ / "ssh").write_text("#!/bin/sh\nprintf '\\033[?1003h\\033[?1006h'; exit 255\n")
    (bin_ / "ssh").chmod(0o755)
    out = subprocess.run(["sh", "-c", script], env=env, capture_output=True, text=True,
                         stdin=subprocess.DEVNULL).stdout
    assert out.rfind(RESET) > out.rfind("\033[?1006h")
