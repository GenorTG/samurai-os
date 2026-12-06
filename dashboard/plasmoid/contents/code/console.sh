#!/bin/sh
# SPDX-FileCopyrightText: 2026 Samurai OS contributors
# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
#
# The console pane's session container.
#
# The terminal widget can start a program but cannot hand it arguments, so each tab gets a
# two-line launcher that calls this script with its session id -- the only thing the
# launcher carries. Everything else (the private tmux server, the session name, the command
# an ssh tab runs) is decided here, in one reviewed place, so no user-supplied text is ever
# spliced into a generated script.
#
#   console.sh <id> [command]
#
# An existing session is attached, never restarted: closing a tab or restarting the desktop
# leaves work in progress alive.
set -eu

command=${1:?session or command}
if [ "$#" -gt 0 ]; then
    shift
fi

# Closing a tab has to take its session with it, or every closed ssh tab leaves a shell
# behind on the private tmux server.
if [ "$command" = "close" ]; then
    id=${1:?session id}
    tmux_bin=$(command -v tmux 2>/dev/null || true)
    [ -n "$tmux_bin" ] || tmux_bin=$HOME/.local/tmux/usr/bin/tmux
    [ -x "$tmux_bin" ] || exit 0
    exec "$tmux_bin" -L samurai-desktop kill-session -t "samurai-$id" 2>/dev/null
fi

id=$command

tmux_bin=$(command -v tmux 2>/dev/null || true)
if [ -z "$tmux_bin" ]; then
    for candidate in "$HOME/.local/tmux/usr/bin/tmux" /usr/local/bin/tmux; do
        if [ -x "$candidate" ]; then
            tmux_bin=$candidate
            break
        fi
    done
fi
if [ -z "$tmux_bin" ]; then
    printf 'samurai: tmux is missing, so the console cannot start a session\r\n' >&2
    exec /bin/sh
fi

# The grid widget and its full-screen zoom attach to the same session at the same time.
# tmux sizes a window to its smallest client by default, so the zoomed console used only
# the grid widget's corner. "latest" was not enough either: the hidden grid copy resizes
# after the zoomed one, so a new tab opened zoomed got 6 rows and a screen of dots (QA
# 2026-12-06). Size to the largest client: the hidden copy shows a cropped view nobody
# sees, and when the zoom closes its client detaches and the window shrinks back.
# A window carrying its own `window-size manual` (any earlier resize-window does that) stays
# pinned at that size forever, so per-window overrides are cleared too.
"$tmux_bin" -L samurai-desktop start-server \; set -gw window-size largest \; set -gw aggressive-resize on >/dev/null 2>&1
for w in $("$tmux_bin" -L samurai-desktop list-windows -a -F '#{window_id}' 2>/dev/null); do
    "$tmux_bin" -L samurai-desktop set -wu -t "$w" window-size >/dev/null 2>&1
done

# A plain local console runs the user's own shell inside tmux. An ssh tab runs its command
# and then leaves a shell behind in the same session: a tab that dies the moment ssh exits
# is a dead tab, and Konsole's "keep open" behaviour is the one people expect.
#
# The command cannot be appended to the tmux one-liner: tmux runs that string with the
# user's login shell, and fish rejects POSIX-only syntax like ${SHELL:-/bin/sh}, which
# killed the session instantly. The whole session script is written out and run by sh, so
# quoting stays out of the picture and the shell that comes back is the real login shell.
if [ "$#" -gt 0 ]; then
    state_dir=${XDG_STATE_HOME:-$HOME/.local/state}/samurai/console
    mkdir -p "$state_dir"
    session_script=$state_dir/$id.sh
    # When the command ends the tab says so and waits. It used to drop straight into a
    # local shell in a tab still named after the remote host: after a failed ssh login
    # that looked exactly like being logged in there (QA 2026-12-06).
    {
        printf 'while :; do\n'
        printf '%s\n' "$*"
        printf 'rc=$?\n'
        printf "printf '\\n\\033[1;33m%%s\\033[0m\\n' \"The command ended (exit \$rc). This is NOT a session on the remote machine.\"\n"
        printf "printf '%%s\\n' 'Enter: run it again   s + Enter: a local shell here   Ctrl+D: close this tab'\n"
        printf 'IFS= read -r ans || exit 0\n'
        printf 'case $ans in s|S) exec %s ;; esac\n' "${SHELL:-/bin/sh}"
        printf 'done\n'
    } > "$session_script"
    exec "$tmux_bin" -L samurai-desktop new-session -A -s "samurai-$id" \
        "sh '$session_script'"
fi

exec "$tmux_bin" -L samurai-desktop new-session -A -s "samurai-$id"
