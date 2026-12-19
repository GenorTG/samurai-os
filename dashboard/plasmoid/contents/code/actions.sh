#!/bin/sh
# Desktop actions, kept out of QML so they are testable from a shell.
#
#   actions.sh launcher | lock | logout | reboot | shutdown | suspend | hibernate | switchuser
#   actions.sh showdesktop | can-hibernate
#   actions.sh kcm <name>
#   actions.sh update | toolbox | files | terminal
#   actions.sh volume up|down|mute
#   actions.sh pane <type> | arrange        ask the desktop to change its widgets
#
# Every branch is best-effort: fall back to the next tool, and never leave a
# half-started process in the foreground.

set -u

# Start a program in its own systemd scope, the way KDE launches apps. Without this,
# anything started from the desktop lives in plasmashell's cgroup and dies whenever
# plasmashell restarts or crashes (2026-12-06: Steam opened from Search was killed that
# way, so "open Steam" looked broken).
app() {
    name=$1; shift
    if command -v systemd-run >/dev/null 2>&1; then
        exec setsid -f systemd-run --user --scope --collect --quiet --slice=app.slice \
            --unit="app-samurai-$name-$(date +%s%N).scope" -- "$@" </dev/null >/dev/null 2>&1
    fi
    exec setsid -f "$@" </dev/null >/dev/null 2>&1
}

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
        app launch gio launch "$entry"
    fi
    cmd=$(sed -n 's/^Exec=//p' "$entry" | head -1 | sed 's/%[fFuUdDnNickvm]//g')
    [ -n "$cmd" ] && app launch sh -c "$cmd"
    exit 1
    ;;
lock)
    dbus_call org.kde.screensaver /ScreenSaver org.freedesktop.ScreenSaver.Lock && exit 0
    loginctl lock-session 2>/dev/null || loginctl lock-sessions 2>/dev/null
    ;;
switchuser)
    # Plasma 6.8 has no org.kde.screensaver.SwitchUser any more (the button did nothing,
    # laptop QA 2026-12-08): ask the display manager for its greeter, the session stays.
    busctl --system call org.freedesktop.DisplayManager /org/freedesktop/DisplayManager/Seat0 \
        org.freedesktop.DisplayManager.Seat SwitchToGreeter >/dev/null 2>&1 \
        || dbus_call org.kde.ScreenSaver /ScreenSaver org.kde.screensaver.SwitchUser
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
logout | reboot | shutdown)
    # Plasma 6's ksmserver has logout / logoutAndReboot / logoutAndShutdown (there is no
    # `reboot`/`shutdown` method: the old calls always fell through to a bare systemctl
    # that skipped session save). KDE's own LogoutPrompt is not used: on 6.8 its greeter
    # is activated and draws nothing, so the button looked dead. We confirm with kdialog,
    # then ask ksmserver, which saves the session; systemd is the last resort.
    case "$1" in
    logout)   direct=logout            verb="Log out"   sd="systemctl --user exit" ;;
    reboot)   direct=logoutAndReboot   verb="Restart"   sd="systemctl reboot" ;;
    shutdown) direct=logoutAndShutdown verb="Shut down" sd="systemctl poweroff" ;;
    esac
    if [ "${2:-}" != "--now" ] && command -v kdialog >/dev/null 2>&1; then
        kdialog --title "$verb" --warningcontinuecancel \
            "$verb now? Open applications will be asked to close." \
            --continue-label "$verb" || exit 0
    fi
    dbus_call org.kde.Shutdown /Shutdown "org.kde.Shutdown.$direct" && exit 0
    exec $sd
    ;;
suspend)
    loginctl lock-session 2>/dev/null
    exec systemctl suspend
    ;;
hibernate)
    exec systemctl hibernate
    ;;
can-hibernate)
    # prints yes/no; hibernation needs swap at least the size of RAM and logind's consent
    busctl call org.freedesktop.login1 /org/freedesktop/login1 org.freedesktop.login1.Manager CanHibernate 2>/dev/null \
        | grep -qE '"(yes|challenge)"' && echo yes || echo no   # challenge = allowed after a password
    ;;
showdesktop)
    # The same toggle as Meta+D, so the shortcut and the button never disagree.
    dbus_call org.kde.kglobalaccel /component/kwin org.kde.kglobalaccel.Component.invokeShortcut "Show Desktop"
    ;;
pane)
    # Ask the desktop face to add a widget. The strip is a panel applet, so it talks to
    # the containment through a request file rather than a second pane model.
    [ -n "${2:-}" ] || exit 2
    # a widget type or "*" (the chooser); anything else is a caller bug, e.g. an unquoted *
    case $2 in '*' | [a-z]*) ;; *) exit 2 ;; esac
    case $2 in *[!a-z*-]*) exit 2 ;; esac
    printf '{"action":"add","pane":"%s","at":%s}\n' "$2" "$(date +%s%N)" > /tmp/samurai-desktop-request.json
    ;;
show)
    # open a widget full-size (the strip's clock opens the Clock widget)
    case ${2:-} in [a-z]*) ;; *) exit 2 ;; esac
    case $2 in *[!a-z-]*) exit 2 ;; esac
    printf '{"action":"show","pane":"%s","at":%s}\n' "$2" "$(date +%s%N)" > /tmp/samurai-desktop-request.json
    ;;
settings)
    printf '{"action":"settings","index":%s,"at":%s}\n' "${2:-0}" "$(date +%s%N)" > /tmp/samurai-desktop-request.json
    ;;
arrange)
    printf '{"action":"arrange","at":%s}\n' "$(date +%s%N)" > /tmp/samurai-desktop-request.json
    ;;
kcm)
    [ -n "${2:-}" ] || exit 2
    app kcm kcmshell6 "$2"
    ;;
update)
    # the window waits for Enter so the log can be read, then closes; the trap keeps
    # it open when Ctrl+C stops the update
    app update konsole -e sh -c 'trap : INT; samurai update; printf "\nPress Enter to close this window. "; read -r _'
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
    app terminal konsole -e "$tmux_bin" -L samurai-desktop attach -t "$session"
    ;;
toolbox)
    app toolbox samurai-toolbox
    ;;
systemsettings)
    # the whole System Settings app (kcmshell6 kcm_landingpage was only the Quick Settings page)
    app systemsettings systemsettings
    ;;
files)
    app files dolphin
    ;;
konsole)
    app konsole konsole
    ;;
bar-height)
    case "${2:-}" in '' | *[!0-9]*) exit 2 ;; esac
    qdbus6 org.kde.plasmashell /PlasmaShell org.kde.PlasmaShell.evaluateScript "
        var all = panels();
        for (var i = 0; i < all.length; i++) {
            var ours = all[i].widgets().some(function (w) { return String(w.type).indexOf('org.samurai.') === 0; });
            if (ours && all[i].height !== $2) all[i].height = $2;
        }" >/dev/null 2>&1
    ;;
volume)
    case "${2:-}" in
    up)   wpctl set-volume @DEFAULT_AUDIO_SINK@ 5%+ ;;
    down) wpctl set-volume @DEFAULT_AUDIO_SINK@ 5%- ;;
    mute) wpctl set-mute @DEFAULT_AUDIO_SINK@ toggle ;;
    esac
    ;;
esac
