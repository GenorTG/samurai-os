#!/bin/sh
# Monitor pane sampler: one `key value...` line per metric, then exit.
# Kept in a script so the quoting stays readable and `sh monitor.sh` can be tested.

read_cpu() {
    set -- $(awk '/^cpu /{print $2+$3+$4+$5+$6+$7+$8, $5+$6}' /proc/stat)
    echo "$1 $2"
}
set -- $(read_cpu)
t1=$1
i1=$2
sleep 0.2
set -- $(read_cpu)
t2=$1
i2=$2
if [ "$t2" -gt "$t1" ]; then
    echo "cpu $(( (100 * ((t2 - t1) - (i2 - i1))) / (t2 - t1) ))"
else
    echo "cpu 0"
fi

awk '/^MemTotal:/{t=$2} /^MemAvailable:/{a=$2} END{
        if (t > 0) printf "mem %d %d\n", (t-a)/1024, t/1024
    }' /proc/meminfo

awk '/^SwapTotal:/{t=$2} /^SwapFree:/{f=$2} END{printf "swap %d %d\n", (t-f)/1024, t/1024}' /proc/meminfo

awk '{print "load", $1, $2, $3}' /proc/loadavg

awk '{printf "up %d\n", $1 / 60}' /proc/uptime

if command -v nvidia-smi >/dev/null 2>&1; then
    nvidia-smi --query-gpu=utilization.gpu,temperature.gpu,name --format=csv,noheader \
        2>/dev/null | head -1 | tr ',' '\n' | paste -sd'|' - | sed 's/^/gpu /'
elif [ -r /sys/class/drm/card0/device/gpu_busy_percent ]; then
    echo "gpu $(cat /sys/class/drm/card0/device/gpu_busy_percent)|0|AMD"
fi
