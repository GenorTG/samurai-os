#!/bin/sh
# SPDX-FileCopyrightText: 2026 Samurai OS contributors
# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
#
# Service control for the Services widget.
#
#   services.sh list <user|system>                         unit|ActiveState|UnitFileState|Description
#   services.sh action <user|system> <verb> <unit.service>  start|stop|restart|enable|disable
#
# User services are controlled directly. System services need root, so the action goes
# through pkexec: polkit shows the normal Plasma password dialog, and no password is ever
# handled, stored or forwarded by the desktop. Unit names are validated against a strict
# pattern and the verb against a fixed list before anything runs.
set -u

usage() { echo "usage: services.sh list <user|system> | action <user|system> <start|stop|restart|enable|disable> <unit.service>" >&2; exit 2; }

scope=${2:-}
case "$scope" in
user|system) ;;
*) usage ;;
esac

list_units() {
    if [ "$scope" = "user" ]; then
        systemctl --user show '*.service' \
            -p Id -p ActiveState -p UnitFileState -p Description --no-pager 2>/dev/null
    else
        systemctl show '*.service' \
            -p Id -p ActiveState -p UnitFileState -p Description --no-pager 2>/dev/null
    fi | awk '
        BEGIN { RS = ""; FS = "\n" }
        {
            id = ""; active = ""; file = ""; desc = ""
            for (i = 1; i <= NF; i++) {
                line = $i
                eq = index(line, "=")
                if (eq == 0) continue
                key = substr(line, 1, eq - 1)
                val = substr(line, eq + 1)
                if (key == "Id") id = val
                else if (key == "ActiveState") active = val
                else if (key == "UnitFileState") file = val
                else if (key == "Description") desc = val
            }
            if (id == "" || id == "*.service") next
            gsub(/\|/, " ", desc)
            # running units first, then failed, then the rest; alphabetical inside a group
            rank = (active == "active") ? 0 : (active == "failed" ? 1 : 2)
            printf "%d|%s|%s|%s|%s\n", rank, id, active, (file == "" ? "static" : file), desc
        }' | sort -t'|' -k1,1n -k2,2 | cut -d'|' -f2-
}

action() {
    verb=${2:-}
    unit=${3:-}
    case "$verb" in
    start|stop|restart|enable|disable) ;;
    *) usage ;;
    esac
    case "$unit" in
    "" | *[!A-Za-z0-9@._:-]*) usage ;;
    *.service) ;;
    *) usage ;;
    esac
    # Refuse anything that is not a plain service unit on this machine.
    if [ "$scope" = "user" ]; then
        systemctl --user "$verb" "$unit"
    else
        pkexec /usr/bin/systemctl "$verb" "$unit"
    fi
}

case "$1" in
list)
    [ $# -eq 2 ] || usage
    list_units
    ;;
action)
    [ $# -eq 4 ] || usage
    action "$2" "$3" "$4"
    ;;
*) usage ;;
esac
