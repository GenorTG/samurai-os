#!/bin/sh
# SPDX-FileCopyrightText: 2026 Samurai OS contributors
# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
#
# Journal categories for the Logs widget.
#
#   logs.sh sources                 id|Name|hint   (only what this machine can show)
#   logs.sh read <id> [minutes]     plain journal lines, newest last
#
# The categories are chosen around what Samurai installs: the system journal, the user
# session, failed services, Docker, Python, the AI tools, security and package changes.
# A category that would read nothing on this machine is not offered at all.
set -u

minutes=${2:-10}
case "$minutes" in
*[!0-9]*|"") minutes=10 ;;
esac
[ "$minutes" -ge 1 ] && [ "$minutes" -le 1440 ] || minutes=10
window="-${minutes} min"

have() { command -v "$1" >/dev/null 2>&1; }
unit_exists() { systemctl list-unit-files "$1" --no-legend --no-pager 2>/dev/null | grep -q "^$1"; }

# Plasmoid deprecation chatter repeats every few seconds and hides real warnings.
noise='Qt\.btoa\(|PlasmaQuick::Dialog|QML Connections: Detected function|PamAuthenticators|kscreenlocker|kde-fingerprint|ksplash|KSplash|QProcess: Destroyed|kdeconnect|wl-clipboard|org\.kde\.Klipper|variable-width font|Both point size and pixel size'
clean() { grep -vE "$noise" || true; }

journal() { journalctl --no-pager -o short-iso "$@" 2>/dev/null || true; }

# One message repeated (a kernel ACPI flood) is one line with a count, at its latest occurrence.
# Time, host and numbers do not make a message different. Journals are read deep (-n) and folded
# before trimming, or a flood would still push everything else out.
fold() {
    awk '{
        k = $0
        if (k ~ /^[0-9][0-9][0-9][0-9]-/) sub(/^[^ ]+ [^ ]+ /, "", k)
        gsub(/0x[0-9a-fA-F]+|[0-9]+/, "N", k)
        if (k == "") k = "\n" NR
        line[NR] = $0; key[NR] = k; last[k] = NR; seen[k]++
    }
    END {
        for (i = 1; i <= NR; i++) {
            k = key[i]
            if (last[k] == i) print line[i] (seen[k] > 1 ? "  (×" seen[k] ")" : "")
        }
    }'
}

sources() {
    printf '%s\n' "system|System|Warnings from the system journal"
    printf '%s\n' "all|Everything|The latest messages, repeats folded"
    printf '%s\n' "services|Services|Failed units and the errors that stopped them"
    printf '%s\n' "user|Your session|Warnings from the desktop session"
    printf '%s\n' "boot|Boot and kernel|Kernel messages from this boot"
    printf '%s\n' "desktop|Desktop|Plasma, KWin and the Samurai desktop"
    printf '%s\n' "security|Security|sudo, polkit, sshd and the firewall"
    [ -r /var/log/pacman.log ] && printf '%s\n' "packages|Packages|What pacman installed or removed"
    if have docker || unit_exists docker.service; then
        printf '%s\n' "docker|Docker|The Docker daemon and containers"
    fi
    if have python3; then
        printf '%s\n' "python|Python|Tracebacks, modules and Python services"
    fi
    if have ollama || have claude || have codex || have opencode || have aider; then
        printf '%s\n' "ai|AI tools|Ollama, Claude, Codex, OpenCode and friends"
    fi
}

read_category() {
    case "$1" in
    all)
        journal -n 20000 --since "$window"
        ;;
    system)
        journal -p warning -n 20000 --since "$window" | clean
        ;;
    services)
        failed=$(systemctl --failed --no-legend --no-pager 2>/dev/null || true)
        [ -n "$failed" ] && printf '%s\n\n' "$failed"
        journal -p err -n 20000 --since "$window" | clean
        ;;
    user)
        journal --user -p warning -n 20000 --since "$window" | clean
        ;;
    boot)
        journal -k -n 100000 -b | clean
        ;;
    desktop)
        journal --user -n 20000 --since "$window" \
            | grep -Ei 'plasmashell|kwin|qmlterm|org\.samurai|plasmoid|kwin_wayland' | clean || true
        ;;
    security)
        journal -n 20000 --since "$window" \
            | grep -Ei 'sudo|polkit|sshd|audit|firewalld|login|session opened|authentication' | clean || true
        ;;
    packages)
        [ -r /var/log/pacman.log ] && tail -n 120 /var/log/pacman.log
        ;;
    docker)
        if unit_exists docker.service; then
            journal -u docker.service -n 20000 --since "$window" | clean
        else
            journal -n 20000 --since "$window" | grep -iE 'docker|containerd' | clean || true
        fi
        ;;
    python)
        journal -n 20000 --since "$window" \
            | grep -Ei 'python|traceback|modulenotfound|pip |venv' | clean || true
        ;;
    ai)
        for unit in ollama.service samurai-ollama.service; do
            if unit_exists "$unit"; then
                journal -u "$unit" -n 20000 --since "$window" | clean
            fi
        done
        journal -n 20000 --since "$window" \
            | grep -Ei 'ollama|claude|codex|opencode|aider|llama' | clean || true
        ;;
    *)
        exit 2
        ;;
    esac
}

case "${1:-sources}" in
sources) sources ;;
read)
    [ $# -ge 2 ] || exit 2
    # pacman.log is a history: each line stays
    if [ "$2" = packages ]; then read_category "$2"; else read_category "$2" | fold | tail -n 1000; fi
    ;;
*) exit 2 ;;
esac
