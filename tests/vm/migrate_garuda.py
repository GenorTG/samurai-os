"""A Garuda-shaped source machine for the same-disk migration chain (docs/MIGRATION.md).

Built from the Arch cloud image as a BUILDER VM that pacstraps onto a second, blank disk:

  vdb (24 GiB, GPT): p1 ESP 300 MiB (too small for Samurai: kernels live on its ESP)
                     p2 btrfs: @ @home @root @srv @cache @log @tmp   (Garuda's layout)
                     p3 swap 3 GiB (becomes the new 2 GiB ESP)
  GRUB in the fallback path (EFI/BOOT/BOOTX64.EFI), mkinitcpio, a user `g` (uid 1000),
  sshd host keys, a fake Tailscale state, a NetworkManager Wi-Fi secret, OpenSnitch with a
  rule, a custom unit, a fake OpenClaw node (user unit + ~/.openclaw, to be EXCLUDED),
  a Firefox profile with a history canary, Plasma + SDDM (Samurai Migrate's GUI runs here),
  state that only lives in the old root and no package owns ("nothing left behind"):
  /opt/fixture-app, /usr/local/bin/fixture-tool, /etc/fixture-new.conf, a service with its
  data in /var/lib/fixture-svc, a logged-in app profile in ~/.config/fixture-messenger,
  and SAMPLE DATA in /home with a sha256 manifest
  (/home/g/sample.sha256) that must be byte-identical after the migration.

  disk = build()   -> cached qcow2 of vdb, the machine's only disk
"""
from __future__ import annotations

import pathlib
import subprocess

import migrate_source
from vm import VM, WORK

VERSION = "4"
USER = "g"
SAMPLE = f"/home/{USER}/sample"

# fan-dragon's shape on top of the same machine: no swap partition (a swap file in a nested
# subvolume), a second data disk in fstab, ufw, and a container store that must not be copied
FD_OUTSIDE = r"""
mkfs.btrfs -f -L AI /dev/vdc
mkdir -p /mnt/mnt/sata-ssd
mount /dev/vdc /mnt/mnt/sata-ssd
head -c 33554432 /dev/urandom > /mnt/mnt/sata-ssd/model.bin
(cd /mnt/mnt/sata-ssd && sha256sum model.bin > model.sha256)
echo "UUID=$(blkid -s UUID -o value /dev/vdc) /mnt/sata-ssd btrfs nofail 0 0" >> /mnt/etc/fstab
btrfs subvolume create /mnt/swap
btrfs filesystem mkswapfile --size 1g /mnt/swap/swapfile
echo '/swap/swapfile none swap defaults,pri=10 0 0' >> /mnt/etc/fstab
"""

FD_INSIDE = r"""
pacman -S --noconfirm --needed ufw attr
printf '\n### tuple ### allow tcp 2222 0.0.0.0/0 any 0.0.0.0/0 in\n-A ufw-user-input -p tcp --dport 2222 -j ACCEPT\n' > /tmp/rule
sed -i '/^### RULES ###/r /tmp/rule' /etc/ufw/user.rules
sed -i 's/^ENABLED=.*/ENABLED=yes/' /etc/ufw/ufw.conf
systemctl enable ufw docker
S=/var/lib/containerd/fixture
mkdir -p $S /var/lib/docker/volumes/v1/_data
head -c 67108864 /dev/urandom > $S/layer.bin
ln $S/layer.bin $S/layer.link
mknod $S/whiteout c 0 0
mkdir $S/opaque; setfattr -n trusted.overlay.opaque -v y $S/opaque
echo volume-data > /var/lib/docker/volumes/v1/_data/db
"""

PROVISION = r"""#!/bin/bash
set -ex
exec > >(tee /var/log/garuda-fixture.log /dev/ttyS0) 2>&1
pacman-key --init; pacman-key --populate archlinux
pacman -Sy --noconfirm --needed arch-install-scripts btrfs-progs dosfstools gptfdisk
D=/dev/vdb
sgdisk -Z $D
sgdisk -n1:0:+300M -t1:ef00 -n2:0:-3G -t2:8300 -n3:0:0 -t3:8200 $D
partx -u $D || true; udevadm settle; sleep 2
mkfs.fat -F32 ${D}1; mkfs.btrfs -f -L garuda ${D}2; mkswap ${D}3
mount ${D}2 /mnt
for s in @ @home @root @srv @cache @log @tmp; do btrfs subvolume create /mnt/$s; done
umount /mnt
O=compress=zstd,noatime
mount -o subvol=@,$O ${D}2 /mnt
mkdir -p /mnt/{home,root,srv,var/cache,var/log,var/tmp,boot/efi}
mount -o subvol=@home,$O ${D}2 /mnt/home; mount -o subvol=@root,$O ${D}2 /mnt/root
mount -o subvol=@srv,$O ${D}2 /mnt/srv; mount -o subvol=@cache,$O ${D}2 /mnt/var/cache
mount -o subvol=@log,$O ${D}2 /mnt/var/log; mount -o subvol=@tmp,$O ${D}2 /mnt/var/tmp
mount ${D}1 /mnt/boot/efi
pacstrap -K /mnt base linux mkinitcpio btrfs-progs grub efibootmgr openssh tailscale \
    networkmanager opensnitch firefox sqlite python qemu-guest-agent sudo nftables mtools dosfstools \
    plasma-desktop sddm konsole kirigami qqc2-desktop-style polkit-kde-agent breeze-icons \
    kscreen noto-fonts docker
# genfstab also lists the builder's own active swaps (/proc/swaps: the cloud image's
# /swap/swapfile), which the old system then fails to activate: keep only /mnt's mounts
genfstab -U /mnt | sed 's/subvolid=[0-9]*,//' | awk '$3 != "swap"' > /mnt/etc/fstab
echo "UUID=$(blkid -s UUID -o value ${D}3) none swap defaults 0 0" >> /mnt/etc/fstab
cp /root/inside.sh /mnt/root/inside.sh
arch-chroot /mnt bash /root/inside.sh
rm /mnt/root/inside.sh
# daemons the chroot started (gpg-agent/keyboxd from the keyring, ...) keep /mnt busy
for p in /proc/[0-9]*; do
    [ "$(readlink $p/root 2>/dev/null)" = /mnt ] || continue
    echo "chroot process: ${p#/proc/} $(tr '\0' ' ' < $p/cmdline)"; kill -9 ${p#/proc/} || true
done
sleep 2
sync
if ! umount -R /mnt; then
    # still busy without a chroot process (seen 2026-12-07): show who, then detach lazily;
    # everything is synced and poweroff drops the last reference
    ls -l /proc/[0-9]*/cwd /proc/[0-9]*/root /proc/[0-9]*/fd/* 2>/dev/null | grep ' /mnt' | head -20 || true
    findmnt -R /mnt || true
    umount -R -l /mnt
fi
echo GARUDA-FIXTURE-DONE > /dev/ttyS0
poweroff
"""

INSIDE = r"""#!/bin/bash
set -ex
echo garuda-src > /etc/hostname
ln -sf /usr/share/zoneinfo/Europe/Warsaw /etc/localtime
echo 'en_US.UTF-8 UTF-8' > /etc/locale.gen; locale-gen; echo LANG=en_US.UTF-8 > /etc/locale.conf
echo KEYMAP=us > /etc/vconsole.conf
cat > /etc/os-release <<EOF
NAME="Garuda Linux"
PRETTY_NAME="Garuda Linux (fixture)"
ID=garuda
ID_LIKE=arch
EOF
sed -i 's/^HOOKS=.*/HOOKS=(base udev autodetect microcode modconf kms keyboard keymap block filesystems fsck)/' /etc/mkinitcpio.conf
mkinitcpio -P
sed -i 's/^GRUB_CMDLINE_LINUX_DEFAULT=.*/GRUB_CMDLINE_LINUX_DEFAULT="loglevel=3 console=tty0 console=ttyS0"/' /etc/default/grub
grub-install --target=x86_64-efi --efi-directory=/boot/efi --removable
grub-mkconfig -o /boot/grub/grub.cfg
systemctl enable sshd NetworkManager tailscaled opensnitchd qemu-guest-agent sddm
useradd -m -u 1000 -s /bin/bash -G wheel,docker USER
echo 'USER:old-password' | chpasswd
echo 'root:root' | chpasswd
ssh-keygen -A
install -d -m 700 /var/lib/tailscale
printf '{"_machinekey":"fixture-not-a-real-key"}\n' > /var/lib/tailscale/tailscaled.state
chmod 600 /var/lib/tailscale/tailscaled.state
install -d -m 700 /etc/NetworkManager/system-connections
printf '[connection]\nid=HomeWifi\ntype=wifi\nautoconnect=false\n[wifi]\nssid=HomeWifi\n[wifi-security]\nkey-mgmt=wpa-psk\npsk=fixture-wifi-secret\n' \
    > /etc/NetworkManager/system-connections/HomeWifi.nmconnection
chmod 600 /etc/NetworkManager/system-connections/HomeWifi.nmconnection
mkdir -p /etc/opensnitchd/rules
printf '{"name":"fixture-allow-curl","enabled":true,"action":"allow","duration":"always","operator":{"type":"simple","operand":"process.path","data":"/usr/bin/curl"}}\n' \
    > /etc/opensnitchd/rules/fixture-allow-curl.json
printf '[Service]\nExecStart=/usr/bin/sleep infinity\n[Install]\nWantedBy=multi-user.target\n' > /etc/systemd/system/fixture-daemon.service
systemctl enable fixture-daemon.service
# a fake OpenClaw node: the migration must move it aside, not take it over
su USER -c 'mkdir -p ~/.openclaw/client ~/.config/systemd/user/default.target.wants && echo identity > ~/.openclaw/client/credentials.sqlite \
  && printf "[Service]\nExecStart=/usr/bin/sleep infinity\n[Install]\nWantedBy=default.target\n" > ~/.config/systemd/user/openclaw-node.service \
  && ln -s ../openclaw-node.service ~/.config/systemd/user/default.target.wants/openclaw-node.service'
# state no package owns, only in the old root: the migration must carry it (leftover.*)
install -d /opt/fixture-app/bin
printf '#!/bin/sh\necho fixture-app-ok\n' > /opt/fixture-app/bin/fixture-app; chmod 755 /opt/fixture-app/bin/fixture-app
head -c 67108864 /dev/urandom > /opt/fixture-app/blob.bin   # bulk data: must be shared, not copied
printf '#!/bin/sh\necho fixture-tool-ok\n' > /usr/local/bin/fixture-tool; chmod 755 /usr/local/bin/fixture-tool
printf 'answer=42\n' > /etc/fixture-new.conf
install -d -m 750 /var/lib/fixture-svc; echo fixture-svc-state > /var/lib/fixture-svc/state.db
printf '[Service]\nExecStart=/bin/sh -c "grep -q fixture-svc-state /var/lib/fixture-svc/state.db && exec sleep infinity"\n[Install]\nWantedBy=multi-user.target\n' \
    > /etc/systemd/system/fixture-svc.service
systemctl enable fixture-svc.service
# a messaging app that is logged in: its session token must still be there afterwards
su USER -c 'mkdir -p ~/.config/fixture-messenger && echo "{\"token\": \"fixture-session-token\"}" > ~/.config/fixture-messenger/session.json'
# sample data: what "lose nothing" is measured on
su USER -c 'mkdir -p SAMPLE/games SAMPLE/models && for i in 1 2 3; do head -c 8388608 /dev/urandom > SAMPLE/games/g$i.bin; done \
  && head -c 33554432 /dev/urandom > SAMPLE/models/model.safetensors && echo hello > SAMPLE/note.txt \
  && cd SAMPLE && find . -type f -print0 | sort -z | xargs -0 sha256sum > /home/USER/sample.sha256'
# Firefox history canary
# The profile is written, not made by running Firefox: a headless Firefox in this chroot leaves
# processes that cannot be killed and keep places.sqlite locked (three builds, 2026-12-07).
# What the migration sees is the same: profiles.ini + a profile with Firefox's moz_places table.
su USER -c 'mkdir -p ~/.config/mozilla/firefox/fixture1.default-release && printf "[Profile0]\nName=default-release\nIsRelative=1\nPath=fixture1.default-release\nDefault=1\n\n[General]\nStartWithLastProfile=1\nVersion=2\n" > ~/.config/mozilla/firefox/profiles.ini'
P=/home/USER/.config/mozilla/firefox/fixture1.default-release
sqlite3 "$P/places.sqlite" "CREATE TABLE moz_places (id INTEGER PRIMARY KEY, url LONGVARCHAR, title LONGVARCHAR, rev_host LONGVARCHAR, visit_count INTEGER DEFAULT 0, hidden INTEGER DEFAULT 0 NOT NULL, typed INTEGER DEFAULT 0 NOT NULL, frecency INTEGER DEFAULT -1 NOT NULL, last_visit_date INTEGER, guid TEXT, foreign_count INTEGER DEFAULT 0 NOT NULL, url_hash INTEGER DEFAULT 0 NOT NULL, description TEXT, preview_image_url TEXT, site_name TEXT, origin_id INTEGER, recalc_frecency INTEGER NOT NULL DEFAULT 0, alt_frecency INTEGER, recalc_alt_frecency INTEGER NOT NULL DEFAULT 0);"
sqlite3 "$P/places.sqlite" "INSERT INTO moz_places (url, title, rev_host, visit_count, frecency, guid, url_hash) VALUES ('https://samurai-migrate.invalid/history-canary','canary','dilavni.',1,100,'canaryguid01',0);"
chown USER:USER "$P/places.sqlite"
"""


def data_disk(base: pathlib.Path = WORK) -> pathlib.Path:
    """The fan-dragon variant's second drive (made by ``build(fandragon=True)``)."""
    return base / f"migrate-garuda-fd-data-v{VERSION}.qcow2"


def build(base: pathlib.Path = WORK, fandragon: bool = False) -> pathlib.Path:
    disk = base / f"migrate-garuda-{'fd-' if fandragon else ''}v{VERSION}.qcow2"
    if disk.exists():
        return disk
    image = base / "Arch-Linux-x86_64-cloudimg.qcow2"
    if not image.exists():
        migrate_source.urllib.request.urlretrieve(migrate_source.IMAGE_URL, image)
    builder = base / "migrate-garuda-builder.qcow2"
    subprocess.run(["qemu-img", "create", "-f", "qcow2", "-b", str(image.resolve()), "-F", "qcow2",
                    str(builder), "20G"], check=True)
    # built under another name and renamed only after GARUDA-FIXTURE-DONE: a killed build (SIGKILL
    # skips the cleanup below) once left a half-installed disk that every later run reused
    final, disk = disk, base / f"migrate-garuda-v{VERSION}.qcow2.part"
    disk.unlink(missing_ok=True)
    # 48G: the shrink wants 14 GiB of btrfs minimum-free beyond the old system
    subprocess.run(["qemu-img", "create", "-f", "qcow2", str(disk), "48G" if fandragon else "24G"], check=True)
    seed = base / "garuda-seed"
    seed.mkdir(exist_ok=True)
    inside = INSIDE.replace("USER", USER).replace("SAMPLE", SAMPLE)
    provision = PROVISION
    if fandragon:
        subprocess.run(["qemu-img", "create", "-f", "qcow2", str(data_disk(base)), "4G"], check=True)
        inside = inside + FD_INSIDE
        provision = (provision.replace("-n2:0:-3G", "-n2:0:0").replace(" -n3:0:0 -t3:8200", "")
                     .replace("; mkswap ${D}3", "")
                     .replace('echo "UUID=$(blkid -s UUID -o value ${D}3) none swap defaults 0 0" >> /mnt/etc/fstab', FD_OUTSIDE))
    ind = lambda t: "\n".join("      " + l for l in t.splitlines())  # noqa: E731
    (seed / "meta-data").write_text("instance-id: garuda-builder-1\nlocal-hostname: builder\n")
    (seed / "user-data").write_text(
        "#cloud-config\nusers: []\nwrite_files:\n"
        f"  - path: /root/provision.sh\n    permissions: '0755'\n    content: |\n{ind(provision)}\n"
        f"  - path: /root/inside.sh\n    permissions: '0755'\n    content: |\n{ind(inside)}\n"
        "runcmd:\n  - [bash, /root/provision.sh]\n")
    iso = base / "garuda-seed.iso"
    subprocess.run(["genisoimage", "-quiet", "-output", str(iso), "-volid", "cidata", "-joliet", "-rock",
                    str(seed / "user-data"), str(seed / "meta-data")], check=True)
    vm = VM("migrate-garuda-build", iso=str(iso), disk=str(builder), ram="6144", smp="4")
    vm.extra_args += ["-drive", f"file={disk},if=virtio,format=qcow2"]
    if fandragon:
        vm.extra_args += ["-drive", f"file={data_disk(base)},if=virtio,format=qcow2"]
    vm.start()
    try:
        vm.serial_connect()
        vm.wait_for("GARUDA-FIXTURE-DONE", timeout=2700)
        try:
            vm.proc.wait(timeout=120)
        except subprocess.TimeoutExpired:
            vm.stop()
    except BaseException:
        vm.stop()
        disk.unlink(missing_ok=True)
        raise
    finally:
        builder.unlink(missing_ok=True)
    disk.rename(final)
    return final


if __name__ == "__main__":
    print(build())
