#!/bin/sh
# SSH connection helpers for the desktop connection manager.
#
#   ssh.sh import       one line per host in ~/.ssh/config: alias|hostname|user|port|identity
#   ssh.sh probe <host> <port>   exit 0 when a TCP connection opens within 2 s
#   ssh.sh keys         private keys with a public half: path|type|comment
#   ssh.sh known        hosts in known_hosts (git forges left out): host|port
#   ssh.sh tailscale    tailnet machines: name|address|online|os
#   ssh.sh probe-many   stdin host|port lines -> host|port|up|down, in parallel
#
# The connection store itself lives in QML (~/.config/samurai/connections.json); this
# script only does the parts a shell does better.

case "${1:-}" in
import)
    [ -r "$HOME/.ssh/config" ] || exit 0
    # Include lines are followed one level (relative paths are under ~/.ssh)
    { cat "$HOME/.ssh/config"
      awk 'tolower($1) == "include" { for (i = 2; i <= NF; i++) print $i }' "$HOME/.ssh/config" | while read -r pat; do
          case $pat in /*) ;; "~/"*) pat=$HOME/${pat#\~/} ;; *) pat=$HOME/.ssh/$pat ;; esac
          # shellcheck disable=SC2086
          for f in $pat; do [ -f "$f" ] && { echo; cat "$f"; }; done
      done; } | awk '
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
    '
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
    # private keys in ~/.ssh with a public half: path|type|comment (what a key picker shows)
    for pub in "$HOME"/.ssh/*.pub; do
        [ -r "$pub" ] || continue
        priv=${pub%.pub}
        [ -r "$priv" ] || continue
        awk -v p="$priv" '{c = ""; for (i = 3; i <= NF; i++) c = c (i > 3 ? " " : "") $i; sub(/^ssh-/, "", $1); gsub(/\|/, "/", c); printf "%s|%s|%s\n", p, $1, c; exit}' "$pub"
    done
    ;;
known)
    # hosts from known_hosts, git forges left out: host|port (hashed entries cannot be read)
    for f in "$HOME/.ssh/known_hosts" /etc/ssh/ssh_known_hosts; do
        [ -r "$f" ] && cat "$f"
    done | awk '
        /^[#|@]/ { next }
        {
            n = split($1, hs, ",")
            for (i = 1; i <= n; i++) {
                h = hs[i]; port = 22
                if (h ~ /^\[.*\]:[0-9]+$/) { port = h; sub(/^.*\]:/, "", port); sub(/^\[/, "", h); sub(/\]:.*$/, "", h) }
                if (h ~ /[*?!]/ || h == "") continue
                if (h ~ /^(140\.82\.(11[2-9]|12[0-7])\.|192\.30\.25[2-5]\.|185\.199\.1(0[89]|1[01])\.)/) continue
                if (h ~ /^(github\.com|gitlab\.com|bitbucket\.org|codeberg\.org|ssh\.dev\.azure\.com|git\.sr\.ht|.*\.github\.com)$/) continue
                if (!(h ":" port in seen)) { seen[h ":" port] = 1; printf "%s|%s\n", h, port }
            }
        }' | sort -u
    ;;
tailscale)
    # machines on the tailnet: name|address|online|os (needs the tailscale CLI)
    command -v tailscale >/dev/null 2>&1 || exit 0
    tailscale status --json 2>/dev/null | python3 -I -c '
import json, sys
try:
    d = json.load(sys.stdin)
except Exception:
    sys.exit(0)
me = d.get("Self", {}).get("ID")
for p in (d.get("Peer") or {}).values():
    ips = p.get("TailscaleIPs") or []
    if not ips:
        continue
    name = (p.get("HostName") or p.get("DNSName", "").split(".")[0] or ips[0]).replace("|", "")
    print("%s|%s|%s|%s" % (name, ips[0], "up" if p.get("Online") else "down", p.get("OS", "")))
' | sort
    ;;
probe-many)
    # stdin: host|port per line; stdout: host|port|up or down (parallel, 1.5 s each)
    tmp=$(mktemp -d) || exit 1
    i=0
    while IFS='|' read -r h p; do
        [ -n "$h" ] || continue
        i=$((i + 1))
        (
            if timeout 1.5 bash -c "exec 3<>/dev/tcp/$h/${p:-22}" 2>/dev/null; then r=up; else r=down; fi
            printf '%s|%s|%s\n' "$h" "${p:-22}" "$r" > "$tmp/$i"
        ) &
    done
    wait
    cat "$tmp"/* 2>/dev/null
    rm -rf "$tmp"
    ;;
*)
    echo "usage: ssh.sh import|probe|probe-many|keys|known|tailscale" >&2
    exit 2
    ;;
esac
