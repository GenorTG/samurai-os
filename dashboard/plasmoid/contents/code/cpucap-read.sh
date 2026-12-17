#!/bin/sh
# Prints CPU frequency limits and temperature data for the widget. No root needed.
for d in /sys/devices/system/cpu/cpu[0-9]*/cpufreq; do
    read -r cur < "$d/scaling_max_freq"
    read -r top < "$d/cpuinfo_max_freq"
    read -r low < "$d/cpuinfo_min_freq"
    echo "freq $cur $top $low"
done
found=
for h in /sys/class/hwmon/hwmon*; do
    [ -r "$h/name" ] || continue
    read -r name < "$h/name"
    case $name in
        coretemp)
            for l in "$h"/temp*_label; do
                [ -r "$l" ] || continue
                read -r label < "$l"
                case $label in
                    "Package id"*)
                        s=${l%_label}
                        read -r t < "${s}_input" && echo "temp $t" && found=1
                        [ -r "${s}_crit" ] && read -r t < "${s}_crit" && echo "crit $t"
                        ;;
                esac
            done ;;
        k10temp|zenpower)
            read -r t < "$h/temp1_input" && echo "temp $t" && found=1
            [ -r "$h/temp1_crit" ] && read -r t < "$h/temp1_crit" && echo "crit $t" ;;
    esac
done
if [ -z "$found" ]; then
    for z in /sys/class/thermal/thermal_zone*; do
        [ -r "$z/type" ] || continue
        read -r type < "$z/type"
        [ "$type" = x86_pkg_temp ] && read -r t < "$z/temp" && echo "temp $t"
    done
fi
# Intel: degrees below the critical temperature at which throttling really starts
for f in /sys/bus/pci/devices/*/tcc_offset_degree_celsius; do
    [ -r "$f" ] && read -r o < "$f" && echo "offset $o"
done
exit 0
