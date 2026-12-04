#!/bin/sh
# SSH connection helpers for the desktop connection manager.
#
#   ssh.sh import       one line per host in ~/.ssh/config: alias|hostname|user|port|identity
#   ssh.sh probe <host> <port>   exit 0 when a TCP connection opens within 2 s
#   ssh.sh keys         local public keys, one path per line
#
# The connection store itself lives in QML (~/.config/samurai/connections.json); this
# script only does the parts a shell does better.

case "${1:-}" in
import)
    [ -r "$HOME/.ssh/config" ] || exit 0
    awk '
    function emit(   count, parts, i) {
        if (aliases == "")
            return
        count = split(aliases, parts, ",")
        for (i = 1; i <= count; i++)
            printf "%s|%s|%s|%s|%s\n", parts[i], (hostname == "" ? parts[i] : hostname), user, port, ident
    }
    BEGIN { aliases = ""; hostname = ""; user = ""; port = "22"; ident = "" }
    /^[[:space:]]*[Hh]ost[[:space:]]/ {
        emit()
        aliases = ""; hostname = ""; user = ""; port = "22"; ident = ""
        line = $0
        sub(/^[[:space:]]*[Hh]ost[[:space:]]+/, "", line)
        n = split(line, fields, /[[:space:]]+/)
        for (i = 1; i <= n; i++) {
            if (fields[i] ~ /[*?!]/)
                continue
            aliases = aliases (aliases == "" ? "" : ",") fields[i]
        }
        next
    }
    /^[[:space:]]*[Hh]ost[Nn]ame[[:space:]]/ {
        line = $0; sub(/^[[:space:]]*[Hh]ost[Nn]ame[[:space:]]+/, "", line)
        sub(/[[:space:]]*$/, "", line); hostname = line; next
    }
    /^[[:space:]]*[Uu]ser[[:space:]]/ {
        line = $0; sub(/^[[:space:]]*[Uu]ser[[:space:]]+/, "", line)
        sub(/[[:space:]]*$/, "", line); user = line; next
    }
    /^[[:space:]]*[Pp]ort[[:space:]]/ {
        line = $0; sub(/^[[:space:]]*[Pp]ort[[:space:]]+/, "", line)
        sub(/[[:space:]]*$/, "", line); port = line; next
    }
    /^[[:space:]]*[Ii]dentity[Ff]ile[[:space:]]/ {
        line = $0; sub(/^[[:space:]]*[Ii]dentity[Ff]ile[[:space:]]+/, "", line)
        sub(/[[:space:]]*$/, "", line); ident = line; next
    }
    END { emit() }
    ' "$HOME/.ssh/config"
    ;;
probe)
    host=${2:?host}
    port=${3:-22}
    # A short TCP connect is enough: the manager only reports "reachable", it does not
    # attempt a login behind the user's back.
    if timeout 2 bash -c "exec 3<>/dev/tcp/$host/$port" 2>/dev/null; then
        exit 0
    fi
    exit 1
    ;;
keys)
    ls -1 "$HOME"/.ssh/id_* 2>/dev/null | grep -v '\.pub$'
    ;;
*)
    echo "usage: ssh.sh import|probe|keys" >&2
    exit 2
    ;;
esac
