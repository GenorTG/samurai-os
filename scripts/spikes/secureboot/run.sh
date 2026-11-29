#!/usr/bin/env bash
# Spike (ADR-0010): boot every ESP image under OVMF Secure Boot; one result line each.
# Usage: copy both scripts and /usr/share/OVMF/OVMF_VARS_4M.fd into an empty directory, then
#   docker run --rm -v "$PWD":/w archlinux:latest bash /w/build.sh && bash run.sh
# U10 (boot counting) needs a second boot of the same disk to show the fallback.
cd "$(dirname "$0")" || exit 1
for img in ${*:-*.img}; do
    case="${img%.img}"
    cp vars.fd "run-vars.fd"
    cp "$img" run.img
    timeout 45 qemu-system-x86_64 -machine q35,accel=kvm,smm=on -cpu host -m 1024 \
        -global driver=cfi.pflash01,property=secure,value=on \
        -drive if=pflash,format=raw,unit=0,readonly=on,file=/usr/share/OVMF/OVMF_CODE_4M.secboot.fd \
        -drive if=pflash,format=raw,unit=1,file=run-vars.fd \
        -drive file=run.img,if=virtio,format=raw -nic none -display none -no-reboot \
        -serial "file:$case.log" >"$case.qemu" 2>&1
    rc=$?
    clean=$(sed -e 's/\x1b\[[0-9;?=]*[A-Za-z]/ /g' "$case.log" | tr -d '\000\r')
    printf '== %s rc=%s\n' "$case" "$rc"
    grep -aoE 'SPIKE-(BOOTED|CMDLINE|SB|INJECTED-FILE).*|PANIC.{0,100}|Access Denied|Security Violation|Failed to (load|start|open|execute|prepare).{0,90}|Error (loading|preparing|starting|opening).{0,90}|(Blake|BLAKE|[Hh]ash).{0,60}' <<<"$clean" | sort | uniq -c | head -8
done
rm -f run.img run-vars.fd
