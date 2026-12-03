# Install profile schema (version 1)

The contract between the installers (terminal wizard, graphical installer, hand-written files) and
`samurai-postinstall` (spec 08). A front-end only writes this TOML; it never installs anything.

- Validator (the authority): `installer/validate-profile.py <profile.toml>`: exit 0 = accepted,
  exit 1 = `VALIDATION ERROR: <reason>` on stderr. Run it before offering "Install".
- Planner (what a profile installs): `installer/samurai-profile-plan <profile.toml> [--json]`.
  Use it for the summary page; do not re-implement the package selection.
- Unknown tables and keys are errors. Strings are single-line; booleans are real TOML booleans.
- Options the system cannot deliver yet are **refused**, never silently ignored.

## Rules for front-ends
1. Write **every** key of the sections you show. An absent optional section means "do not install"
   (a saved profile keeps producing the same system), so the spec 08 defaults must be written out.
2. `[kde]` only with `desktop = "kde"`. `samurai_desktop = true` adds the
opt-in Samurai desktop dashboard package (`samurai-desktop`, spec 14b):
the dashboard applies at the first login, or later via `samurai desktop
apply`; `false` (the default) leaves the plain KDE desktop untouched. `[gaming] enabled = true` only with a desktop.
3. Never write a plaintext password; only `user.password_hash` (`openssl passwd -6 -stdin`).

## Full example (spec 08 defaults)
```toml
version = 1

[system]                    # page 2
hostname = "samurai"
timezone = "Europe/Warsaw"
locale = "en_US.UTF-8"
keyboard = "us"

[disk]                      # page 3, see "[disk]" below
device = "/dev/nvme0n1"
layout = "erase"
filesystem = "btrfs"
encryption = true
swap = "zram"
auto_unlock_keyfile = false # VM tests only

[boot]                      # pages 5, 5a
kernels = ["linux-cachyos", "linux-zen"]   # first entry boots by default
bootloader = "limine"
splash = true                              # boot screen (desktops only)

[user]                      # page 4
name = "samurai"
shell = "fish"
groups = ["wheel"]
root_locked = true
password_hash = "$6$..."    # optional; absent = generated into /root/initial-credentials

[packages]                  # pages 6 and 10
desktop = "kde"
browsers = ["firefox"]
apps = []
install = ["samurai-release", "samurai-mirrorlist", "samurai-keyring",
           "qemu-guest-agent", "networkmanager", "wpa_supplicant"]

[kde]                       # page 6a
theme = "breeze"
monitor_widgets = true
reduced_effects = true
samurai_desktop = false            # the Samurai desktop dashboard (spec 14b): opt-in

[gaming]                    # page 8
enabled = true
steam = true
heroic = true
gamemode = true
mangohud = true
gamescope = true
proton_ge = true
proton_cachyos = true
wine = true

[development]               # page 9
python = []
conda = "miniforge"
docker = "group"
ai_clis = []
ollama = false

[network]                   # page 11
tailscale = true
reverse_proxy = "none"

[security]                  # page 11
firewall = "firewalld"
ssh_server = false

[hardware]                  # page 7
nvidia = "auto"
cuda = true

[repos]                     # fixed; may be omitted
samurai = true
cachyos = true
chaotic_aur = true
arch_mirror = "auto"
```

## `[disk]` (page 3, ADR-0012)
The validator and the planner share one reader (`installer/disk/samurai_disk/request.py`). A key a
layout does not use is an error. Check a layout without writing anything:
`samurai-disk preview profile.toml`; list disks, UUIDs and fingerprints: `samurai-disk probe`.

| Key | Layouts | Absent | Values |
|-----|---------|--------|--------|
| `device` | all | required | the target disk (partitions are created, deleted and resized only here) |
| `layout` | all | `"erase"` | `"erase"`, `"alongside"`, `"manual"` |
| `table` | all | required for alongside and manual | fingerprint of the disk as reviewed (`samurai-disk probe`); a different disk state is refused. Optional for erase (the graphical and terminal installers write it) |
| `encryption` | all | `true` | LUKS2 root; also the swap partition |
| `swap` | all | `"zram"` | `"zram"`, `"partition"`, `"file"`, `"none"` (also turns zram off) |
| `zram` | all | `true` | `false`: disk swap only; needs `swap` = `"partition"` or `"file"` |
| `zram_size_gib` | all | `0` (half of memory) | 1-256; needs compressed memory swap |
| `zram_algorithm` | all | `""` (zstd) | `"zstd"`, `"lz4"` |
| `swappiness` | all | `0` (system default) | 1-200; not with `swap = "none"` |
| `swap_size_gib` | all | required for `file`, and for `partition` in erase/alongside | 1-256. Manual: the swap partition's own size counts |
| `hibernate` | all | `false` | needs `partition` or `file` |
| `filesystem` | erase, alongside | `"btrfs"` | root: `"btrfs"`, `"ext4"`, `"xfs"` (not btrfs = no snapshots or rollback) |
| `esp` | alongside | `"new"` | `"new"` (2 GiB) or the PARTUUID of an EFI partition to share (>= 1 GiB, >= 768 MiB free, Limine or GRUB) |
| `size_gib` | alongside | `0` | space for Samurai OS; 0 = the whole free area |
| `start_mib` | alongside | `0` | start of the free area to use; 0 = the largest |
| `shrink`, `shrink_to_gib` | alongside | none | PARTUUID of an ext4/NTFS partition to shrink first, and its new size |
| `partitions` | manual | required | `[[disk.partitions]]` entries; unnamed partitions are never touched |

`[[disk.partitions]]`:

| `action` | Other keys | Meaning |
|----------|------------|---------|
| `"keep"` | `partuuid`, `mount` | use without formatting (never `/`) |
| `"format"` | `partuuid`, `filesystem`, `mount`, `encrypt` | new file system |
| `"delete"` | `partuuid` | remove the entry (target disk only) |
| `"resize"` | `partuuid`, `size_mib`, `mount` | ext4/NTFS, the end moves, the start never (target disk only) |
| `"create"` | `filesystem`, `size_mib` (0 = rest), `start_mib`, `mount`, `encrypt` | new partition on the target disk |

`filesystem`: `btrfs`, `ext4`, `xfs`, `fat32`, `swap`, `unformatted` (create only). `mount`: `/`,
`/boot` (FAT32 EFI partition), `swap`, `/home`, `/opt`, `/srv`, `/data`, `/mnt/<name>`,
`/var/cache`, `/var/log`, `/var/lib/docker`, `/var/lib/libvirt/images`. `/` and `/boot` are
required; `/` is always formatted; a kept `/boot` is a shared boot partition. With
`encryption = true` the root and swap entries need `encrypt = true`.

```toml
[disk]
device = "/dev/nvme0n1"
layout = "manual"
table = "0123456789abcdef0123456789abcdef"
encryption = true
swap = "zram"

[[disk.partitions]]
action = "keep"
partuuid = "5b1c0f0e-7a2d-4a51-9d1e-1c2b3a4d5e6f"
mount = "/boot"

[[disk.partitions]]
action = "create"
mount = "/"
filesystem = "btrfs"
size_mib = 0
encrypt = true
```

A saved profile that is loaded in the graphical installer keeps the layout type and the general
choices, never a device, a partition or a fingerprint.

## New keys (this version)

`[packages]`
| Key | Type | Absent | Values |
|-----|------|--------|--------|
| `browsers` | list | `["firefox"]` with a desktop, `[]` with `none` | catalog ids in category `browsers` (`samurai apps list --json`); `[]` = no browser |

`[packages] apps` and the sections: a section that selects something is the only authority for it.
The planner drops the same app (or the same part of a bundle) from `apps`: `docker` and `@dev`'s
Docker set when `development.docker` is not `"none"` (so a rootless choice never gets the system
socket), `ollama` with `development.ollama`, ids already in `development.ai_clis` or
`packages.browsers`, `goverlay` with `gaming.mangohud`, `@gaming`'s gaming set with
`gaming.enabled`. `podman` is dropped next to Docker. A section that does not select it changes
nothing, so older profiles that only name the app still install it. Bundles affected this way are
replaced by their member apps.

`[boot]` (page 5a)
| Key | Type | Absent | Values |
|-----|------|--------|--------|
| `splash` | bool | `false` | the graphical boot screen: `plymouth` + `samurai-branding`, the plymouth initramfs hook, `quiet splash` on the normal boot entries (fallback entries stay verbose) and the keyboard layout for the disk passphrase prompt. Ignored with `desktop = "none"`. Absent = off, so saved profiles and `samurai adopt` change nothing |

`[kde]` (page 6a)
| Key | Type | Absent | Values |
|-----|------|--------|--------|
| `theme` | string | `"breeze"` | `"breeze"`. `otto`, `scratchy` are refused until their packages exist |
| `monitor_widgets` | bool | `true` | CPU/GPU monitor widgets in the top panel |
| `reduced_effects` | bool | `true` | speed-first KWin effects (spec 14) |

`[hardware]` (page 7)
| Key | Type | Absent | Values |
|-----|------|--------|--------|
| `nvidia` | string | `"auto"` | `"auto"`: the open modules when every NVIDIA card can run them (Turing or newer; an older card keeps nouveau until `samurai hw apply`); `"yes"`, `"no"` |
| `cuda` | bool | `false` | `cuda`, `cudnn`, `nvtop` (about 4-5 GiB) when the NVIDIA stack is installed and a Turing or newer card is present (`--cuda-gpu`); otherwise the planner adds a note. Not on the offline medium: deferred offline |

`[gaming]` (page 8)
| Key | Type | Absent | Installs |
|-----|------|--------|----------|
| `enabled` | bool | `false` | master switch; `false` = nothing from this table (the items must then be absent or `false`) |
| `steam` | bool | `true` | `steam`, 32-bit Mesa/Vulkan drivers (`lib32-nvidia-utils` with NVIDIA), `protontricks` |
| `heroic` | bool | `true` | `heroic-games-launcher` |
| `gamemode` | bool | `true` | `gamemode`, `lib32-gamemode` |
| `mangohud` | bool | `true` | `mangohud`, `lib32-mangohud`, `goverlay` |
| `gamescope` | bool | `true` | `gamescope` |
| `proton_ge` | bool | `true` | `samurai-proton-ge` (upstream, see below) |
| `proton_cachyos` | bool | `true` | `proton-cachyos-slr` |
| `wine` | bool | `true` | `samurai-wine`, `umu-launcher` |

`samurai-proton-ge`, `samurai-miniforge` and `samurai-python3X` are in no repository (ADR-0011):
online, the planner prints `upstream <name>` and postinstall builds it from the official release
(a failure is a first-boot note); the offline ISO carries them as packages (`pkg <name>`).

`[development]` (page 9)
| Key | Type | Absent | Values |
|-----|------|--------|--------|
| `python` | list | `[]` | any of `"3.10"`, `"3.11"`, `"3.12"`, `"3.13"` (3.14 is the system python) |
| `conda` | string | `"none"` | `"miniforge"`, `"none"`. `miniconda` is refused (not packaged: Anaconda licence) |
| `docker` | string | `"none"` | `"group"` (user joins `docker`, root-equivalent: say so on the page), `"rootless"`, `"none"` |
| `ai_clis` | list | `[]` | catalog ids in category `ai-cli`: `claude-code`, `codex`, `gemini-cli`, `copilot-cli`, `opencode`, `aider`, `cursor-cli` |
| `ollama` | bool | `false` | Ollama + service; `-cuda` / `-rocm` build chosen from the GPU |

`[network]` (page 11)
| Key | Type | Absent | Values |
|-----|------|--------|--------|
| `tailscale` | bool | `false` | package + `tailscaled`; login is a first-boot step |
| `reverse_proxy` | string | `"none"` | `"none"`, `"caddy"`, `"nginx"` (with certbot), `"traefik"`. Installed **disabled**; no port is opened |

`[repos] chaotic_aur` is now `true` and fixed (ADR-0007); `false` is refused.

## Always installed (not profile choices)
`samurai-base`, `samurai-settings-system`, `samurai-settings-shell`, `samurai-settings-dev`; with a
desktop also `samurai-desktop-base` (audio, fonts, Bluetooth, Flatpak); with KDE
`samurai-desktop-kde`.

## Offline installs
The offline ISO carries the packages for: base, every desktop default above (KDE), the boot screen, Firefox, all
gaming items, every Python version, Miniforge, Docker (both modes), Tailscale, the reverse proxies
and both firewalls. Anything else a profile asks for (other browsers, AI CLIs, Ollama, catalog apps)
is **deferred**: the install succeeds and writes the exact command to
`/var/lib/samurai/firstboot-notes` (also shown in `/etc/motd`). A front-end should mark those as
"installs after first boot" when offline: `samurai-profile-plan --json` flags them with
`"offline": false`. With `--offline` the planner moves such choices into `deferred` itself.

## `samurai-profile-plan --json`
```json
{"packages": [{"name": "steam", "group": "gaming", "offline": true}],
 "services": ["docker.socket"],
 "user_services": [],
 "user_groups": ["docker"],
 "deferred": [{"id": "aider", "command": "samurai apps install aider", "reason": "per-user installer"}],
 "notes": [],
 "apps": ["vesktop"]}
```
Disk layouts that use ext4 or xfs add `e2fsprogs` / `xfsprogs` (group `disk`).
Options: `--offline`, `--nvidia`, `--cuda-gpu`, `--amd` (GPU-dependent packages), `--catalog DIR`.
`--list browsers|ai-cli` prints the selectable catalog ids with names;
`--app-owners` prints the apps an installer must not offer again (`owned`, `included`,
`docker_conflicts`); `--wizard-apps NAME... --desktop D --docker M` filters the names typed into the
terminal installer. The line output ends with one `app NAME` per catalog app to install; `--offline-closure` prints
the packages the offline ISO carries for these choices. `"offline"` says whether the offline medium
carries a package (extra `packages.install` names are assumed to be on it).
