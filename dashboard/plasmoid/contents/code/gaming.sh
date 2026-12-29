#!/bin/sh
# SPDX-FileCopyrightText: 2026 Samurai OS contributors
# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
#
# Gaming backend for the Gaming widget.
#
#   gaming.sh status             key|value lines: tools, game mode, overlay, power, steam
#   gaming.sh games              source|id|name|sizeGiB|lastPlayed|cover   (recently played or added first)
#   gaming.sh stats              key|value lines: gpu name/util/temp/vram, cpu temp
#   gaming.sh play <source> <id> start a game (steam appid, or heroic legendary/gog/sideload id)
#   gaming.sh mode on|off        game mode: performance profile + GameMode + no sleep/lock
#   gaming.sh overlay on|off     MangoHud FPS overlay for games started through Steam
#   gaming.sh steam | bigpicture | restart-steam | heroic | protonup | store
#
# Why game mode is a held session and not a launch wrapper: `gamemoderun steam
# -applaunch N` wraps only the Steam *client call*; when Steam already runs it forwards
# the request and the game never sees GameMode. A GameMode client held open for as long
# as the switch is on makes gamemoded apply its system-wide part (CPU governor, GPU
# performance level, screensaver inhibit) to whatever is played, however it is started.
#
# The overlay works the same way round: MangoHud is a Vulkan layer that is enabled by
# MANGOHUD=1 in the environment of the process tree, so Steam itself has to be started
# with it. If Steam is already running the change applies after a Steam restart, and the
# status says so instead of pretending.
set -u

# Programs are started in their own systemd scope (app_bg below), the way KDE launches
# apps: otherwise they live in plasmashell's cgroup and die when plasmashell restarts
# (2026-12-06: Steam opened from the desktop was killed that way).

have() { command -v "$1" >/dev/null 2>&1; }

conf_dir=${XDG_CONFIG_HOME:-$HOME/.config}/samurai
conf=$conf_dir/gaming.conf
unit=samurai-game-mode

conf_get() { [ -r "$conf" ] && sed -n "s/^$1=//p" "$conf" | tail -1; }
conf_set() {
    mkdir -p "$conf_dir"
    { [ -r "$conf" ] && grep -v "^$1=" "$conf"; echo "$1=$2"; } > "$conf.tmp" && mv "$conf.tmp" "$conf"
}

# detached: the widget never waits on a launcher
# Detached in its own session too: the widget's process runner may kill its process group.
app_bg() {
    name=$1; shift
    if command -v systemd-run >/dev/null 2>&1; then
        setsid -f systemd-run --user --scope --collect --quiet --slice=app.slice \
            --unit="app-samurai-$name-$(date +%s%N).scope" -- "$@" </dev/null >/dev/null 2>&1
    else
        setsid -f "$@" </dev/null >/dev/null 2>&1
    fi
}

steam_roots() {
    for r in "$HOME/.local/share/Steam" "$HOME/.steam/steam"; do
        [ -d "$r" ] && readlink -f "$r"
    done | awk '!seen[$0]++'
}

libraries() {
    for root in $(steam_roots); do
        echo "$root/steamapps"
        for vdf in "$root/steamapps/libraryfolders.vdf" "$root/config/libraryfolders.vdf"; do
            [ -r "$vdf" ] && awk -F'"' '/^[[:space:]]*"path"/ { print $4 "/steamapps" }' "$vdf"
        done
    done | awk '!seen[$0]++'
}

steam_cover() {
    # Steam caches the library art per appid. Newer clients keep each file in a hash directory
    # and call the poster library_capsule.jpg. Posters first, then the wide header.
    for name in library_600x900.jpg library_capsule.jpg header.jpg library_header.jpg; do
        for root in $(steam_roots); do
            c=$(find "$root/appcache/librarycache/$1" -maxdepth 2 -name "$name" 2>/dev/null | head -1)
            [ -n "$c" ] || c=$(find "$root/appcache/librarycache" -maxdepth 1 -name "${1}_$name" 2>/dev/null | head -1)
            [ -n "$c" ] && { echo "$c"; return; }
        done
    done
}

steam_games() {
    for apps in $(libraries); do
        [ -d "$apps" ] || continue
        for manifest in "$apps"/appmanifest_*.acf; do
            [ -r "$manifest" ] || continue
            awk -F'"' '
                /"appid"/       && id == ""     { id = $4 }
                /"name"/        && name == ""   { name = $4 }
                /"SizeOnDisk"/                  { size = $4 }
                /"LastPlayed"/                  { played = $4 }
                END {
                    if (id == "" || name == "") exit
                    if (id == "228980") exit                         # Steamworks redistributables
                    if (name ~ /^Proton |^Steam Linux Runtime|^Legacy Steam Runtime/) exit # tools, not games
                    gsub(/\|/, " ", name)
                    printf "steam|%s|%s|%.1f|%s\n", id, name, size / 1073741824, (played == "" ? 0 : played)
                }' "$manifest" | while IFS='|' read -r src id name size played; do
                recent=$played
                [ "$recent" != 0 ] || recent=$(stat -c %Y "$manifest")
                printf '%s|%s|%s|%s|%s|%s|%s\n' "$recent" "$src" "$id" "$name" "$size" "$played" "$(steam_cover "$id")"
            done
        done
    done
}

heroic_games() {
    # Heroic keeps the Epic list in legendary's installed.json, GOG in its own store file
    # and the games added by hand in sideload_apps. All are JSON; python is part of the base system.
    have python3 || return 0
    python3 - "$HOME" <<'PY' 2>/dev/null
import datetime, json, os, sys
home = sys.argv[1]
def load(p):
    try:
        with open(p) as f: return json.load(f)
    except Exception: return None
# titles and posters (web addresses) are in Heroic's own library cache
meta = {}
for file, key in (("legendary_library.json", "library"), ("gog_library.json", "games")):
    for g in (load(os.path.join(home, ".config/heroic/store_cache", file)) or {}).get(key, []):
        meta[g.get("app_name")] = g
times = load(os.path.join(home, ".config/heroic/store/timestamp.json")) or {}
def stamp(app):
    try:
        text = times[app]["lastPlayed"].replace("Z", "+00:00")
        return int(datetime.datetime.fromisoformat(text).timestamp())
    except Exception: return 0
def added(app):
    try: return int(os.path.getmtime(os.path.join(home, f".config/heroic/GamesConfig/{app}.json")))
    except OSError: return 0
def row(source, app, title, size, g=None):
    g = g or meta.get(app, {})
    name = str(g.get("title") or title or app).replace("|", " ")
    art = str(g.get("art_square") or g.get("art_cover") or "").removeprefix("file://")
    if not (art.startswith("https://") or os.path.isfile(art)) or "|" in art or "\n" in art:
        art = ""
    played = stamp(app)
    print(f"{played or added(app)}|{source}|{app}|{name}|{size:.1f}|{played}|{art}")
for g in (load(os.path.join(home, ".config/heroic/sideload_apps/library.json")) or {}).get("games", []):
    if g.get("app_name") and g.get("is_installed", True):
        row("sideload", g["app_name"], None, 0, g)
legendary = load(os.path.join(home, ".config/heroic/legendaryConfig/legendary/installed.json")) \
         or load(os.path.join(home, ".config/legendary/installed.json")) or {}
for app, g in legendary.items():
    row("legendary", app, g.get("title"), (g.get("install_size") or 0) / 1073741824)
gog = load(os.path.join(home, ".config/heroic/gog_store/installed.json")) or {}
for g in gog.get("installed", []):
    if g.get("appName"):
        row("gog", g["appName"], None, 0)
PY
}

games() {
    { steam_games; heroic_games; } | sort -t'|' -k1,1nr | cut -d'|' -f2- | head -60
}

# Power profiles go through PowerDevil first: it runs in the session and is authorised
# by it, while powerprofilesctl from anything outside the active session (a user unit,
# ssh) is refused by polkit.
get_profile() {
    qdbus6 org.kde.Solid.PowerManagement /org/kde/Solid/PowerManagement/Actions/PowerProfile currentProfile 2>/dev/null \
        || powerprofilesctl get 2>/dev/null
}
set_profile() {
    qdbus6 org.kde.Solid.PowerManagement /org/kde/Solid/PowerManagement/Actions/PowerProfile setProfile "$1" >/dev/null 2>&1 \
        || powerprofilesctl set "$1" 2>/dev/null
}

mode_active() { systemctl --user is-active --quiet "$unit"; }

status() {
    for t in steam gamemoderun mangohud gamescope heroic protonup-qt; do
        printf '%s|%s\n' "$t" "$(have "$t" && echo yes || echo no)"
    done
    printf 'mode|%s\n' "$(mode_active && echo on || echo off)"
    printf 'overlay|%s\n' "$([ "$(conf_get overlay)" = 1 ] && echo on || echo off)"
    # the overlay is live only if the running Steam was started with it
    live=no
    pid=$(pgrep -x steam | head -1)
    if [ -n "$pid" ]; then
        printf 'steam_running|yes\n'
        tr '\0' '\n' < "/proc/$pid/environ" 2>/dev/null | grep -qx 'MANGOHUD=1' && live=yes
    else
        printf 'steam_running|no\n'
    fi
    printf 'overlay_live|%s\n' "$live"
    printf 'power|%s\n' "$(get_profile || echo none)"
}

stats() {
    if have nvidia-smi; then
        nvidia-smi --query-gpu=name,utilization.gpu,temperature.gpu,memory.used,memory.total \
            --format=csv,noheader,nounits 2>/dev/null | head -1 \
            | awk -F', *' '{ printf "gpu|%s\ngpu_util|%s\ngpu_temp|%s\nvram_used|%s\nvram_total|%s\n", $1, $2, $3, $4, $5 }'
    else
        for card in /sys/class/drm/card*/device; do
            [ -r "$card/gpu_busy_percent" ] || continue
            printf 'gpu|%s\n' "AMD GPU"
            printf 'gpu_util|%s\n' "$(cat "$card/gpu_busy_percent")"
            t=$(cat "$card"/hwmon/hwmon*/temp1_input 2>/dev/null | head -1)
            [ -n "$t" ] && printf 'gpu_temp|%s\n' "$((t / 1000))"
            break
        done
    fi
    for h in /sys/class/hwmon/hwmon*; do
        case "$(cat "$h/name" 2>/dev/null)" in
        coretemp | k10temp | zenpower)
            t=$(cat "$h/temp1_input" 2>/dev/null) && printf 'cpu_temp|%s\n' "$((t / 1000))"
            break ;;
        esac
    done
}

start_steam() {
    # Steam inherits the overlay switch; detached so the widget never waits on it.
    if [ "$(conf_get overlay)" = 1 ] && have mangohud; then
        MANGOHUD=1 app_bg steam steam "$@"
    else
        app_bg steam steam "$@"
    fi
}

play() {
    src=${1:-}
    id=${2:-}
    case "$src" in
    steam)
        case "$id" in "" | *[!0-9]*) echo "gaming: steam appid must be a number" >&2; exit 2 ;; esac
        have steam || { echo "gaming: steam is not installed" >&2; exit 3; }
        if pgrep -x steam >/dev/null; then
            app_bg steam steam "steam://rungameid/$id"
        else
            start_steam "steam://rungameid/$id"
        fi
        ;;
    legendary | gog | sideload)
        case "$id" in "" | *[!A-Za-z0-9_-]*) echo "gaming: bad game id" >&2; exit 2 ;; esac
        have heroic || { echo "gaming: heroic is not installed" >&2; exit 3; }
        app_bg heroic xdg-open "heroic://launch?appName=$id&runner=$src"
        ;;
    *) echo "gaming: unknown source '$src'" >&2; exit 2 ;;
    esac
}

# Puts the saved power profile back (balanced when none). Safe to run twice: the unit's
# ExecStopPost runs it when the unit ends for any reason, `mode off` runs it too.
restore_power() {
    prev=$(conf_get previous_power)
    prev=${prev:-balanced}
    i=0
    while [ $i -lt 5 ]; do
        set_profile "$prev"
        [ "$(get_profile)" = "$prev" ] && break
        sleep 0.5
        i=$((i + 1))
    done
    conf_set previous_power ""
}

mode() {
    case "${1:-}" in
    on)
        mode_active && { echo on; return; }
        # a leftover "performance" is not the user's profile: keep the one saved earlier
        cur=$(get_profile)
        saved=$(conf_get previous_power)
        if [ -z "$saved" ] || [ "$cur" != performance ]; then
            conf_set previous_power "$cur"
        fi
        # One held process: blocks sleep and idle lock, and is a GameMode client.
        set -- systemd-inhibit --what=idle:sleep --who="Samurai game mode" --why="Playing" sleep infinity
        have gamemoderun && set -- gamemoderun "$@"
        self=$(readlink -f "$0")
        # the unit puts the profile back whenever it ends (stop, crash, logout)
        if ! systemd-run --user --quiet --collect --unit="$unit" \
                -p "ExecStopPost=/bin/sh $self mode restore-power" "$@"; then
            restore_power
            exit 1
        fi
        set_profile performance
        echo on
        ;;
    off)
        systemctl --user stop "$unit" 2>/dev/null
        restore_power
        echo off
        ;;
    restore-power) restore_power ;;
    *) echo "usage: gaming.sh mode on|off" >&2; exit 2 ;;
    esac
}

case "${1:-status}" in
status) status ;;
games) games ;;
stats) stats ;;
play) shift; play "$@" ;;
launch) shift; play steam "${1:-}" ;;        # older callers
mode) shift; mode "$@" ;;
overlay)
    case "${2:-}" in
    on) conf_set overlay 1 ;;
    off) conf_set overlay 0 ;;
    *) echo "usage: gaming.sh overlay on|off" >&2; exit 2 ;;
    esac ;;
steam) start_steam ;;
bigpicture) if pgrep -x steam >/dev/null; then app_bg steam steam steam://open/bigpicture; else start_steam -gamepadui; fi ;;
store) if pgrep -x steam >/dev/null; then app_bg steam steam steam://store; else start_steam steam://store; fi ;;
restart-steam)
    if pgrep -x steam >/dev/null; then
        steam -shutdown >/dev/null 2>&1
        i=0
        while pgrep -x steam >/dev/null && [ $i -lt 30 ]; do sleep 1; i=$((i + 1)); done
    fi
    start_steam ;;
opts)
    # per-game launch wrappers in Steam's own LaunchOptions (steam-launchopts.py)
    shift
    exec python3 -I "$(dirname "$0")/steam-launchopts.py" "$@" ;;
friends) if pgrep -x steam >/dev/null; then app_bg steam steam steam://open/friends; else start_steam steam://open/friends; fi ;;
downloads) if pgrep -x steam >/dev/null; then app_bg steam steam steam://open/downloads; else start_steam steam://open/downloads; fi ;;
heroic) app_bg heroic heroic ;;
protonup) app_bg protonup protonup-qt ;;
*) echo "usage: gaming.sh status | games | stats | play <src> <id> | mode on|off | overlay on|off | steam | bigpicture | store | friends | downloads | restart-steam | heroic | protonup" >&2; exit 2 ;;
esac
