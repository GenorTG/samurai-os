#!/bin/sh
# Samurai desktop status sampler.
#
# Prints one `key value...` line per metric and exits. The dashboard reads it on a
# timer; keeping the work in a script keeps the QML small and lets us test it from a
# plain shell (`sh contents/code/status.sh`).
#
# Keys: cpu mem mem_pct cpu_temp gpu net vol battery uptime
# Everything is best-effort: a missing metric prints nothing or `na`, never an error.

# --- cpu: sampled over 150 ms so the number moves -----------------------------
read_cpu() {
    set -- $(awk '/^cpu /{print $2+$3+$4+$5+$6+$7+$8, $5+$6}' /proc/stat)
    echo "$1 $2"
}
set -- $(read_cpu)
total1=$1
idle1=$2
sleep 0.15
set -- $(read_cpu)
total2=$1
idle2=$2
dtotal=$((total2 - total1))
didle=$((idle2 - idle1))
if [ "$dtotal" -gt 0 ]; then
    echo "cpu $(( (100 * (dtotal - didle)) / dtotal ))"
else
    echo "cpu 0"
fi

# --- memory ------------------------------------------------------------------
awk '/^MemTotal:/{t=$2} /^MemAvailable:/{a=$2} END{
        if (t > 0) printf "mem %d %d\nmem_pct %d\n", (t-a)/1024, t/1024, (100*(t-a))/t
    }' /proc/meminfo

# --- cpu temperature: the hottest hwmon sensor, in whole degrees --------------
temp=$(awk 'BEGIN{m=0} /_input$/{v=$1/1000; if (v>m && v<120) m=v} END{if (m>0) printf "%d", m}' \
    /sys/class/hwmon/hwmon*/temp*_input 2>/dev/null)
[ -n "$temp" ] && echo "cpu_temp $temp"

# --- gpu: NVIDIA first, then amdgpu busy percent ------------------------------
if command -v nvidia-smi >/dev/null 2>&1; then
    nvidia-smi --query-gpu=utilization.gpu,temperature.gpu,name --format=csv,noheader \
        2>/dev/null | head -1 | tr ',' '\n' | paste -sd'|' - | sed 's/^/gpu /'
elif [ -r /sys/class/drm/card0/device/gpu_busy_percent ]; then
    echo "gpu $(cat /sys/class/drm/card0/device/gpu_busy_percent)|0|AMD"
fi

# --- network: cumulative bytes, the dashboard turns it into a rate ------------
awk '!/lo:/ && /:/{
        rx += $2; tx += $10
    } END{printf "net %d %d\n", rx, tx}' /proc/net/dev

# --- volume: PipeWire via wpctl, PulseAudio via pactl ------------------------
vol="na"
if command -v wpctl >/dev/null 2>&1; then
    raw=$(wpctl get-volume @DEFAULT_AUDIO_SINK@ 2>/dev/null)
    if [ -n "$raw" ]; then
        vol=$(printf '%s' "$raw" | awk '{printf "%d", $2 * 100}')
        case $raw in *MUTED*) vol="muted $vol" ;; esac
    fi
elif command -v pactl >/dev/null 2>&1; then
    vol=$(pactl get-sink-volume @DEFAULT_SINK@ 2>/dev/null | awk 'NR==1{printf "%d", $5}')
    [ -n "$vol" ] || vol="na"
fi
echo "vol $vol"

# --- battery: the first battery, if this machine has one ---------------------
bat="na"
for b in /sys/class/power_supply/BAT*; do
    [ -r "$b/capacity" ] || continue
    bat="$(cat "$b/capacity") $(cat "$b/status" 2>/dev/null)"
    break
done
echo "battery $bat"

# --- uptime in whole minutes -------------------------------------------------
echo "uptime $(awk '{printf "%d", $1 / 60}' /proc/uptime)"
