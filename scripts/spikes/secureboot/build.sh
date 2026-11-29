#!/usr/bin/env bash
# Spike: build Secure Boot test ESP images. Runs inside an archlinux container,
# /w = spike work dir (this script, OVMF_VARS template, outputs).
set -euo pipefail
pacman -Syu --noconfirm --needed limine systemd-ukify sbsigntools virt-firmware linux \
    mtools dosfstools cpio openssl >/w/pacman.log 2>&1 || { tail -20 /w/pacman.log; exit 1; }
pacman -Q limine systemd systemd-ukify sbsigntools virt-firmware linux | tee /w/versions.txt
cd /tmp && rm -rf sp && mkdir sp && cd sp
KVER=$(ls /usr/lib/modules | head -1); cp /usr/lib/modules/$KVER/vmlinuz vmlinuz
GUID=11111111-2222-3333-4444-555555555555
for k in PK KEK db; do
    openssl req -new -x509 -newkey rsa:2048 -sha256 -days 30 -nodes -subj "/CN=spike $k/" \
        -keyout $k.key -out $k.crt 2>/dev/null
done
virt-fw-vars --input /w/OVMF_VARS_4M.fd --output /w/vars.fd --set-pk $GUID PK.crt \
    --add-kek $GUID KEK.crt --add-db $GUID db.crt --secure-boot >/w/virtfw.log 2>&1

pacman -S --noconfirm --needed gcc >>/w/pacman.log 2>&1
cat >init.c <<'EOC'
#include <stdio.h>
#include <string.h>
#include <unistd.h>
#include <sys/mount.h>
#include <sys/reboot.h>
#include <sys/stat.h>
static void cat(const char *tag, const char *path, int skip) {
    unsigned char b[512] = {0}; FILE *f = fopen(path, "r"); size_t n = f ? fread(b, 1, 511, f) : 0;
    if (!f) { printf("%s unreadable\n", tag); return; }
    if (skip) printf("%s %d\n", tag, n > 4 ? b[4] : -1); else { b[strcspn((char *)b, "\n")] = 0; printf("%s %s\n", tag, b); }
    fclose(f);
}
int main(void) {
    mkdir("/proc", 0755); mkdir("/sys", 0755);
    mount("proc", "/proc", "proc", 0, 0); mount("sys", "/sys", "sysfs", 0, 0);
    mount("efivarfs", "/sys/firmware/efi/efivars", "efivarfs", MS_RDONLY, 0);
    printf("\nSPIKE-BOOTED initrd=" TAG "\n"); cat("SPIKE-CMDLINE", "/proc/cmdline", 0);
    cat("SPIKE-SB", "/sys/firmware/efi/efivars/SecureBoot-8be4df61-93ca-11d2-aa0d-00e098032b8c", 1);
    printf("SPIKE-INJECTED-FILE %s\n", access("/injected", F_OK) == 0 ? "PRESENT" : "absent");
    fflush(stdout); sleep(1); reboot(RB_POWER_OFF); return 0;
}
EOC
mkramfs() { # <tag> <out>
    rm -rf r && mkdir -p r
    gcc -static -O1 -DTAG="\"$1\"" -o r/init init.c
    (cd r && find . | cpio -o -H newc --quiet | gzip -1) >"$2"
}
mkramfs good good.img
mkramfs updated updated.img
mkramfs EVIL evil.img
CMD="console=ttyS0,115200 panic=5 spike.good"
mkuki() { # <initrd> <out> <cmdline>
    ukify build --linux=vmlinuz --initrd="$1" --cmdline="$3" --uname="$KVER" --output="$2" >/dev/null
}
sign() { sbsign --key db.key --cert db.crt --output "$2" "$1" >/dev/null 2>&1; }
mkuki good.img uki-unsigned.efi "$CMD"; sign uki-unsigned.efi uki.efi
mkuki updated.img uki2-u.efi "$CMD"; sign uki2-u.efi uki2.efi
mkuki evil.img uki-evil-u.efi "$CMD"
cp uki.efi uki-tampered.efi; printf '\xde\xad' | dd of=uki-tampered.efi bs=1 seek=$(( $(stat -c%s uki.efi) / 2 )) conv=notrunc status=none
head -c $(( $(stat -c%s uki2.efi) / 2 )) uki2.efi >uki-trunc.efi
sign /usr/lib/systemd/boot/efi/systemd-bootx64.efi sdboot.efi

b2() { b2sum "$1" | cut -d' ' -f1; }
lconf() { # <initrd-hashed> : limine.conf with hashes of the given files
    printf 'timeout: 0\nserial: yes\n\n/Spike\n    protocol: linux\n    path: boot():/vmlinuz#%s\n    cmdline: %s\n    module_path: boot():/initrd.img#%s\n' \
        "$(b2 vmlinuz)" "$CMD" "$(b2 "$1")"
}
limine_bin() { # <conf> <out> <enroll yes|no> <sign yes|no>
    cp /usr/share/limine/BOOTX64.EFI l.efi
    [ "$3" = no ] || limine enroll-config l.efi "$(b2 "$1")" >/dev/null 2>&1
    if [ "$4" = yes ]; then sign l.efi "$2"; else cp l.efi "$2"; fi
}
img() { rm -f "/w/$1.img"; mkfs.vfat -C -F 32 "/w/$1.img" 400000 >/dev/null; mmd -i "/w/$1.img" ::EFI ::EFI/BOOT ::EFI/Linux ::loader ::loader/entries; }
put() { mcopy -o -i "/w/$1.img" "$2" "::$3"; }

# --- Limine: enrolled config + hashes -------------------------------------
lconf good.img >l.conf
limine_bin l.conf l-good.efi yes yes
lcase() { img "$1"; put "$1" "$2" EFI/BOOT/BOOTX64.EFI; put "$1" "$3" EFI/BOOT/limine.conf; put "$1" "$4" vmlinuz; put "$1" "$5" initrd.img; }
cp vmlinuz vmlinuz.bad; printf '\x01' >>vmlinuz.bad
cp good.img good.bad; printf '\x00' >>good.bad
sed 's/spike.good/spike.EVILCMD/' l.conf >l-edit.conf
lcase L1-ok l-good.efi l.conf vmlinuz good.img
lcase L2-kernel-tampered l-good.efi l.conf vmlinuz.bad good.img
lcase L3-initrd-tampered l-good.efi l.conf vmlinuz good.bad
lcase L4-config-edited l-good.efi l-edit.conf vmlinuz good.img
limine_bin l.conf l-unsigned.efi yes no
lcase L5-limine-unsigned l-unsigned.efi l.conf vmlinuz good.img
limine_bin l.conf l-noenroll.efi no yes
printf 'timeout: 0\nserial: yes\n\n/Spike\n    protocol: linux\n    path: boot():/vmlinuz\n    cmdline: %s\n    module_path: boot():/initrd.img\n' "$CMD" >l-nohash.conf
lcase L6-signed-not-enrolled-evil l-noenroll.efi l-nohash.conf vmlinuz evil.img
lcase L7-mkinitcpio-without-rehash l-good.efi l.conf vmlinuz updated.img
lconf updated.img >l-new.conf
lcase L8-powercut-conf-new-binary-old l-good.efi l-new.conf vmlinuz updated.img

# --- Limine (enrolled) chainloading a signed UKI ---------------------------
printf 'timeout: 0\nserial: yes\n\n/UKI\n    protocol: efi\n    path: boot():/EFI/Linux/a.efi\n    cmdline: spike.EXTERNAL console=ttyS0\n' >c.conf
limine_bin c.conf l-chain.efi yes yes
ccase() { img "$1"; put "$1" l-chain.efi EFI/BOOT/BOOTX64.EFI; put "$1" c.conf EFI/BOOT/limine.conf; put "$1" "$2" EFI/Linux/a.efi; }
ccase C1-chain-ok uki.efi
ccase C2-chain-tampered uki-tampered.efi
ccase C3-chain-unsigned-evil uki-evil-u.efi
ccase C4-chain-updated-uki-same-config uki2.efi

# --- systemd-boot + signed UKIs --------------------------------------------
printf 'timeout 1\n' >loader.conf
ucase() { img "$1"; put "$1" sdboot.efi EFI/BOOT/BOOTX64.EFI; put "$1" loader.conf loader/loader.conf; }
ucase U1-ok; put U1-ok uki.efi EFI/Linux/a.efi
ucase U2-uki-tampered; put U2-uki-tampered uki-tampered.efi EFI/Linux/a.efi
ucase U3-uki-unsigned-evil; put U3-uki-unsigned-evil uki-evil-u.efi EFI/Linux/a.efi
printf 'title Evil\nlinux /vmlinuz\ninitrd /evil.img\noptions console=ttyS0 spike.EVILCMD\n' >evil.conf
ucase U4-type1-bare-kernel; put U4-type1-bare-kernel evil.conf loader/entries/evil.conf; put U4-type1-bare-kernel vmlinuz vmlinuz; put U4-type1-bare-kernel evil.img evil.img
printf 'title Evil2\nlinux /EFI/other/a.efi\ninitrd /evil.img\noptions console=ttyS0 spike.EVILCMD\n' >evil2.conf
ucase U5-type1-signed-uki-evil-initrd; mmd -i /w/U5-type1-signed-uki-evil-initrd.img ::EFI/other
put U5-type1-signed-uki-evil-initrd uki.efi EFI/other/a.efi; put U5-type1-signed-uki-evil-initrd evil2.conf loader/entries/evil.conf; put U5-type1-signed-uki-evil-initrd evil.img evil.img
printf 'title Evil3\nlinux /EFI/other/a.efi\noptions console=ttyS0 spike.EVILCMD\n' >evil3.conf
ucase U6-type1-signed-uki-evil-options; mmd -i /w/U6-type1-signed-uki-evil-options.img ::EFI/other
put U6-type1-signed-uki-evil-options uki.efi EFI/other/a.efi; put U6-type1-signed-uki-evil-options evil3.conf loader/entries/evil.conf
ucase U7-mkinitcpio-without-hook; put U7-mkinitcpio-without-hook uki.efi EFI/Linux/a.efi; put U7-mkinitcpio-without-hook updated.img initrd.img
# power cut while the new UKI was being written under a temporary name
ucase U8-powercut-tmp-left; put U8-powercut-tmp-left uki.efi EFI/Linux/a.efi; put U8-powercut-tmp-left uki-trunc.efi EFI/Linux/a.efi.tmp
# default is a broken new UKI, the previous one is beside it
printf 'timeout 3\ndefault z-new*\n' >loader-def.conf
ucase U9-broken-default-previous-present; put U9-broken-default-previous-present loader-def.conf loader/loader.conf
put U9-broken-default-previous-present uki.efi EFI/Linux/a-previous.efi; put U9-broken-default-previous-present uki-trunc.efi EFI/Linux/z-new.efi
# the same with a systemd boot counter on the broken one
ucase U10-broken-default-boot-counter; put U10-broken-default-boot-counter uki.efi EFI/Linux/a-previous.efi; put U10-broken-default-boot-counter uki-trunc.efi EFI/Linux/z-new+1.efi
# the trap: a signed bare kernel (what sbctl's mkinitcpio post hook produces) takes any initrd
sign vmlinuz vmlinuz.signed
ucase U11-signed-bare-kernel-evil-initrd; put U11-signed-bare-kernel-evil-initrd evil.conf loader/entries/evil.conf
put U11-signed-bare-kernel-evil-initrd vmlinuz.signed vmlinuz; put U11-signed-bare-kernel-evil-initrd evil.img evil.img
# U5 only offered a file the image also has (/init), which the embedded copy overwrites. A new file
# shows whether the loader's initramfs is merged in: systemd-stub does that with Secure Boot on.
mkdir -p extra && echo owned >extra/injected && (cd extra && find . | cpio -o -H newc --quiet) >extra.img
printf 'title Extra\nlinux /EFI/other/a.efi\ninitrd /extra.img\n' >extra.conf
ucase U12-type1-signed-uki-added-file; mmd -i /w/U12-type1-signed-uki-added-file.img ::EFI/other
put U12-type1-signed-uki-added-file uki.efi EFI/other/a.efi; put U12-type1-signed-uki-added-file extra.conf loader/entries/extra.conf; put U12-type1-signed-uki-added-file extra.img extra.img
# the chosen chain: the firmware starts the signed image from the default path, no boot manager
img D1-direct-uki; put D1-direct-uki uki.efi EFI/BOOT/BOOTX64.EFI; put D1-direct-uki extra.img extra.img; put D1-direct-uki extra.conf loader/entries/extra.conf
img D2-direct-tampered; put D2-direct-tampered uki-tampered.efi EFI/BOOT/BOOTX64.EFI
ls /w/*.img | wc -l
