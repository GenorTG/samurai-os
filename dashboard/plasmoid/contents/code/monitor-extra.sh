#!/bin/sh
# Monitor pane, the details the daemon's quick metrics do not carry. One `key value...` line each:
#   core <n> <pct> <mhz>       per CPU thread: usage over 0.3 s and current clock
#   mem2 <cached> <buffers> <shmem> <avail>   MiB
#   disk <mount> <used-bytes> <size-bytes>    real file systems, one line per distinct volume
#   net <iface> <rx-bytes> <tx-bytes>         counters; the pane turns them into rates
#   proc <name> <cpu%> <rss-MiB>              five busiest processes
#   temp <label> <celsius>    fan <label> <rpm>
#   gpu2 <mem-used> <mem-total> <power-W> <clock-MHz> <mem-clock-MHz> <pstate>
#   bat <percent> <status> <watts>
#   tasks <running> <total>
milli() { awk '{printf "%d", $1 / 1000}' "$1" 2>/dev/null; }
stat() { awk '/^cpu[0-9]/{print $1, $2+$3+$4+$5+$6+$7+$8, $5+$6}' /proc/stat; }
stat > /tmp/.samurai-mon.$$
sleep 0.3
stat | while read -r name t2 i2; do
    read -r _ t1 i1 <<EOT
$(/usr/bin/grep "^$name " /tmp/.samurai-mon.$$)
EOT
    n=${name#cpu}
    f=$(cat "/sys/devices/system/cpu/$name/cpufreq/scaling_cur_freq" 2>/dev/null || echo 0)
    if [ "$t2" -gt "$t1" ]; then p=$(( 100 * ((t2 - t1) - (i2 - i1)) / (t2 - t1) )); else p=0; fi
    echo "core $n $p $(( ${f:-0} / 1000 ))"
done
rm -f /tmp/.samurai-mon.$$

awk '/^Cached:/{c=$2} /^Buffers:/{b=$2} /^Shmem:/{s=$2} /^MemAvailable:/{a=$2}
     END{printf "mem2 %d %d %d %d\n", c/1024, b/1024, s/1024, a/1024}' /proc/meminfo

df -B1 --output=target,used,size -x tmpfs -x devtmpfs -x efivarfs -x squashfs -x overlay -x vfat 2>/dev/null \
    | tail -n +2 | awk '!seen[$2 FS $3]++ && $3 > 0 && $1 !~ /^\/(run|boot\/efi)/ {print "disk", $1, $2, $3}' | head -4

awk 'NR>2 { sub(":", "", $1); if ($1 != "lo") print "net", $1, $2, $10 }' /proc/net/dev

ps -eo pcpu=,rss=,comm= --sort=-pcpu 2>/dev/null | head -5 \
    | awk '{c=$3; for (i=4;i<=NF;i++) c=c "_" $i; printf "proc %s %s %d\n", c, $1, $2/1024}'

for h in /sys/class/hwmon/hwmon*; do
    name=$(cat "$h/name" 2>/dev/null)
    case $name in
    coretemp)  for t in "$h"/temp*_input; do
                   l=$(cat "${t%_input}_label" 2>/dev/null)
                   case $l in Package*) echo "temp CPU $(milli "$t")";; esac
               done ;;
    nvme)      for t in "$h"/temp1_input; do [ -r "$t" ] && echo "temp SSD $(milli "$t")"; done ;;
    iwlwifi*)  v=$(milli "$h/temp1_input"); [ -n "$v" ] && echo "temp Wi-Fi $v" ;;
    esac
    for f in "$h"/fan*_input; do
        [ -r "$f" ] && { fans=$((${fans:-0} + 1)); echo "fan $fans $(cat "$f")"; }
    done
done 2>/dev/null

if command -v nvidia-smi >/dev/null 2>&1; then
    nvidia-smi --query-gpu=memory.used,memory.total,power.draw,clocks.gr,clocks.mem,pstate \
        --format=csv,noheader,nounits 2>/dev/null | head -1 | tr -d ' ' | awk -F, '{printf "gpu2 %s %s %s %s %s %s\n", $1,$2,$3,$4,$5,$6}'
fi

for b in /sys/class/power_supply/BAT*; do
    [ -r "$b/capacity" ] || continue
    w=$(awk '{printf "%d", $1 / 1000000}' "$b/power_now" 2>/dev/null)
    echo "bat $(cat "$b/capacity") $(tr ' ' _ < "$b/status") ${w:-0}"
    break
done
awk '{split($4, a, "/"); print "tasks", a[1], a[2]}' /proc/loadavg
