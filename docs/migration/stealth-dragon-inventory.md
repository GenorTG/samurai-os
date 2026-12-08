# stealth-dragon — migration inventory (2026-12-07)

Source: `samurai migrate scan` (branch `migrate`, this repo), run on stealth-dragon as `genortg`
without sudo, in a scratch dir that was deleted afterwards. Read-only. Secrets appear only as path,
size or public fingerprint. ComfyUI's `user/ input/ output/ temp/` were never opened.
Raw JSON: not committed (it lists Wi-Fi names and key comments); regenerate it with the tool.

## System

| | |
|---|---|
| Distro | Garuda Linux (`ID=garuda`, Arch-based) — in-place adoption: **possible** |
| Kernel | 7.3.1-1-garuda (linux-cachyos is also installed) |
| Boot | GRUB (+ grub-btrfs, snapper), UEFI, ESP `/boot/efi` (300 MiB vfat) |
| Encryption | none |
| Desktop | KDE Plasma (Garuda dr460nized), `plasmalogin` display manager |
| User | `genortg` uid 1000, fish shell; locale en_GB + pl_PL formats, Europe/Warsaw |

## Disks

| Device | FS | Size | Used | Contents | Role |
|---|---|---|---|---|---|
| nvme1n1p1 | vfat | 300 MiB | <1 MiB | ESP `/boot/efi` | system |
| nvme1n1p2 | btrfs | 1.8 TiB | 1.2 TiB | subvolumes `@` `/`, `@home`, `@root`, `@srv`, `@cache`, `@log`, `@tmp` | system + **all user data** |
| nvme1n1p3 | swap | 68.8 GiB | | swap | system |
| zram0 | swap | 62.6 GiB | | zram | system |
| nvme0n1p1 | ext4 | 231.9 GiB | ? (not mounted) | **unknown, not in fstab** | ? |
| nvme0n1p5 | swap | 976 MiB | | old swap (MBR disk, p2 = extended) | ? |

Two stale mounts: `/run/media/genortg/qweqwe` and `qweqwe1` are btrfs with `<missing disk>`
(a removed drive still mounted). Everything big lives in `@home` on the root btrfs, so a
reinstall that keeps `@home` (a new root subvolume beside `@`) copies nothing.

## Bulk data (stays in place)

- **Steam**: `~/.local/share/Steam`, 25 games, 255.6 GiB (in `@home`). Two more library entries
  point at drives that are not attached: `/run/media/genortg/2afdab7e-…/SteamLibrary` and
  `/run/media/genortg/another/steamgames` (0 games visible).
- **ComfyUI**: `~/ComfyUI/ComfyUI`, models 307 GiB (diffusion_models 101 GiB, text_encoders 61 GiB,
  loras 33 GiB, unet 14 GiB, checkpoints 21 GiB, vae 16 GiB, …), 18 custom_nodes (ComfyUI-Manager,
  KJNodes, rgthree, RES4LYF, gguf, comfyui-multigpu, …). Units: user `comfyui.service` (enabled),
  system `comfyui.service.d` override.
- **Docker**: `/var/lib/docker` lives in `@` (the root subvolume!): 20 containers (qdrant +
  text-embeddings running; postgis, minio, mariadb, openclaw sandboxes exited). Size needs sudo.
- **libvirt**: VM `win11tiny`; its disk is under `/var/lib/libvirt` (also in `@`).

## Packages (432 explicit)

keep 307 (Arch/CachyOS) · chaotic 60 (need Chaotic-AUR) · AUR 30 · Garuda-only 19 · drop 14
(Garuda branding) · replace 2. After the rescan with the shadowing fix, Garuda's `dracut` maps
to Arch's, `linux-garuda` → `linux-cachyos`, `grub-garuda` → `limine`, the `*-support` / `*-meta`
metas are dropped after their dependencies are marked explicit.

- AUR: appimagelauncher aseprite caprine cursor-nightly-bin dislocker-git doubletake
  **gpu-unlock-dkms gpu-unlock-firmware** highs-bin llama-cpp-cuda-git mateengine
  mcontrolcenter-cli-git mkchromecast-git msi-ec-dkms-git muon-ssh nextcloud-talk-desktop-bin
  ookla-speedtest-bin pam-python-git pamtester python-conda python311 python312 python313
  sunshine-beta-bin unarc-git whatsie wine-tkg-staging-ntsync-bin wl_shimeji-git (+2 -debug)
- Still unmapped (Garuda repo only): beautyline, plasma-applet-window-buttons (to be checked
  against chaotic on the target).
- Flatpak (system): Android Studio, Moonlight, monitorets, GNOME Network Displays, kwalletmanager5.

## Services

- Enabled system units (59), notably: sshd, tailscaled, docker, libvirtd, opensnitchd,
  nvidia-persistenced, lactd, fancontrol, tuned, ananicy-cpp, bpftune, preload, smb/nmb, cups,
  avahi, ModemManager, systemd-resolved, snapper/btrfs maintenance timers, hblock.timer.
- Custom system units: `chatterbox.service`, `oobabooga.service`, `sunshine.service`,
  `nvidia-persistence.service`; overrides for btrfs-* timers, comfyui, cpupower, tailscaled.
- User units (`~/.config/systemd/user`): comfyui, finetune-studio, hyprwhspr, openclaw-node,
  sunshine (+override), tailscale-systray, wakeword, kwin-memlog (+timer),
  refresh-rate-on-power; also enabled: syncthing, ydotool, psd, gamemoded, ssh-agent.socket.
- Listening: sshd 22, Samba 139/445, Sunshine 47984-48010, Syncthing 8384/22000, qdrant
  6333/6334, 8088, 8169 (also on the tailnet IP), KDE Connect 1716, Steam 27036, Spotify 57621.
- Firewall: opensnitchd (application firewall); ufw has modified rules but is not enabled.

## Identity

- Tailscale: node `stealth-dragon` / `stealth-dragon.tail793f98.ts.net`, 100.80.161.74. State
  encryption (`--encrypt-state`, TPM) unknown without sudo; there is a `tailscaled.service.d`
  override to inspect.
- sshd host keys (fingerprints that must stay identical):
  ED25519 `SHA256:5lXKnJmwbKFvQthMaWnNNMxBRuU8dGGnk9JuMpiEstA`,
  ECDSA `SHA256:AxckKdZKiE4pCOM0lGffPV68F3rXaal/VKlf0XWyYiI`,
  RSA `SHA256:6YRa3cI5EW/lB0hj8LNOhfQGlTYJJjZZqMWGmP22lQA`,
  MLDSA44-ED25519 `SHA256:cOQqO/gUOPbyeZaV3pBSS01ZMd5O2TFlz9Tz96+aZIk`.
- `~/.ssh`: 8 key pairs, `config` (github.com), known_hosts; Syncthing synced (several
  `sync-conflict` copies).
- `~/.gnupg` (144 KiB), GNOME keyring, KWallet, `pass` store: all small, all in `@home`.
- NetworkManager: 25 connections (Wi-Fi, wired, Bluetooth PAN, docker bridges).

## Apps

- Firefox (XDG path `~/.config/mozilla/firefox`, Firefox 147+): 2 profiles, 7.4 GiB. Running.
- Chromium: empty (35 B). Thunderbird: 2 profiles, 5.7 GiB.
- `~/.config` + `~/.local/share` without Steam/browsers/Trash/caches: 48 GiB (Cursor 27 GiB,
  godot 8 GiB, heroic, Caprine, pywhispercpp, waydroid, claude, vesktop).
- Steam client state 7.7 GiB (config, userdata, compatibilitytools.d).

## /etc changed vs package defaults (40)

bluetooth, btrfsmaintenance, chaotic-mirrorlist, cpupower, cups, fstab, group/passwd/shadow
family, hosts, nsswitch, resolv.conf, shells, garuda-update, locale.gen, glusterfs, grub,
grub-btrfs, libvirt network.conf, pacman.conf, mirrorlist, faillock, paru, updatedb, plymouth,
retroarch, sddm PAM, snapper, tpm2-tss profiles, tuned (active_profile, bootcmdline,
profile_mode), ufw rules, login PAM, wireless-regdom.

## Sudo scan (Genor, 2026-12-07)

Static scanner (`samurai` musl build) run as root; report read and the scratch dir deleted.
- Partition UUIDs: ESP `92f7f073-…`, btrfs `461c401b-…` (fs UUID 5ad44895-…), swap
  `4b5411d6-…`; a 31 GiB exFAT USB stick (sdd1) was plugged in.
- Tailscale state is **plain** (not TPM-sealed): copying it keeps the node, IP and name.
- Docker: 5.4 GiB in `@` (20 containers; Genor: keep none).
- `/etc` changed vs packages: 71 files (also crypttab with no active entries, CUPS printers,
  libvirt nwfilters, OpenSnitch `system-fw.json`). 146 OpenSnitch rule files.
- Subvolume sizes: see MIGRATION.md "Data-safety audit".

## What the scan could not see without sudo (now covered)

Tailscale state encryption, Docker/libvirt sizes, NM secrets, sshd_config contents, full
`btrfs subvolume list` (snapper snapshots), the ESP contents.

## Open questions (relayed to Genor 2026-12-07)

1. Path: B1 (new `@samurai` root subvolume beside Garuda's `@`, keep `@home`) or A (adopt Garuda in place)?
2. nvme0n1p1 (232 GB ext4, not mounted, not in fstab) + old swap: what is it — keep/mount, ignore, or free?
3. Steam libraries on absent drives (`/run/media/genortg/2afdab7e-…/SteamLibrary`, `…/another/steamgames`) and stale btrfs mounts `qweqwe`/`qweqwe1`: external drives to keep (fixed mount points) or stale?
4. `/var/lib/docker` (20 containers, qdrant + embeddings running) and libvirt `win11tiny` live in `@`: keep all (moved into own subvolumes, no copy), only running ones, or none?
5. One read-only `sudo samurai migrate scan` (Tailscale TPM encryption, Docker/VM sizes, snapper snapshots)?
6. Browsers: Firefox (7.4 GiB) + Thunderbird (5.7 GiB) kept; Chromium is empty — drop?
7. Keep machine-id? (recommended yes: journal, DHCP, openclaw-node identity)
8. Replace GRUB/grub-btrfs/snapper with Samurai's Limine + snapshots, linux-garuda with linux-cachyos?
9. LUKS on the new root? (`@home` shares the partition, so it stays unencrypted unless the whole partition is encrypted in place — slow/risky)
10. Enable Chaotic-AUR (60 packages need it)? Rebuild the 30 AUR packages with yay (gpu-unlock built on the target, ADR-0008)? Replace AUR python311/312/313 with `/opt/samurai/python`?
11. Desktop: keep his KDE config untouched (default) or apply Samurai's desktop/settings?
12. Firewall: keep opensnitchd only, or also enable Samurai's firewalld preset? (ufw has rules but is disabled)
13. Downtime window for stealth-dragon (OpenClaw node, ComfyUI, Sunshine, Syncthing, Samba)? Full VM rehearsal first.

## Nothing left behind: state only the old root holds (scan 2026-12-08, no sudo)

`samurai migrate scan` (branch build, static binary in `~/.cache/samurai-test`, as `genortg`,
read-only) now lists every file in `@` that no package owns and a new install does not
regenerate (`leftover.*`, `toolbox/crates/samurai-core/src/migrate/leftover.rs`). The installer
copies the selected groups from the read-only old root to the same paths; on the same btrfs the
copy is a reflink (`copy_file_range`), so even the big groups take no extra space.

| Group | Size | Default | What |
|---|---|---|---|
| `leftover.etc` | 103 KiB, 112 files | on | own /etc files: NetworkManager conf.d, X11 keyboard/touchpad, … |
| `leftover.udev` | 4 rules | on | 8BitDo autosuspend, I/O schedulers, uinput, Xbox controllers |
| `leftover.usr-local.bin` / `.lib` / `.include` / `.share` | 72 MiB / 4.3 GiB / 1.5 MiB / 23 KiB | on | cpucap-set, git-lfs, git-xet, HiGHS (lib + headers), … |
| `leftover.opt.android-sdk` | 4.1 GiB | on | Android SDK parts outside the package |
| `leftover.opt.discord`, `leftover.opt.ventoy` | small | on | app state beside the packaged files |
| `leftover.var-lib.libvirt` | 128 GiB | follows `services.libvirt` | VM images (`win11tiny`): Genor chose no VMs, so it stays behind |
| `leftover.var-lib.waydroid` | 2.9 GiB | on | Waydroid images and LXC config |
| `leftover.var-lib.samba` | 1.3 MiB | on | Samba share/account databases (with `config.samba`) |
| `leftover.var-lib.systemd` | 4 KiB | on | `linger` (user services that run without a login), credential secret |
| `leftover.var-lib.{alsa,colord,fwupd,passim,preload,power-profiles-daemon,plymouth,boltd,btrfs,…}` | small | on | device and service state |
| `leftover.var-lib.lastlog` | 12 KiB | off | a log |
| `leftover.unreadable` | 20 dirs | — | needs the root scan: /var/lib/bluetooth (pairings), docker, containerd, iwd, fprint, hostapd, libvirt/qemu, plasmalogin, /etc/openvpn/{client,server}, /etc/cni, … |

Packages left out by default (38 of 432): Garuda's own (`garuda-*`, `*-support`, `*-meta`,
`powersave-tweaks`), and what Samurai replaces: `grub`, `grub-btrfs`, `grub-garuda`,
`grub-theme-garuda-dr460nized`, `update-grub`, `os-prober-btrfs`, `linux-garuda(-headers)`,
`linux-zen(-headers)`, `snapper-support`, `snapper-tools`, `ufw`. Skipping Docker or libvirt in
the wizard also drops their packages and their `/var/lib` data (`answers::SERVICE_PACKAGES`,
`leftover::SERVICE_DATA`).

The full scan (Genor runs it; read-only, the JSON stays on the machine):

```fish
cd ~/.cache/samurai-test; and sudo ./samurai-mig migrate scan --out scan-full.json
```

## Acceptance criteria → how each is carried (Genor, 2026-12-08)

"VM" = proven by the Garuda chain (`tests/vm/test_migrate_chain.py`, fixture v4) or the
B2 bundle test (`test_migrate.py`); "no" = not proven in a VM yet.

| Criterion | How it is carried | VM |
|---|---|---|
| All custom configs | `config.etc-modified` (changed package files), `leftover.etc` (new /etc files), `leftover.udev`, `leftover.cron`; dotfiles are in the kept `@home` | yes: `/etc/fixture-new.conf`, sample data |
| Custom services and servers (ComfyUI, …) | `services.system-custom` / `services.user-custom` (unit files), `services.system-enabled` (re-enabled), `leftover.var-lib.<service>` (their state), `leftover.units` (units dropped into /usr/lib), `apps.comfyui-*` (venv check, data in `@home`) | services yes (`fixture-daemon`, `fixture-svc` with /var/lib state); ComfyUI no |
| AI tools and profiles | home installs (pip/uv/npm/cargo, models) are in `@home`; `/usr/local` and `/opt` installs via `leftover.usr-local.*` / `leftover.opt.*`; service state under /var/lib (e.g. Ollama) via `leftover.var-lib.*` | yes: `/usr/local/bin/fixture-tool`, `/opt/fixture-app` |
| Installed programs | `packages.explicit` (Arch/CachyOS kept by name, Chaotic-AUR, AUR rebuilt with yay after the first boot), `packages.flatpak`, `/opt` apps and AppImages (paths kept) | pacman yes (firefox, opensnitch, tailscale); AUR/Flatpak no |
| Messaging apps still logged in | profiles in the kept `@home`; `identity.keyring` + `identity.kwallet` with the same login password (Chromium-based apps decrypt their cookies with it) | file level yes (`~/.config/fixture-messenger` token); a real app login no |
| Every file at the same path | `@home`, `@root`, `@srv` kept and mounted at the same paths; old-root state copied to the same paths (reflink); the old root stays bootable as `@old-garuda` | yes: sample data sha256-identical, leftovers in place, reflink checked (`btrfs fi du`) |
| Same username / password / credentials | `config.users` (same uid, same hash), `identity.ssh-host-keys`, `identity.user-ssh`, `identity.gnupg`, `identity.password-store`, keyring, kwallet | yes: password hash and sshd host key identical |
| Same Tailscale identity, login, name, IP | `identity.tailscale`: `tailscaled.state` copied byte for byte (stealth-dragon's is not TPM-sealed), tailscaled enabled; the old system must not run with the same state | state file identical yes; a real tailnet login no |
| Gaming apps logged in, games working | Steam (`~/.local/share/Steam`, 25 games) and Heroic/Lutris live in `@home`; `apps.steam` registers library folders, `apps.steam-client` keeps the login | Steam library registration yes (`test_migrate.py`); a real game start no |
