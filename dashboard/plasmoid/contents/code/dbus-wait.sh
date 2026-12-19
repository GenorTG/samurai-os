#!/bin/bash
# SPDX-FileCopyrightText: 2026 Samurai OS contributors
# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
#
# A system switch as the system reports it: prints its current value. Without "now" it first
# waits for the owner to announce a change and exits at once when it does, so a toggle follows
# the real state (whoever changed it) with no timer. The last argument only makes each command
# string unique for Plasma's executable engine.
#   dbus-wait.sh dnd|power|media now|wait N
# media prints `media.sh status`: players come and go, so it watches every MPRIS signal.
set -u
case ${1:-} in
dnd)
    bus=--user name=org.freedesktop.Notifications path=/org/freedesktop/Notifications
    iface=org.freedesktop.Notifications prop=Inhibited
    ;;
power)
    bus=--system name=org.freedesktop.UPower.PowerProfiles path=/org/freedesktop/UPower/PowerProfiles
    iface=org.freedesktop.UPower.PowerProfiles prop=ActiveProfile
    ;;
media)
    if [ "${2:-}" != now ]; then
        exec 3< <(exec "${DBUS_MONITOR:-/usr/bin/dbus-monitor}" --session \
            "type='signal',path='/org/mpris/MediaPlayer2'" \
            "type='signal',sender='org.freedesktop.DBus',member='NameOwnerChanged',arg0namespace='org.mpris.MediaPlayer2'" 2>/dev/null)
        pid=$!
        # not the monitor's own NameAcquired/NameLost lines
        grep --line-buffered -m1 -E 'PlaybackStatus|"Metadata"|member=Seeked|string "org\.mpris\.MediaPlayer2\.[^P]' <&3 >/dev/null
        seen=$?
        kill "$pid" 2>/dev/null
        [ "$seen" = 0 ] || exit 1
    fi
    exec sh "$(dirname "$0")/media.sh" status
    ;;
*) exit 2 ;;
esac
if [ "${2:-}" != now ]; then
    monitor_bus=--session
    [ "$bus" = --system ] && monitor_bus=--system
    # the system gdbus by path: a Homebrew one earlier in PATH cannot reach the system bus
    exec 3< <(exec "${GDBUS:-/usr/bin/gdbus}" monitor "$monitor_bus" --dest "$name" --object-path "$path" 2>/dev/null)
    pid=$!
    grep --line-buffered -m1 -F "'$prop'" <&3 >/dev/null
    seen=$?
    kill "$pid" 2>/dev/null
    # the monitor ended without an announcement: fail, so the caller backs off instead of re-arming at once
    [ "$seen" = 0 ] || exit 1
fi
# "b true" / "s \"balanced\"" -> true / balanced
busctl "$bus" get-property "$name" "$path" "$iface" "$prop" | cut -d' ' -f2 | tr -d '"'
