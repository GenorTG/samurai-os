#!/bin/sh
# tmux copy-command: put stdin on the desktop clipboard. The tmux server is started from plasmashell
# with no WAYLAND_DISPLAY in its environment, so a bare `wl-copy` found no compositor and a mouse
# selection in the console widget never reached the clipboard (2026-12-18). Find the socket instead.
d=${WAYLAND_DISPLAY:-}
if [ -z "$d" ]; then
    d=$(ls "${XDG_RUNTIME_DIR:-/run/user/$(id -u)}" 2>/dev/null | grep -E '^wayland-[0-9]+$' | head -1)
fi
if [ -n "$d" ] && command -v wl-copy >/dev/null 2>&1; then
    exec env WAYLAND_DISPLAY="$d" wl-copy
fi
if command -v xsel >/dev/null 2>&1; then
    exec xsel -ib
fi
cat >/dev/null
