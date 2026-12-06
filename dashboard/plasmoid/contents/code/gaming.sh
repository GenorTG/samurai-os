#!/bin/sh
# SPDX-FileCopyrightText: 2026 Samurai OS contributors
# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
#
# Gaming backend for the Gaming widget.
#
#   gaming.sh status           key|value lines (tools, GameMode, power profile)
#   gaming.sh games            appid|name|sizeGiB|lastPlayed, most recent first
#   gaming.sh launch <appid> [gamemode] [mangohud]
#   gaming.sh boost on|off     performance / balanced power profile
#   gaming.sh steam|bigpicture start Steam (or its Big Picture UI)
#
# Steam libraries are read from libraryfolders.vdf, so a second drive works the
# same way as the default one. Nothing is launched unless the appid is a number.
set -u

have() { command -v "$1" >/dev/null 2>&1; }

steam_roots() {
    [ -d "$HOME/.steam/steam" ] && echo "$HOME/.steam/steam"
    [ -d "$HOME/.local/share/Steam" ] && echo "$HOME/.local/share/Steam"
}

libraries() {
    seen=""
    for root in $(steam_roots); do
        [ -d "$root/steamapps" ] || continue
        case " $seen " in *" $root/steamapps "*) continue ;; esac
        echo "$root/steamapps"
        seen="$seen $root/steamapps"
        [ -r "$root/steamapps/libraryfolders.vdf" ] || continue
        awk -F'"' '/^[[:space:]]*"path"/ { print $4 "/steamapps" }' \
            "$root/steamapps/libraryfolders.vdf"
    done
}

games() {
    for apps in $(libraries); do
        [ -d "$apps" ] || continue
        for manifest in "$apps"/appmanifest_*.acf; do
            [ -r "$manifest" ] || continue
            awk -F'"' '
                /"appid"/       { id = $4 }
                /"name"/        { name = $4 }
                /"SizeOnDisk"/  { size = $4 }
                /"LastPlayed"/  { played = $4 }
                END {
                    if (id == "" || name == "" || id == "228980") exit   # Steamworks redistributables
                    gsub(/\|/, " ", name)
                    printf "%s|%s|%d|%s\n", id, name, size / 1073741824, (played == "" ? 0 : played)
                }' "$manifest"
        done
    done | sort -t'|' -k4,4nr | head -8
}

status() {
    printf 'steam|%s\n' "$(have steam && echo yes || echo no)"
    printf 'gamemode|%s\n' "$(have gamemoderun && echo yes || echo no)"
    printf 'mangohud|%s\n' "$(have mangohud && echo yes || echo no)"
    printf 'gamescope|%s\n' "$(have gamescope && echo yes || echo no)"
    if have gamemoded && gamemoded -s 2>/dev/null | grep -q 'is active'; then
        printf 'gamemode_active|yes\n'
    else
        printf 'gamemode_active|no\n'
    fi
    if have powerprofilesctl; then
        printf 'power|%s\n' "$(powerprofilesctl get 2>/dev/null || echo unknown)"
        printf 'power_profiles|%s\n' "$(powerprofilesctl list 2>/dev/null | grep -c '^  ' || echo 0)"
    else
        printf 'power|none\n'
        printf 'power_profiles|0\n'
    fi
    if pgrep -x steam >/dev/null 2>&1; then
        printf 'steam_running|yes\n'
    else
        printf 'steam_running|no\n'
    fi
    printf 'games|%s\n' "$(games | wc -l)"
}

launch() {
    id=${1:-}
    gm=${2:-0}
    mh=${3:-0}
    case "$id" in
    "" | *[!0-9]*) echo "gaming: appid must be a number" >&2; exit 2 ;;
    esac
    have steam || { echo "gaming: steam is not installed" >&2; exit 3; }
    set -- steam -applaunch "$id"
    if [ "$mh" = "1" ] && have mangohud; then
        set -- mangohud "$@"
    fi
    if [ "$gm" = "1" ] && have gamemoderun; then
        set -- gamemoderun "$@"
    fi
    exec "$@"
}

boost() {
    want=${1:-}
    case "$want" in
    on|performance) profile=performance ;;
    off|balanced) profile=balanced ;;
    *) echo "usage: gaming.sh boost on|off" >&2; exit 2 ;;
    esac
    have powerprofilesctl || { echo "gaming: power-profiles-daemon is not installed" >&2; exit 3; }
    powerprofilesctl set "$profile" || exit 1
    powerprofilesctl get
}

case "${1:-status}" in
status) status ;;
games) games ;;
launch) shift; launch "$@" ;;
boost) shift; boost "$@" ;;
steam) exec steam ;;
bigpicture) exec steam -gamepadui ;;
*) echo "usage: gaming.sh status | games | launch <appid> [gamemode] [mangohud] | boost on|off | steam | bigpicture" >&2; exit 2 ;;
esac
