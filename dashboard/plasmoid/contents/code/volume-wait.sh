#!/bin/bash
# Prints the default sink's volume line. Without "now" it first waits for the audio server's next
# sink/server change (`pactl subscribe`) and exits the moment that happens (no process is left
# behind). The numeric argument only makes each command string unique, so Plasma's executable
# engine runs it again instead of treating it as the source it has just finished.
if [ "${1:-}" != now ]; then
    exec 3< <(exec pactl subscribe 2>/dev/null)
    pid=$!
    grep --line-buffered -m1 -E "on (sink|server) " <&3 >/dev/null
    seen=$?
    kill "$pid" 2>/dev/null
    # pactl ended without an event: fail, so the caller backs off instead of re-arming at once
    [ "$seen" = 0 ] || exit 1
fi
wpctl get-volume @DEFAULT_AUDIO_SINK@
