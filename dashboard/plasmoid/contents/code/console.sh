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

# `ssh [options] destination` with no remote command: only then can a reconnect add one
# (the tab's command arrives as one string: split on blanks, and anything with quotes or
# shell syntax is left alone)
ssh_plain() {
    case "$*" in *[\'\"\`\$\;\&\|\<\>\(\)\\]*) return 1 ;; esac
    set -f
    # shellcheck disable=SC2048,SC2086
    set -- $*
    set +f
    [ "$#" -ge 2 ] && [ "$1" = ssh ] || return 1
    shift
    while [ "$#" -gt 0 ]; do
        case $1 in
        --) shift; break ;;
        -[bcDEeFIiJLlmOoPpQRSWw]) shift 2 ;;
        -*) shift ;;
        *) break ;;
        esac
    done
    [ "$#" -eq 1 ]
}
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
    case $id in *[!A-Za-z0-9]*) ;; *) rm -f "$st/$id.ssh" "$st/$id.scrollback" "$st/$id.cwd" "$st/$id.sh" "$st/$id.bash_history" "$st/$id.zsh_history" "$st/$id.rcwd" "$st/$id.rec" "$st/$id.recording" ;; esac
    exec "$tmux_bin" -L samurai-desktop kill-session -t "samurai-$id" 2>/dev/null
fi

# `ended <id>`: the widget's tmux client stopped. "exited" = the tab's own program ended (Ctrl+D,
# exit), so the tab closes; "alive" = only the client or the server went away, or the machine is
# shutting down, so the widget attaches again and no tab is lost.
if [ "$command" = "ended" ]; then
    id=${1:?session id}
    case $id in *[!A-Za-z0-9]*) exit 2 ;; esac
    tmux_bin=$(command -v tmux 2>/dev/null || true)
    [ -n "$tmux_bin" ] || tmux_bin=$HOME/.local/tmux/usr/bin/tmux
    sleep 0.3
    case "$(systemctl is-system-running 2>/dev/null) $(systemctl --user is-system-running 2>/dev/null)" in
    *stopping*) echo alive; exit 0 ;;
    esac
    if "$tmux_bin" -L samurai-desktop has-session -t samurai-keeper 2>/dev/null \
        && ! "$tmux_bin" -L samurai-desktop has-session -t "=samurai-$id" 2>/dev/null; then
        echo exited
    else
        echo alive
    fi
    exit 0
fi

# `busy <id>`: what is still running in a tab (names of the programs under its shell, "ssh", "sleep",
# a build), empty when the tab only sits at a prompt. The widget asks before closing a busy tab.
if [ "$command" = "busy" ]; then
    id=${1:?session id}
    case $id in *[!A-Za-z0-9]*) exit 0 ;; esac
    tmux_bin=$(command -v tmux 2>/dev/null || true)
    [ -n "$tmux_bin" ] || tmux_bin=$HOME/.local/tmux/usr/bin/tmux
    [ -x "$tmux_bin" ] || exit 0
    pid=$("$tmux_bin" -L samurai-desktop display-message -p -t "samurai-$id" '#{pane_pid}' 2>/dev/null) || exit 0
    [ -n "$pid" ] || exit 0
    # every descendant of the pane's process (children, grandchildren, ...), by name
    names=""
    todo=$pid
    n=0
    while [ -n "$todo" ] && [ "$n" -lt 200 ]; do
        next=""
        for p in $todo; do
            for c in $(pgrep -P "$p" 2>/dev/null); do
                n=$((n + 1))
                name=$(cat "/proc/$c/comm" 2>/dev/null || true)
                [ "$name" = sh ] && { next="$next $c"; continue; }   # the tab's own launcher script
                [ -n "$name" ] && case " $names " in *" $name "*) ;; *) names="$names $name" ;; esac
                next="$next $c"
            done
        done
        todo=$next
    done
    printf '%s\n' "${names# }"
    exit 0
fi

# Konsole tabs that run inside the desktop's tmux server (konsole-shell) can be moved into the
# Console widget: `konsole-list` prints `name|cwd|command`, `adopt <name> <id>` renames the session
# to the tab's own name and detaches Konsole's client, so that tab closes and the console widget
# (or a popped-out window) is the only view.
# Plain Konsole tabs (opened before the profile, or by anything else) cannot be handed over: a
# running process cannot change terminals without ptrace. They are listed as `plain:<svc>:<n>|cwd|cmd|
# ssh-command` so the widget can reopen the shell (or the ssh login) in a tab of its own and close
# the old one. `close-plain <svc> <n>` closes such a tab.
if [ "$command" = "close-plain" ]; then
    svc=${1:?service}; n=${2:?session}
    case $svc in org.kde.konsole-[0-9]*) ;; *) exit 2 ;; esac
    case $svc in *[!A-Za-z0-9.-]*) exit 2 ;; esac
    case $n in *[!0-9]*) exit 2 ;; esac
    exec qdbus6 "$svc" "/Sessions/$n" org.kde.konsole.Session.close
fi
# `window-info <konsole pid>`: the tab shown in that Konsole's window, in `konsole-list` format
if [ "$command" = "window-info" ]; then
    export DBUS_SESSION_BUS_ADDRESS=${DBUS_SESSION_BUS_ADDRESS:-unix:path=/run/user/$(id -u)/bus}
    kpid=${1:?konsole pid}
    case $kpid in *[!0-9]*) exit 2 ;; esac
    svc="org.kde.konsole-$kpid"
    cur=$(qdbus6 "$svc" /Windows/1 org.kde.konsole.Window.currentSession 2>/dev/null)
    [ -n "$cur" ] || exit 1
    s="/Sessions/$cur"
    pid=$(qdbus6 "$svc" "$s" org.kde.konsole.Session.processId 2>/dev/null)
    [ -n "$pid" ] || exit 1
    comm=$(cat "/proc/$pid/comm" 2>/dev/null)
    if [ "$comm" = tmux ]; then
        echo "konsole-$pid|$(readlink "/proc/$pid/cwd" 2>/dev/null)|shell|"
    else
        fg=$(qdbus6 "$svc" "$s" org.kde.konsole.Session.foregroundProcessId 2>/dev/null)
        fgcomm=$(cat "/proc/$fg/comm" 2>/dev/null)
        sshcmd=
        if [ "$fgcomm" = ssh ]; then sshcmd=$(tr '\0' ' ' < "/proc/$fg/cmdline" 2>/dev/null); fi
        echo "plain:$svc:$cur|$(readlink "/proc/$pid/cwd" 2>/dev/null)|${fgcomm:-$comm}|$sshcmd"
    fi
    exit 0
fi
if [ "$command" = "konsole-list" ]; then
    export DBUS_SESSION_BUS_ADDRESS=${DBUS_SESSION_BUS_ADDRESS:-unix:path=/run/user/$(id -u)/bus}
    for svc in $(qdbus6 2>/dev/null | tr -d ' ' | /usr/bin/grep '^org.kde.konsole-[0-9]*$'); do
        for s in $(qdbus6 "$svc" 2>/dev/null | /usr/bin/grep '^/Sessions/[0-9]*$'); do
            pid=$(qdbus6 "$svc" "$s" org.kde.konsole.Session.processId 2>/dev/null)
            fg=$(qdbus6 "$svc" "$s" org.kde.konsole.Session.foregroundProcessId 2>/dev/null)
            [ -n "$pid" ] && [ "$pid" -gt 0 ] 2>/dev/null || continue
            comm=$(cat "/proc/$pid/comm" 2>/dev/null)
            [ "$comm" = tmux ] && continue
            cwd=$(readlink "/proc/$pid/cwd" 2>/dev/null)
            fgcomm=$(cat "/proc/$fg/comm" 2>/dev/null)
            sshcmd=
            if [ "$fgcomm" = ssh ]; then sshcmd=$(tr '\0' ' ' < "/proc/$fg/cmdline" 2>/dev/null); fi
            echo "plain:$svc:${s#/Sessions/}|$cwd|${fgcomm:-$comm}|$sshcmd"
        done
    done
fi
if [ "$command" = "konsole-list" ] || [ "$command" = "adopt" ]; then
    tmux_bin=$(command -v tmux 2>/dev/null || true)
    [ -n "$tmux_bin" ] || exit 0
    if [ "$command" = "konsole-list" ]; then
        "$tmux_bin" -L samurai-desktop list-sessions -F '#{session_name}|#{pane_current_path}|#{pane_current_command}|' 2>/dev/null \
            | /usr/bin/grep '^konsole-[0-9]*|' || true
        exit 0
    fi
    name=${1:?session name}
    id=${2:?tab id}
    case $name in konsole-[0-9]*) ;; *) exit 2 ;; esac
    case $name in *[!A-Za-z0-9-]*) exit 2 ;; esac
    case $id in *[!A-Za-z0-9]*) exit 2 ;; esac
    "$tmux_bin" -L samurai-desktop rename-session -t "$name" "samurai-$id" || exit 1
    "$tmux_bin" -L samurai-desktop set -t "samurai-$id" destroy-unattached off >/dev/null 2>&1 || true
    "$tmux_bin" -L samurai-desktop set -t "samurai-$id" status off >/dev/null 2>&1 || true
    "$tmux_bin" -L samurai-desktop detach-client -s "samurai-$id" >/dev/null 2>&1 || true
    exit 0
fi

# Opt-in, from the tab menu: make the remote shell report its folder (OSC 7) so the tab
# reconnects into it. BatchMode: a key, agent or open master connection is needed; nothing
# here can answer a password prompt.
#   console.sh remote-hook install|remove|status ssh [options] destination
if [ "$command" = "remote-hook" ]; then
    action=${1:?install, remove or status}
    shift
    case $action in install | remove | status) ;; *) echo "unknown action" >&2; exit 2 ;; esac
    ssh_plain "$@" || { echo "only a plain 'ssh [options] host' tab can do this"; exit 2; }
    set -f
    # shellcheck disable=SC2048,SC2086
    set -- $*
    set +f
    shift
    exec ssh -o BatchMode=yes -o ConnectTimeout=8 "$@" sh -s -- "$action" < /usr/lib/samurai/console/remote-hook.sh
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
# A tmux server with no session exits at once (tmux 3.8: `start-server` alone no longer
# survives), and the option commands below then fail and `set -e` ended the script before the
# shell ever started: a blank console (stealth-dragon, 2026-12-17). The keeper session comes
# first, in its own systemd scope so a plasmashell restart cannot take the server with it.
if ! "$tmux_bin" -L samurai-desktop has-session -t samurai-keeper 2>/dev/null; then
    systemd-run --user --scope --collect --quiet --unit="samurai-console-$(date +%s%N)" \
        "$tmux_bin" -L samurai-desktop new-session -d -s samurai-keeper -n keeper "sleep infinity" \
        >/dev/null 2>&1 || "$tmux_bin" -L samurai-desktop new-session -d -s samurai-keeper -n keeper "sleep infinity" >/dev/null 2>&1 || true
    for _ in 1 2 3 4 5 6 7 8 9 10; do
        "$tmux_bin" -L samurai-desktop has-session -t samurai-keeper 2>/dev/null && break
        sleep 0.2
    done
fi
"$tmux_bin" -L samurai-desktop set -g exit-empty off \; set -gw window-size largest \; set -gw aggressive-resize on \; set -g status off >/dev/null 2>&1 || true
# Mouse: tmux owns it. With `mouse off` tmux copies a pane's mouse-reporting mode to the
# terminal widget and hands every event to the pane, so a mode left on (a program that died,
# a dropped ssh) typed `^[[<35;..M` into the shell on every pointer move (2026-12-09).
# `mouse on`: the wheel scrolls tmux's scrollback (copy mode), a drag selects and copies to
# the clipboard, and only a program that asked for the mouse (htop, vim) gets events. The
# shells reset a stale mode at every prompt; the command loop below does it when a command ends.
# Inside the console TERM is xterm-256color, not tmux-256color: the first is in every terminfo database,
# so ssh to a machine without the tmux entry (or with a half-matching one) no longer garbles the screen.
"$tmux_bin" -L samurai-desktop set -g default-terminal xterm-256color >/dev/null 2>&1 || true
"$tmux_bin" -L samurai-desktop set -g mouse on \; set -s set-clipboard on >/dev/null 2>&1 || true
# A selection (mouse drag in the widget) is copied by tmux through this command; the widget itself
# ignores tmux's OSC 52 clipboard escape, so without it nothing ever reached the clipboard.
clip=$(dirname "$0")/clip-copy.sh
if [ -r "$clip" ]; then
    "$tmux_bin" -L samurai-desktop set -s copy-command "sh $clip" >/dev/null 2>&1
fi
# Programs in a pane (Claude Code over ssh, vim) copy with the OSC 52 escape; the widget ignores it.
# One watcher per desktop session turns every new tmux buffer into a clipboard copy (event-driven).
watch=$(dirname "$0")/clip-watch.sh
if [ -r "$watch" ] && ! pgrep -f "sh $watch" >/dev/null 2>&1; then
    setsid -f sh "$watch" >/dev/null 2>&1 </dev/null || true
fi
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
# A local tab where ssh was typed by hand (samurai-desktopd keeps that command line in <id>.ssh):
# after a reboot it offers the same login again instead of a silent local shell.
if [ "$restore" -eq 1 ] && [ "$#" -eq 0 ] && [ -r "$state_dir/$id.ssh" ]; then
    last=$(cat "$state_dir/$id.ssh")
    if ssh_plain "$last"; then
        set -- "$last"
    fi
fi
# A plain shell tab: the login shell, or bash / zsh / fish when the tab asked for one. bash
# and zsh get the console integration (recording, OSC 7 directory, OSC 133 prompt marks)
# that fish gets from vendor_conf.d; it loads after the user's own startup files.
shell=${SHELL:-/bin/sh}
if [ "$#" -eq 1 ]; then
    case $1 in bash | zsh | fish) shell=$(command -v "$1" 2>/dev/null || echo "$shell"); set -- ;; esac
fi
integration=/usr/lib/samurai/console
shell_line() {
    case ${shell##*/} in
    bash) [ -r "$integration/bashrc" ] && { printf 'exec %s --rcfile %s -i\n' "$shell" "$integration/bashrc"; return; } ;;
    zsh) [ -r "$integration/zsh/.zshrc" ] && {
        printf 'SAMURAI_USER_ZDOTDIR=${ZDOTDIR:-$HOME} ZDOTDIR=%s exec %s -i\n' "$integration/zsh" "$shell"; return; } ;;
    esac
    printf 'exec %s\n' "$shell"
}
session_script=$state_dir/$id.sh
{
    if [ "$restore" -eq 1 ]; then
        printf "printf '\\033[2m'; cat %s; printf '\\033[0m\\n\\033[1;31m%%s\\033[0m\\n' %s\n" \
            "'$state_dir/$id.scrollback'" "'-- restored: earlier output above, nothing was run again --'"
    fi
    if [ "$#" -gt 0 ]; then
        # The command cannot be appended to the tmux one-liner: tmux runs that string with
        # the user's login shell, and fish rejects POSIX-only syntax. The whole script is
        # written out and run by sh. When the command ends the tab says so and waits; it
        # used to drop into a local shell in a tab still named after the remote host.
        if [ "$restore" -eq 1 ]; then
            printf "printf '%%s\\n' 'Enter: reconnect / start it again   l + Enter: a local shell instead   Ctrl+D: close this tab'\n"
            printf 'IFS= read -r ans || exit 0\n'
            printf 'case $ans in l|L) exec %s ;; esac\n' "${SHELL:-/bin/sh}"
        fi
        printf 'while :; do\n'
        if ssh_plain "$@"; then
            # an ssh tab with no remote command of its own reconnects into the directory the
            # remote shell last reported (OSC 7, kept by samurai-desktopd in <id>.rcwd). The
            # path is remote text: it reaches the remote shell single-quoted, never evaluated
            # here, and the quoting is the same in sh, bash, zsh and fish.
            printf 'rdir=$(cat %s 2>/dev/null || true)\n' "'$state_dir/$id.rcwd'"
            printf 'if [ -n "$rdir" ]; then\n'
            printf "  q=\$(printf '%%s' \"\$rdir\" | sed \"s/'/'\\\\\"'\\\\\"'/g\")\n"
            rest=${*#ssh }
            printf '  ssh -t %s "cd -- '"'"'$q'"'"' 2>/dev/null; exec \\$SHELL -l"\n' "$rest"
            printf 'else\n  ssh %s\nfi\n' "$rest"
        else
            printf '%s\n' "$*"
        fi
        printf 'rc=$?\n'
        # logging out of an ssh login or a saved launch on purpose closes the tab
        if ssh_plain "$@"; then
            printf '[ "$rc" -eq 0 ] && exit 0\n'
        else
            case "$*" in *'exec "$SHELL" -lic '*) printf '[ "$rc" -eq 0 ] && exit 0\n' ;; esac
        fi
        # a dropped ssh or a crashed full-screen program leaves mouse reporting on
        printf "printf '\\033[?1000l\\033[?1002l\\033[?1003l\\033[?1005l\\033[?1006l\\033[?1015l'\n"
        case "$*" in
        ssh\ * | *" ssh "* | *"/ssh "*) remote=" This is NOT a session on the remote machine." ;;
        *) remote="" ;;
        esac
        printf "printf '\\n\\033[1;31m%%s\\033[0m\\n' \"The command ended (exit \$rc).%s\"\n" "$remote"
        printf "printf '%%s\\n' 'Enter: reconnect / run it again   l + Enter: a local shell instead   Ctrl+D: close this tab'\n"
        printf 'IFS= read -r ans || exit 0\n'
        printf 'case $ans in l|L) exec %s ;; esac\n' "${SHELL:-/bin/sh}"
        printf 'done\n'
    else
        shell_line
    fi
} > "$session_script"
# Shell history is the user's own (fish_history / ~/.bash_history / ~/.zsh_history), shared by every
# tab like in any terminal: a per-tab history (the first design) left a migrated profile's history,
# suggestions and completions invisible in the console (Genor, 2026-12-18).
exec "$tmux_bin" -L samurai-desktop new-session -A -s "samurai-$id" -c "$cwd" \
    -e "SAMURAI_TAB=$id" \
    "sh '$session_script'"
