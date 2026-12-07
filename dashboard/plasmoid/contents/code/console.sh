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
    st=${XDG_STATE_HOME:-$HOME/.local/state}/samurai/console
    case $id in *[!A-Za-z0-9]*) ;; *) rm -f "$st/$id.scrollback" "$st/$id.cwd" "$st/$id.sh" "$st/$id.bash_history" ;; esac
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

# The tmux server gets its own systemd scope (and a keeper session so it never exits
# empty). Started from plasmashell it lived in plasmashell's cgroup, so every shell restart
# or crash killed every console tab.
if ! "$tmux_bin" -L samurai-desktop has-session -t samurai-keeper 2>/dev/null; then
    systemd-run --user --scope --collect --quiet --unit="samurai-console-$(date +%s%N)" \
        "$tmux_bin" -L samurai-desktop new-session -d -s samurai-keeper -n keeper "sleep infinity" \
        >/dev/null 2>&1 || true
fi

# ---- persistence (samurai-desktopd keeps <id>.cwd and <id>.scrollback, secrets scrubbed)
# A tab whose tmux session still exists is attached as it is. A tab recreated after a
# logout or reboot gets its old output printed read-only above a fresh prompt, in its old
# directory, with its own shell history -- and nothing it ran is run again: a command tab
# (ssh, an AI tool) waits for Enter before it starts.
state_dir=${XDG_STATE_HOME:-$HOME/.local/state}/samurai/console
mkdir -p "$state_dir"
cwd=$HOME
[ -r "$state_dir/$id.cwd" ] && cwd=$(cat "$state_dir/$id.cwd")
[ -d "$cwd" ] || cwd=$HOME
restore=0
if ! "$tmux_bin" -L samurai-desktop has-session -t "samurai-$id" 2>/dev/null && [ -s "$state_dir/$id.scrollback" ]; then
    restore=1
fi
session_script=$state_dir/$id.sh
{
    if [ "$restore" -eq 1 ]; then
        printf "printf '\\033[2m'; cat %s; printf '\\033[0m\\n\\033[1;33m%%s\\033[0m\\n' %s\n" \
            "'$state_dir/$id.scrollback'" "'-- restored: earlier output above, nothing was run again --'"
    fi
    if [ "$#" -gt 0 ]; then
        # The command cannot be appended to the tmux one-liner: tmux runs that string with
        # the user's login shell, and fish rejects POSIX-only syntax. The whole script is
        # written out and run by sh. When the command ends the tab says so and waits; it
        # used to drop into a local shell in a tab still named after the remote host.
        if [ "$restore" -eq 1 ]; then
            printf "printf '%%s\\n' 'Enter: start it again   s + Enter: a local shell here   Ctrl+D: close this tab'\n"
            printf 'IFS= read -r ans || exit 0\n'
            printf 'case $ans in s|S) exec %s ;; esac\n' "${SHELL:-/bin/sh}"
        fi
        printf 'while :; do\n'
        printf '%s\n' "$*"
        printf 'rc=$?\n'
        case "$*" in
        ssh\ * | *" ssh "* | *"/ssh "*) remote=" This is NOT a session on the remote machine." ;;
        *) remote="" ;;
        esac
        printf "printf '\\n\\033[1;33m%%s\\033[0m\\n' \"The command ended (exit \$rc).%s\"\n" "$remote"
        printf "printf '%%s\\n' 'Enter: run it again   s + Enter: a local shell here   Ctrl+D: close this tab'\n"
        printf 'IFS= read -r ans || exit 0\n'
        printf 'case $ans in s|S) exec %s ;; esac\n' "${SHELL:-/bin/sh}"
        printf 'done\n'
    else
        printf 'exec %s\n' "${SHELL:-/bin/sh}"
    fi
} > "$session_script"
# per-tab shell history; fish never saves a command typed with a leading space, and the
# daemon drops history lines that look like secrets
exec "$tmux_bin" -L samurai-desktop new-session -A -s "samurai-$id" -c "$cwd" \
    -e "fish_history=samurai_$id" -e "HISTFILE=$state_dir/$id.bash_history" \
    "sh '$session_script'"
