#!/bin/sh
# Terminal bridge for the Samurai desktop console pane.
#
# The pane does not reimplement a terminal. tmux already *is* a terminal emulator: it
# owns the pseudo-terminal, the scrollback and the screen grid, and it can hand the grid
# back with `capture-pane`. So the pane asks tmux for a ready-made screen instead of
# parsing escape sequences itself -- full-screen programs (vim, htop, fish's prompt) all
# work, because tmux is doing the emulating.
#
# Two rules matter here and both are load-bearing:
#   1. A private tmux server (its own socket) so nothing collides with the user's tmux.
#   2. Every mutating tmux call redirects all three standard streams. Starting a tmux
#      server daemonizes it, and a daemon that inherits the caller's stdout keeps that
#      pipe open forever -- which blocks the Plasma executable engine, because that
#      engine runs one command at a time for the whole desktop.
#
#   term.sh open    <name> <cols> <rows> <command...>
#   term.sh stream  <name>              write the screen to /tmp/samurai-term/<name>.screen
#   term.sh capture <name>              screen, with SGR colour escapes
#   term.sh dump    <name>              cursor line + screen, one shot
#   term.sh cursor  <name>              "x y visible"
#   term.sh resize  <name> <cols> <rows>
#   term.sh send    <name> <text>       literal text
#   term.sh key     <name> <key>        tmux key name (Enter, C-c, Up, BSpace, ...)
#   term.sh scroll  <name> up|down|top|end
#   term.sh has     <name>
#   term.sh list
#   term.sh kill    <name>

SOCKET="samurai-desktop"

# tmux ships with the desktop (samurai-desktop-base depends on it). The user-local
# fallback keeps the pane working on a hand-built system where it is not installed yet.
if ! command -v tmux >/dev/null 2>&1; then
    for candidate in "$HOME/.local/tmux/usr/bin/tmux" /usr/local/bin/tmux; do
        if [ -x "$candidate" ]; then
            PATH="$(dirname "$candidate"):$PATH"
            export PATH
            break
        fi
    done
fi

screen_dir() {
    echo "${TMPDIR:-/tmp}/samurai-term"
}

# tm: read from tmux (stdout wanted).
tm() {
    tmux -L "$SOCKET" "$@"
}

# quiet: mutate tmux, swallow every stream (see rule 2 above).
quiet() {
    tmux -L "$SOCKET" "$@" </dev/null >/dev/null 2>&1
}

case "${1:-}" in
open)
    name=${2:?name}
    cols=${3:-100}
    rows=${4:-30}
    shift 4
    if tm has-session -t "$name" 2>/dev/null; then
        exit 0
    fi
    # -d keeps it detached; the pane only ever reads it. The trailing command is what
    # runs inside: fish for a local console, ssh for a host.
    quiet new-session -d -s "$name" -x "$cols" -y "$rows" "$@"
    ;;
stream)
    # Long-lived writer. The pane reads the file instead of spawning a tmux client every
    # frame: the Plasma executable engine is a single shared process, so frequent polling
    # there starves every other pane on the desktop.
    name=${2:?name}
    dir=$(screen_dir)
    mkdir -p "$dir"
    chmod 700 "$dir" 2>/dev/null
    screen="$dir/$name.screen"

    # One writer per session: a plasma restart must not leave a second streamer racing
    # the first one for the same screen file.
    pidfile="$dir/$name.stream.pid"
    if [ -r "$pidfile" ] && kill -0 "$(cat "$pidfile" 2>/dev/null)" 2>/dev/null; then
        exit 0
    fi
    printf '%s\n' "$$" > "$pidfile"
    trap 'rm -f "$pidfile"' EXIT INT TERM
    while tm has-session -t "$name" 2>/dev/null; do
        tmp="$screen.tmp.$$"
        {
            printf '@@%s\n' "$(tm display -p -t "$name" '#{cursor_x} #{cursor_y} #{cursor_flag}' 2>/dev/null)"
            tm capture-pane -p -e -t "$name" 2>/dev/null
        } > "$tmp" 2>/dev/null && mv "$tmp" "$screen"
        sleep 0.12
    done
    rm -f "$screen"
    ;;
capture)
    tm capture-pane -p -e -t "${2:?name}" 2>/dev/null
    ;;
file)
    echo "$(screen_dir)/${2:?name}.screen"
    ;;
dump)
    name=${2:?name}
    printf '@@%s\n' "$(tm display -p -t "$name" '#{cursor_x} #{cursor_y} #{cursor_flag}' 2>/dev/null)"
    tm capture-pane -p -e -t "$name" 2>/dev/null
    ;;
cursor)
    tm display -p -t "${2:?name}" '#{cursor_x} #{cursor_y} #{cursor_flag}' 2>/dev/null
    ;;
resize)
    quiet resize-window -t "${2:?name}" -x "${3:-100}" -y "${4:-30}"
    ;;
send)
    quiet send-keys -t "${2:?name}" -l -- "${3:-}"
    ;;
key)
    quiet send-keys -t "${2:?name}" "${3:?key}"
    ;;
scroll)
    case "${3:-up}" in
    up)   quiet copy-mode -t "${2:?name}" \; send-keys -t "${2}" -X -N 3 scroll-up ;;
    down) quiet send-keys -t "${2:?name}" -X -N 3 scroll-down ;;
    top)  quiet copy-mode -t "${2:?name}" \; send-keys -t "${2}" -X history-top ;;
    end)  quiet send-keys -t "${2:?name}" -X cancel ;;
    esac
    ;;
has)
    quiet has-session -t "${2:?name}"
    ;;
list)
    tm list-sessions -F '#{session_name}' 2>/dev/null
    ;;
kill)
    quiet kill-session -t "${2:?name}"
    rm -f "$(screen_dir)/${2}.screen"
    ;;
*)
    echo "usage: term.sh open|stream|capture|dump|cursor|resize|send|key|scroll|has|list|kill" >&2
    exit 2
    ;;
esac
