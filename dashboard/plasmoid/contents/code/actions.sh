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
    # The normal "press the Windows key" menu is KRunner. The D-Bus call is the tidy way,
    # the binary is the reliable one: on this box the call is silent and does nothing.
    if command -v krunner >/dev/null 2>&1; then
        exec krunner
    fi
    dbus_call org.kde.krunner /App org.kde.krunner.App.display && exit 0
    dbus_call org.kde.krunner /App display && exit 0
    exit 1
    ;;
launch)
    # Launch a .desktop entry. kioclient6 is not installed here, so gio does it; a plain
    # Exec= fallback covers the entries gio refuses.
    entry=${2:?desktop file}
    [ -r "$entry" ] || exit 2
    if command -v gio >/dev/null 2>&1; then
        exec gio launch "$entry"
    fi
    cmd=$(sed -n 's/^Exec=//p' "$entry" | head -1 | sed 's/%[fFuUdDnNickvm]//g')
    [ -n "$cmd" ] && exec sh -c "$cmd"
    exit 1
    ;;
lock)
    dbus_call org.kde.screensaver /ScreenSaver org.freedesktop.ScreenSaver.Lock && exit 0
    loginctl lock-session 2>/dev/null || loginctl lock-sessions 2>/dev/null
    ;;
switchuser)
    dbus_call org.kde.ScreenSaver /ScreenSaver org.kde.screensaver.SwitchUser
    ;;
desktop)
    # Leave the Samurai desktop. `samurai` may not be on plasmashell's PATH, so try the
    # installed subcommand, then the executor beside it.
    case "${2:-disable}" in
    enable | disable | status) ;;
    *) exit 2 ;;
    esac
    if command -v samurai >/dev/null 2>&1; then
        exec samurai desktop "$2"
    fi
    for candidate in "$HOME/.local/bin/samurai-desktop" /usr/local/bin/samurai-desktop /usr/bin/samurai-desktop; do
        [ -x "$candidate" ] && exec "$candidate" "$2"
    done
    exit 1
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
terminal)
    # Open the desktop's console in a real Konsole window. The grid widget is a preview:
    # a Plasma desktop is a background surface and cannot reliably hold the keyboard, so
    # this is the path that always types.
    session=${2:-samurai-local}
    tmux_bin=tmux
    if ! command -v tmux >/dev/null 2>&1; then
        for candidate in "$HOME/.local/tmux/usr/bin/tmux" /usr/local/bin/tmux; do
            [ -x "$candidate" ] && tmux_bin=$candidate && break
        done
    fi
    exec konsole -e "$tmux_bin" -L samurai-desktop attach -t "$session"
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
