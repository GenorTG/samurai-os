#!/bin/sh
# Media control over MPRIS.
#
#   media.sh status   print: player, title, artist, album, state, art, pos, len
#   media.sh playpause | next | prev | stop
#
# playerctl is used when it is installed; otherwise the same information is read
# straight from D-Bus so the pane still works on a minimal install.

set -u

players() {
    if command -v playerctl >/dev/null 2>&1; then
        playerctl -l 2>/dev/null
    else
        qdbus6 2>/dev/null | sed -n 's/^org\.mpris\.MediaPlayer2\.//p'
    fi
}

pick() {
    # Prefer a player that is actually playing over one that is merely open.
    for p in $(players); do
        st=$(playerctl -p "$p" status 2>/dev/null)
        [ "$st" = "Playing" ] && { echo "$p"; return; }
    done
    players | head -1
}

ctl() {
    p=$(pick)
    [ -n "$p" ] || exit 0
    if command -v playerctl >/dev/null 2>&1; then
        # playerctl's verbs are play-pause / previous; ours are the MPRIS method names
        verb=$1; shift
        case "$verb" in
        playpause) verb=play-pause ;;
        prev)      verb=previous ;;
        esac
        exec playerctl -p "$p" "$verb" "$@"
    fi
    case "$1" in
    playpause) method=PlayPause ;;
    next)      method=Next ;;
    prev)      method=Previous ;;
    stop)      method=Stop ;;
    *)         exit 2 ;;
    esac
    qdbus6 "org.mpris.MediaPlayer2.$p" /org/mpris/MediaPlayer2 org.mpris.MediaPlayer2.Player."$method"
}

status() {
    p=$(pick)
    if [ -z "$p" ]; then
        echo "state Stopped"
        exit 0
    fi
    echo "player $p"

    if command -v playerctl >/dev/null 2>&1; then
        echo "state $(playerctl -p "$p" status 2>/dev/null || echo Stopped)"
        echo "title $(playerctl -p "$p" metadata title 2>/dev/null)"
        echo "artist $(playerctl -p "$p" metadata artist 2>/dev/null)"
        echo "album $(playerctl -p "$p" metadata album 2>/dev/null)"
        echo "art $(playerctl -p "$p" metadata mpris:artUrl 2>/dev/null)"
        # position and length in whole seconds: what a progress bar needs
        pos=$(playerctl -p "$p" position 2>/dev/null | cut -d. -f1)
        len=$(playerctl -p "$p" metadata mpris:length 2>/dev/null)
        [ -n "$pos" ] && echo "pos ${pos:-0}"
        # mpris:length is microseconds
        case "$len" in
            ''|*[!0-9]*) ;;
            *) echo "len $((len / 1000000))" ;;
        esac
        exit 0
    fi

    raw=$(qdbus6 "org.mpris.MediaPlayer2.$p" /org/mpris/MediaPlayer2 \
                 org.freedesktop.DBus.Properties.Get org.mpris.MediaPlayer2.Player Metadata 2>/dev/null)
    echo "state $(qdbus6 "org.mpris.MediaPlayer2.$p" /org/mpris/MediaPlayer2 \
                         org.freedesktop.DBus.Properties.Get org.mpris.MediaPlayer2.Player PlaybackStatus 2>/dev/null)"
    printf '%s\n' "$raw" | awk '
        /xesam:title:/   { sub(/^.*xesam:title: */, "");      print "title "  $0 }
        /xesam:artist:/  { sub(/^.*xesam:artist: */, "");     print "artist " $0 }
        /xesam:album:/   { sub(/^.*xesam:album: */, "");      print "album "  $0 }
        /mpris:artUrl:/  { sub(/^.*mpris:artUrl: */, "");     print "art "    $0 }'
}

case "${1:-status}" in
status)    status ;;
playpause|next|prev|stop) ctl "$1" ;;
seek)      ctl position "${2:?seconds}" ;;
*)         exit 2 ;;
esac
