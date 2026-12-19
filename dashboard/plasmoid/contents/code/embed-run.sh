#!/bin/sh
# SPDX-FileCopyrightText: 2026 Samurai OS contributors
# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
#
# Starts a messenger inside the desktop's own display server (ui/AppCompositor.qml), as a user
# unit so it is not a child of this short command.
#   embed-run.sh start <app>    start it in the widget
#   embed-run.sh move <app>     quit the copy running outside first, then start it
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
case $action in start | move) ;; *) exit 2 ;; esac
# This script inherits the desktop's environment. Without the dmabuf path an app's frames leak
# file descriptors until the desktop crashes (environment/50-samurai-desktop.conf).
case ${QT_WAYLAND_HARDWARE_INTEGRATION:-} in
linux-dmabuf*) ;;
*) echo "Log out and back in once to use apps here" >&2; exit 5 ;;
esac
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
if dark; then extra="$extra --setenv=GTK_THEME=Adwaita:dark"; fi
command -v "$bin" >/dev/null 2>&1 || { echo "$bin is not installed" >&2; exit 4; }

unit=samurai-embed-$app
running() { pgrep -u "$(id -u)" -f "(^|/)$bin(/| |\$)" >/dev/null 2>&1; }
if [ "$action" = move ]; then
    systemctl --user stop "$unit" >/dev/null 2>&1 || true
    pkill -u "$(id -u)" -f "(^|/)$bin(/| |\$)" || true
    i=0
    while running && [ "$i" -lt 50 ]; do
        i=$((i + 1))
        sleep 0.1
    done
fi
systemctl --user is-active --quiet "$unit" && exit 0
# single-instance apps would only raise the window that is already outside
running && { echo "already running outside" >&2; exit 3; }
systemctl --user reset-failed "$unit" >/dev/null 2>&1 || true
# no DISPLAY: an app that falls back to X11 would open a window outside the widget
# shellcheck disable=SC2086
exec systemd-run --user --quiet --collect --unit="$unit" \
    --setenv=WAYLAND_DISPLAY="$socket" --setenv=DISPLAY= --setenv=XDG_SESSION_TYPE=wayland \
    --setenv=QT_QPA_PLATFORM=wayland --setenv=GDK_BACKEND=wayland \
    --setenv=MOZ_ENABLE_WAYLAND=1 $extra -- "$bin" $args
