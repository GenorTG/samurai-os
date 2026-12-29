#!/bin/sh
# SPDX-FileCopyrightText: 2026 Samurai OS contributors
# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
#
# Starts a messenger inside the desktop's own display server (ui/AppCompositor.qml), as a user
# unit so it is not a child of this short command.
#   embed-run.sh start <app>    start it in the widget, or raise its window if it hid to the tray
#   embed-run.sh autostart <app>  start it in the widget unless it already runs (login)
#   embed-run.sh move <app>     quit the copy running outside first, then start it
#   embed-run.sh stop <app>     quit the copy in the widget (switched off under Apps)
#   embed-run.sh scale          print the screen's real scale (QML rounds 1.25 up to 2)
# Set SAMURAI_EMBED_SOCKET to target another display server (tests).
set -eu
socket=${SAMURAI_EMBED_SOCKET:-samurai-embed}

scale() {
    s=$(kscreen-doctor -j 2>/dev/null | jq -r '[.outputs[] | select(.enabled)] | sort_by(.priority) | .[0].scale // 1' 2>/dev/null) || s=1
    case $s in '' | *[!0-9.]*) s=1 ;; esac
    printf '%s\n' "$s"
}
[ "${1:-}" = scale ] && { scale; exit 0; }

# GTK draws Electron's and Thunderbird's menus. On Wayland it takes the gtk-theme setting
# ('Adwaita', light) and ignores the dark colour scheme, so ask for the dark variant.
dark() {
    busctl --user --timeout=2 call org.freedesktop.portal.Desktop /org/freedesktop/portal/desktop \
        org.freedesktop.portal.Settings ReadOne ss org.freedesktop.appearance color-scheme 2>/dev/null |
        grep -q '^v u 1$'
}

action=${1:-}
app=${2:-}
case $action in start | autostart | move | stop) ;; *) exit 2 ;; esac
# no forced scale: apps take the scale of our output (ui/AppCompositor.qml)
chromium="--ozone-platform=wayland"
args=""
extra=""
case $app in
whatsie) bin=whatsie ;;
# its GPU setup fails against our display server on NVIDIA and it draws nothing: render on the CPU
telegram) bin=Telegram extra="--setenv=__EGL_VENDOR_LIBRARY_FILENAMES=/usr/share/glvnd/egl_vendor.d/50_mesa.json --setenv=LIBGL_ALWAYS_SOFTWARE=1" ;;
thunderbird) bin=thunderbird ;;
signal) bin=signal-desktop args=$chromium ;;
discord) bin=discord args=$chromium ;;
vesktop) bin=vesktop args=$chromium ;;
element) bin=element-desktop args=$chromium ;;
caprine) bin=caprine args=$chromium ;;
slack) bin=slack args=$chromium ;;
*) echo "unknown app" >&2; exit 2 ;;
esac
unit=samurai-embed-$app
# One command per app at a time: two launches in one tick would both see "not running" and
# start the app twice (or one would kill what the other just started). The second one leaves.
if command -v flock >/dev/null 2>&1; then
    exec 9>"${XDG_RUNTIME_DIR:-/tmp}/$unit.lock"
    flock -n 9 || exit 0
fi
# Arch starts Element with the system Electron: no process of it carries the app's name
pattern="(^|/)$bin(/| |\$)"
[ "$app" = element ] && pattern="$pattern|/element/app\.asar( |\$)"
# The app's main processes. Chromium's and Firefox's helpers are left out: signalling them
# along with it makes the browser process trap (SIGTRAP, a crash popup) instead of quitting.
mains() {
    for p in $(pgrep -i -u "$(id -u)" -f "$pattern" 2>/dev/null); do
        cmd=$(tr '\0' ' ' <"/proc/$p/cmdline" 2>/dev/null) || continue
        case $cmd in *" --type="* | *" -contentproc"* | *crashpad*) continue ;; esac
        printf '%s\n' "$p"
    done
}
running() { [ -n "$(mains)" ]; }
# Quit through the main process, then clear what is left of our unit. Never stop the unit first:
# Caprine and Vesktop move their main process to a scope of their own, so only helpers are in it.
quit() {
    for p in $(mains); do kill "$p" 2>/dev/null || true; done
    i=0
    while running && [ "$i" -lt 100 ]; do
        i=$((i + 1))
        sleep 0.1
    done
    # a hung app ignores the request: a restart must still end it
    for p in $(mains); do kill -9 "$p" 2>/dev/null || true; done
    systemctl --user stop "$unit" >/dev/null 2>&1 || true
}
if [ "$action" = stop ]; then
    # these apps run once: with our unit active, the running copy is the one in the widget
    systemctl --user is-active --quiet "$unit" && quit
    exit 0
fi
# This script inherits the desktop's environment. Without the dmabuf path an app's frames leak
# file descriptors until the desktop crashes (environment/50-samurai-desktop.conf).
case ${QT_WAYLAND_HARDWARE_INTEGRATION:-} in
linux-dmabuf*) ;;
*) echo "Log out and back in once to use apps here" >&2; exit 5 ;;
esac
if dark; then extra="$extra --setenv=GTK_THEME=Adwaita:dark"; fi
command -v "$bin" >/dev/null 2>&1 || { echo "$bin is not installed" >&2; exit 4; }
[ "$action" = move ] && quit
# Chromium apps scroll only when a pointer frame follows the scroll, which Qt's display server
# never sends: they connect through a relay that adds it (frame-proxy.py). Without it, directly.
frames() {
    display=$socket
    [ "$args" = "$chromium" ] || return 0
    path=${XDG_RUNTIME_DIR:-/tmp}/$socket-frames
    if ! systemctl --user is-active --quiet samurai-scroll-relay; then
        systemctl --user reset-failed samurai-scroll-relay >/dev/null 2>&1 || true
        rm -f "$path"
        systemd-run --user --quiet --collect --unit=samurai-scroll-relay -- /usr/bin/python3 -I \
            "$(cd "$(dirname "$0")" && pwd)/frame-proxy.py" "$path" "${XDG_RUNTIME_DIR:-/tmp}/$socket" \
            >/dev/null 2>&1 9>&- || return 0
        for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
            [ -S "$path" ] && break
            sleep 0.1
        done
    fi
    [ ! -S "$path" ] || display=$socket-frames
}
launch() {
    frames
    # no DISPLAY: an app that falls back to X11 would open a window outside the widget
    # shellcheck disable=SC2086
    exec systemd-run --user --quiet --collect "$@" \
        --setenv=WAYLAND_DISPLAY="$display" --setenv=DISPLAY= --setenv=XDG_SESSION_TYPE=wayland \
        --setenv=QT_QPA_PLATFORM=wayland --setenv=GDK_BACKEND=wayland \
        --setenv=MOZ_ENABLE_WAYLAND=1 $extra -- "$bin" $args
}
if systemctl --user is-active --quiet "$unit"; then
    # the widget asks only when it shows no window: a second launch makes the app raise it
    [ "$action" = start ] && launch
    exit 0
fi
# single-instance apps would only raise the window that is already outside
running && { echo "already running outside" >&2; exit 3; }
systemctl --user reset-failed "$unit" >/dev/null 2>&1 || true
# Vencord shows its own in-window toast while it thinks its window has focus, and in the widget
# nobody sees it: always use the system notification (Plasma's server shows it). Only the
# "not-focused" default is changed, only the one key, and only while the app is not running.
if [ "$app" = vesktop ] && command -v jq >/dev/null 2>&1; then
    vs=${XDG_CONFIG_HOME:-$HOME/.config}/vesktop/settings/settings.json
    if [ -f "$vs" ] && [ "$(jq -r '.notifications.useNative // empty' "$vs" 2>/dev/null)" = not-focused ]; then
        jq '.notifications.useNative = "always"' "$vs" >"$vs.tmp.$$" && mv -f "$vs.tmp.$$" "$vs" || rm -f "$vs.tmp.$$"
    fi
fi
launch --unit="$unit"
