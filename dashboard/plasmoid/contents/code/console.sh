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

id=${1:?session id}
if [ "$#" -gt 0 ]; then
    shift
fi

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

# A plain local console runs the user's own shell inside tmux; an ssh tab runs its command
# as the session's command, so reattaching shows the same thing either way.
exec "$tmux_bin" -L samurai-desktop new-session -A -s "samurai-$id" "$@"
