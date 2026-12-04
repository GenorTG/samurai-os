#!/bin/sh
# Desktop actions, kept out of QML so they are testable from a shell.
#
#   actions.sh launcher | lock | logout | reboot | shutdown | switchuser
#   actions.sh kcm <name>
#   actions.sh update | toolbox | files | terminal
#   actions.sh volume up|down|mute
#   actions.sh pane <type> | arrange        ask the desktop to change its widgets
#
# Every branch is best-effort: fall back to the next tool, and never leave a
# half-started process in the foreground.

set -u

dbus_call() {
    # Try the Plasma 6 name, then the Plasma 5 one. Both are silent on failure.
    qdbus6 "$@" >/dev/null 2>&1
}

case "${1:-}" in
launcher)
    dbus_call org.kde.krunner /App org.kde.krunner.App.display && exit 0
    dbus_call org.kde.krunner /App display && exit 0
    command -v krunner >/dev/null 2>&1 && exec krunner
    command -v plasma-search >/dev/null 2>&1 && exec plasma-search
    exit 1
    ;;
lock)
    dbus_call org.kde.screensaver /ScreenSaver org.freedesktop.ScreenSaver.Lock && exit 0
    loginctl lock-session 2>/dev/null || loginctl lock-sessions 2>/dev/null
    ;;
switchuser)
    dbus_call org.kde.ScreenSaver /ScreenSaver org.kde.screensaver.SwitchUser
    ;;
logout)
    dbus_call org.kde.Shutdown /Shutdown org.kde.Shutdown.logout || systemctl --user exit
    ;;
reboot)
    dbus_call org.kde.Shutdown /Shutdown org.kde.Shutdown.reboot || systemctl reboot
    ;;
shutdown)
    dbus_call org.kde.Shutdown /Shutdown org.kde.Shutdown.shutdown || systemctl poweroff
    ;;
pane)
    # Ask the desktop face to add a widget. The strip is a panel applet, so it talks to
    # the containment through a request file rather than a second pane model.
    [ -n "${2:-}" ] || exit 2
    printf '{"action":"add","pane":"%s","at":%s}\n' "$2" "$(date +%s%N)" > /tmp/samurai-desktop-request.json
    ;;
settings)
    printf '{"action":"settings","index":%s,"at":%s}\n' "${2:-0}" "$(date +%s%N)" > /tmp/samurai-desktop-request.json
    ;;
arrange)
    printf '{"action":"arrange","at":%s}\n' "$(date +%s%N)" > /tmp/samurai-desktop-request.json
    ;;
kcm)
    [ -n "${2:-}" ] || exit 2
    exec kcmshell6 "$2"
    ;;
update)
    exec konsole -e samurai update
    ;;
toolbox)
    exec samurai-toolbox
    ;;
files)
    exec dolphin
    ;;
terminal)
    exec konsole
    ;;
volume)
    case "${2:-}" in
    up)   wpctl set-volume @DEFAULT_AUDIO_SINK@ 5%+ ;;
    down) wpctl set-volume @DEFAULT_AUDIO_SINK@ 5%- ;;
    mute) wpctl set-mute @DEFAULT_AUDIO_SINK@ toggle ;;
    esac
    ;;
esac
