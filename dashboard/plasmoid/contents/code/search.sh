#!/bin/sh
# SPDX-FileCopyrightText: 2026 Samurai OS contributors
# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
#
# The search widget's backend: applications and a few desktop actions.
#
#   search.sh query <text>    rank|id|Name|Icon|kind|comment   (best ten)
#   search.sh launch <id>     start one of them
#
# Desktop entries are read, not guessed: a hidden entry, a service or an entry without a
# name is not something a person can launch. Launching goes through gtk-launch, which
# parses Exec itself, so a %U or a quoting rule in a field never reaches a shell here.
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

query=${1:-}
text=${2:-}
lower=$(printf '%s' "$text" | tr '[:upper:]' '[:lower:]')

if [ "$query" = "query" ]; then
    found=$(mktemp) || exit 1
    for dir in /usr/share/applications "$HOME/.local/share/applications"; do
        [ -d "$dir" ] || continue
        for f in "$dir"/*.desktop; do
            [ -r "$f" ] || continue
            awk -v file="$(basename "$f" .desktop)" -v q="$lower" '
                BEGIN { section = ""; name = ""; icon = ""; comment = ""; generic = ""
                        keywords = ""; exec = ""; hidden = 0 }
                /^\[/ { section = $0; next }
                section != "[Desktop Entry]" { next }
                /^Name=/         { if (name == "") name = substr($0, 6) }
                /^GenericName=/  { if (generic == "") generic = substr($0, 13) }
                /^Comment=/      { if (comment == "") comment = substr($0, 9) }
                /^Keywords=/     { keywords = substr($0, 10) }
                /^Exec=/         { exec = substr($0, 6) }
                /^Icon=/         { icon = substr($0, 6) }
                /^NoDisplay=true/ { hidden = 1 }
                /^Hidden=true/    { hidden = 1 }
                /^Type=/         { if ($0 != "Type=Application") hidden = 1 }
                END {
                    if (hidden || name == "" || icon == "") exit
                    haystack = tolower(name " " generic " " comment " " keywords " " exec)
                    if (q != "" && index(haystack, q) == 0) exit
                    rank = (q == "" || index(tolower(name), q) == 1) ? 0 : 1
                    gsub(/\|/, " ", name); gsub(/\|/, " ", icon); gsub(/\|/, " ", comment)
                    if (comment == "") comment = generic
                    print rank "|" file "|" name "|" icon "|Application|" comment
                }' "$f"
        done
    done > "$found" 2>/dev/null

    # The actions that are ours rather than an installed application.
    for row in \
        "0|@toolbox|Samurai Toolbox|applications-system|Action|Updates, health, apps and cleanup" \
        "0|@settings|System Settings|preferences-system|Action|Change how this machine behaves" \
        "0|@terminal|Konsole|utilities-terminal|Action|A terminal window" \
        "0|@lock|Lock screen|system-lock-screen|Action|Step away for a moment"; do
        rest=${row#*|}
        name=$(printf '%s' "$rest" | cut -d'|' -f2)
        haystack=$(printf '%s' "$row" | tr '[:upper:]' '[:lower:]')
        case "$haystack" in
        *"$lower"*) printf '%s\n' "$row" >> "$found" ;;
        esac
    done

    if [ -n "$lower" ]; then
        sort -t'|' -k1,1n -k3,3 "$found" | head -10
    else
        sort -t'|' -k3,3 "$found" | head -10
    fi
    rm -f "$found"
    exit 0
fi

if [ "$query" = "launch" ]; then
    id=${2:-}
    case "$id" in
    "" | *[!A-Za-z0-9@._+-]*) exit 2 ;;
    esac
    case "$id" in
    @toolbox)  app toolbox samurai-toolbox ;;
    @settings) app settings systemsettings6 ;;
    @terminal) app konsole konsole ;;
    @lock)     exec loginctl lock-session ;;
    esac
    if command -v gtk-launch >/dev/null 2>&1; then
        app "$id" gtk-launch "$id"
    fi
    for dir in "$HOME/.local/share/applications" /usr/share/applications; do
        if [ -r "$dir/$id.desktop" ]; then
            app "$id" kioclient exec "$dir/$id.desktop"
        fi
    done
    exit 1
fi

echo "usage: search.sh query <text> | launch <id>" >&2
exit 2
