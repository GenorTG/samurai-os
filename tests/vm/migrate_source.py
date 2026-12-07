"""A non-Samurai source system for the migration scenarios (spec 11, docs/MIGRATION.md).

Plain Arch from the official cloud image (btrfs root, GRUB) provisioned by cloud-init into the
state a real desktop machine has: a user with ssh keys and config, sshd host keys, a Tailscale
node state (fake, never logged in), a NetworkManager Wi-Fi connection with a secret, a custom
system unit and a user unit, a fake ComfyUI checkout with a venv and its unit, a Firefox
profile with a history entry, and a SECOND disk (ext4, /mnt/games, by UUID in fstab) holding
a Steam library registered in libraryfolders.vdf.

  disk, data = build(work_dir)   -> (source qcow2, data qcow2); facts written to facts.json

The disks are cached under WORK/migrate-src-* by image checksum + fixture version; delete
them to rebuild. Each scenario boots overlays, never the cached disks.
"""
from __future__ import annotations

import json
import pathlib
import subprocess
import urllib.request

from vm import VM, WORK

IMAGE_URL = "https://geo.mirror.pkgbuild.com/images/latest/Arch-Linux-x86_64-cloudimg.qcow2"
FIXTURE_VERSION = "3"
USER = "g"
HISTORY_URL = "https://samurai-migrate.invalid/history-canary"
STEAM_LIB = "/mnt/games/SteamLibrary"
COMFY = f"/home/{USER}/ComfyUI/ComfyUI"

# runs once, as root, on first boot; ends with a marker the harness waits for
PROVISION = r"""#!/bin/bash
set -ex
exec > >(tee /var/log/migrate-fixture.log /dev/ttyS0) 2>&1
pacman-key --init; pacman-key --populate archlinux
pacman -Syu --noconfirm --needed qemu-guest-agent openssh tailscale networkmanager firefox \
    sqlite age python btrfs-progs
systemctl enable --now qemu-guest-agent sshd
echo migrate-src > /etc/hostname; hostnamectl set-hostname migrate-src || true
userdel -r arch 2>/dev/null || true
useradd -m -u 1000 -s /bin/bash -G wheel USER
echo 'USER:old-password' | chpasswd
# identity
ssh-keygen -A
su USER -c 'mkdir -p ~/.ssh && ssh-keygen -q -t ed25519 -N "" -f ~/.ssh/id_ed25519 \
  && printf "Host pi5\n  HostName 100.1.2.3\n" > ~/.ssh/config && chmod 600 ~/.ssh/config'
install -d -m 700 /var/lib/tailscale
printf '{"_machinekey":"fixture-not-a-real-key","_current-profile":"cHJvZmlsZQ=="}\n' > /var/lib/tailscale/tailscaled.state
chmod 600 /var/lib/tailscale/tailscaled.state
systemctl enable tailscaled
install -d -m 700 /etc/NetworkManager/system-connections
cat > /etc/NetworkManager/system-connections/HomeWifi.nmconnection <<EOF
[connection]
id=HomeWifi
type=wifi
autoconnect=false
[wifi]
ssid=HomeWifi
[wifi-security]
key-mgmt=wpa-psk
psk=fixture-wifi-secret
EOF
chmod 600 /etc/NetworkManager/system-connections/HomeWifi.nmconnection
# a custom system unit, enabled
cat > /etc/systemd/system/fixture-daemon.service <<EOF
[Unit]
Description=migration fixture daemon
[Service]
ExecStart=/usr/bin/sleep infinity
[Install]
WantedBy=multi-user.target
EOF
systemctl enable fixture-daemon.service
# a fake ComfyUI with a venv and a user unit on port 8189
su USER -c 'mkdir -p COMFY/comfy COMFY/custom_nodes/ComfyUI-Manager COMFY/models/checkpoints \
  COMFY/output COMFY/user && touch COMFY/main.py && head -c 1048576 /dev/urandom > COMFY/models/checkpoints/fake.safetensors \
  && python -m venv COMFY/venv'
su USER -c 'mkdir -p ~/.config/systemd/user/default.target.wants && cat > ~/.config/systemd/user/comfyui.service <<EOF
[Service]
WorkingDirectory=COMFY
ExecStart=COMFY/venv/bin/python -c "import http.server,socketserver;socketserver.TCPServer((\"127.0.0.1\",8189),http.server.SimpleHTTPRequestHandler).serve_forever()"
[Install]
WantedBy=default.target
EOF
ln -sf ../comfyui.service ~/.config/systemd/user/default.target.wants/comfyui.service'
loginctl enable-linger USER
# Firefox profile with one history entry
su USER -c 'firefox --headless about:blank >/dev/null 2>&1 & sleep 30; pkill -u USER -x firefox; sleep 5' || true
P=$(ls -d /home/USER/.mozilla/firefox/*.default-release /home/USER/.config/mozilla/firefox/*.default-release 2>/dev/null | head -1)
sqlite3 "$P/places.sqlite" "INSERT INTO moz_places (url, title, rev_host, visit_count, frecency, guid, url_hash) VALUES ('HISTORY', 'canary', 'dilavni.etargim-iarumas.', 1, 100, 'canaryguid01', 0);"
chown USER:USER "$P/places.sqlite"
# the second disk: ext4 with a Steam library
mkfs.ext4 -q -L games /dev/vdb
U=$(blkid -s UUID -o value /dev/vdb)
mkdir -p /mnt/games
echo "UUID=$U /mnt/games ext4 defaults,nofail 0 2" >> /etc/fstab
mount /mnt/games
mkdir -p STEAMLIB/steamapps/common/FakeGame
head -c 4194304 /dev/urandom > STEAMLIB/steamapps/common/FakeGame/game.bin
printf '"AppState"\n{\n\t"appid"\t\t"480"\n\t"name"\t\t"FakeGame"\n\t"SizeOnDisk"\t\t"4194304"\n}\n' > STEAMLIB/steamapps/appmanifest_480.acf
chown -R USER:USER /mnt/games
su USER -c 'mkdir -p ~/.local/share/Steam/steamapps ~/.local/share/Steam/config && echo loginusers > ~/.local/share/Steam/config/loginusers.vdf'
printf '"libraryfolders"\n{\n\t"0"\n\t{\n\t\t"path"\t\t"/home/USER/.local/share/Steam"\n\t}\n\t"1"\n\t{\n\t\t"path"\t\t"STEAMLIB"\n\t}\n}\n' > /home/USER/.local/share/Steam/steamapps/libraryfolders.vdf
chown USER:USER /home/USER/.local/share/Steam/steamapps/libraryfolders.vdf
sync
echo MIGRATE-FIXTURE-DONE > /dev/ttyS0
poweroff
""".replace("USER", USER).replace("COMFY", COMFY).replace("HISTORY", HISTORY_URL).replace("STEAMLIB", STEAM_LIB)


def _seed(dir_: pathlib.Path) -> pathlib.Path:
    d = dir_ / "seed"
    d.mkdir(parents=True, exist_ok=True)
    (d / "meta-data").write_text("instance-id: migrate-src-1\nlocal-hostname: migrate-src\n")
    script = "\n".join("      " + line for line in PROVISION.splitlines())
    (d / "user-data").write_text(
        "#cloud-config\nusers: []\nwrite_files:\n  - path: /root/provision.sh\n    permissions: '0755'\n"
        f"    content: |\n{script}\nruncmd:\n  - [bash, /root/provision.sh]\n")
    iso = dir_ / "seed.iso"
    subprocess.run(["genisoimage", "-quiet", "-output", str(iso), "-volid", "cidata", "-joliet",
                    "-rock", str(d / "user-data"), str(d / "meta-data")], check=True)
    return iso


def facts() -> dict:
    return {"user": USER, "history_url": HISTORY_URL, "steam_lib": STEAM_LIB, "comfy": COMFY,
            "comfy_port": 8189, "unit": "fixture-daemon.service", "wifi": "HomeWifi",
            "hostname": "migrate-src", "data_mount": "/mnt/games"}


def build(base: pathlib.Path = WORK) -> tuple[pathlib.Path, pathlib.Path]:
    base.mkdir(parents=True, exist_ok=True)
    image = base / "Arch-Linux-x86_64-cloudimg.qcow2"
    if not image.exists():
        urllib.request.urlretrieve(IMAGE_URL, image)
    disk = base / f"migrate-src-v{FIXTURE_VERSION}.qcow2"
    data = base / f"migrate-data-v{FIXTURE_VERSION}.qcow2"
    if disk.exists() and data.exists():
        return disk, data
    subprocess.run(["qemu-img", "create", "-f", "qcow2", "-b", str(image.resolve()), "-F", "qcow2",
                    str(disk), "30G"], check=True)
    subprocess.run(["qemu-img", "create", "-f", "qcow2", str(data), "8G"], check=True)
    vm = VM("migrate-src-build", iso=str(_seed(base)), disk=str(disk), ram="4096", smp="4")
    vm.extra_args += ["-drive", f"file={data},if=virtio,format=qcow2"]
    vm.start()
    try:
        vm.serial_connect()
        vm.wait_for("MIGRATE-FIXTURE-DONE", timeout=1800)
        try:   # the script synced before the marker; a hung cloud-init shutdown is cut short
            vm.proc.wait(timeout=120)
        except subprocess.TimeoutExpired:
            vm.stop()
    except BaseException:
        vm.stop()
        disk.unlink(missing_ok=True)
        data.unlink(missing_ok=True)
        raise
    (base / "migrate-facts.json").write_text(json.dumps(facts(), indent=1))
    return disk, data


if __name__ == "__main__":
    print(build())
