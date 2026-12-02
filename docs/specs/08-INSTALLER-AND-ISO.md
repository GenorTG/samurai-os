# 08 — Installer and ISO

## ISO build
- `archiso` profile in `iso/`, derived from Arch's `releng` profile. Changes: our `pacman.conf`
  (`[samurai]`, `[cachyos]`, `[chaotic-aur]`, spec 02), the KDE live session, the graphical and terminal
  installers, the toolbox (for rescue), branding.
- Build: `ci/build-iso.sh` runs `mkarchiso` inside a privileged `archlinux:latest` container. The same
  script runs locally (genorbox1, a Debian host) and in CI. Output: `samurai-<VERSION>-x86_64.iso` +
  `.sha256` + `.sig`.
- UEFI only, x86_64 only. The live ISO boots with Secure Boot **off** (as Arch's ISO does). Secure
  Boot is set up after install with our own keys (spec 09).
- Live session: Plasma (Wayland), auto-login user `live` (created at boot, no password, sudo only for
  the installer helper, `samurai-install` and `samurai-rescue`), desktop icons "Install Samurai OS
  (graphical)", "Install Samurai OS (terminal)" and "Samurai Rescue". Networking is NetworkManager
  with the iwd backend. The root console (tty2 and serial) prints the install commands; `sshd` can be
  started there for a remote terminal install. A "terminal only" boot entry skips the desktop.
- Live boot screen: the default menu entry of every boot loader (systemd-boot, syslinux, GRUB
  configs) shows the Samurai Plymouth screen with progress, including the copy of the system into
  memory; Esc shows the messages. A "show boot messages" entry boots without it. The monitor
  (`console=tty1`, last on the command line) is `/dev/console`; the serial port stays available.
  A failure in the initramfs closes the screen and explains itself. The menus and install icons
  name the edition; the online one says it needs internet.
- Network requirement: the online edition cannot leave the Welcome page without internet
  (NetworkManager connectivity), offers the network settings and a re-check, keeps a banner on
  later pages, and checks again when the install starts. `samurai-install` refuses any install
  that would download when no package server answers, before the disk is touched.
- Installed boot screen: `[boot] splash` (default on with a desktop). The disk passphrase is asked
  on it, with the chosen keyboard layout (`XKBLAYOUT` in `vconsole.conf`; keymaps without a
  graphical equivalent are read through the console keymap).
- Live graphics: Mesa for AMD/Intel/VMs, nouveau for NVIDIA. A boot menu entry "NVIDIA
  (proprietary)" loads the NVIDIA open modules live for GPUs nouveau cannot drive (Blackwell).
- Two flavors (`SAMURAI_ISO_FLAVOR`): **online** (netinstall, ~1.3 GB, packages from the mirrors)
  and **offline** (~4.6 GB). The offline ISO carries a local pacman repository
  (`/usr/share/samurai/pkg-cache/samurai-offline.db` + packages): base, kernels, KDE day-one set,
  firmware, firewalld, and AMD/Intel/Nouveau/NVIDIA graphics stacks. The installer resolves the
  machine's exact set against it (`pacman --sysroot -S`), and postinstall uses the same repo, so
  an offline install gets the same packages an online one would. NVIDIA packages come from
  configured Arch/CachyOS repositories; custom gpu-unlock firmware/modules remain excluded
  under ADR-0008. Catalog apps need network; offline installs record them as first-boot notes.
- Release assets: GitHub limits files to 2 GiB, so the offline ISO ships split in 1900 MiB parts
  with a `SHA256SUMS` covering parts and the joined image (`ci/release-iso.sh`).

## One install profile, two front-ends
Both installers are only UIs that produce one **install profile** (`install-profile.toml`). One
backend, `samurai-postinstall`, applies it. So the graphical and terminal installs give identical
systems, and the VM tests (which feed a profile file directly) test the same code humans use.

| Front-end | Tech | Use |
|-----------|------|-----|
| Graphical | `installer/gui`: Qt Quick wizard (PySide6) plus a root helper that runs `samurai-install --profile` (ADR-0009) | default on the live desktop |
| Terminal | `samurai-install`, a guided TUI (Rust + ratatui) with the same pages | TTY, SSH into the live ISO, low-RAM machines, power users |
| Unattended | `samurai-install --profile my.toml --disk /dev/nvme0n1 --yes` | VM tests, reinstalling a machine the same way |

Every summary page has **Save profile**. You get a TOML file you can reuse for the next install,
and it is also written to `/var/lib/samurai/install-profile.toml` on the installed system.

### Catalog
The app lists come from `catalog/`:
- `garuda-setup-wizard.toml`: Garuda's setup-wizard list, imported verbatim (16 categories, 175 apps,
  same packages, same root/user commands) by `scripts/import-garuda-catalog.py`. Re-run the script
  against Garuda's toolbox to stay in sync; CI diffs it monthly.
- `samurai.toml`: our choices, defaults, extra categories (Craft suite, AI CLIs, local AI) and overrides.
- CI resolves every package to a repo (Arch, multilib, CachyOS, Chaotic-AUR, `[samurai]`, Flatpak). A
  package that resolves nowhere fails the build, so the installer never offers something it cannot install.

## Guided flow (same pages in both front-ends)
| # | Page | Defaults | Notes |
|---|------|----------|-------|
| 1 | Welcome | mode **Guided**; Expert (every option visible); Load profile | requirements: UEFI, 4 GiB RAM (8 with KDE + gaming), 40 GiB disk, AC power |
| 2 | Language & region | geo-IP suggestion when online | locale, timezone, keyboard |
| 3 | Disk | no mode pre-applied to data: pick the disk, then **erase** (default), **alongside** or **manual**; **encryption on**; btrfs layout from spec 06 | see "Disk options" below (ADR-0012) |
| 4 | User | user in `wheel`; login shell **fish** (bash and zsh offered; bash always installed); hostname | root locked |
| 5 | Kernels | **linux-cachyos** (default boot) + **linux-zen** | also `linux`, `linux-lts`, `linux-cachyos-lts` (spec 10) |
| 5a | Bootloader | **Limine** (ADR-0003; snapshot boot + clean Secure Boot) | alternatives: **GRUB**, **systemd-boot**, **rEFInd**; same kernel cmdline contract; Secure Boot story best on Limine/systemd-boot, GRUB ships with Secure Boot off (sbctl follow-up) |
| 6 | Desktop | **KDE Plasma**; GNOME, Hyprland, COSMIC, Xfce, Cinnamon, Sway, i3, none | only KDE gets our full setup and is tested; the others get upstream defaults plus our shell, tools and toolbox |
| 6a | KDE setup (KDE only) | theme **Breeze Dark** (Otto, Scratchy offered), **monitor widgets on**, **reduced effects on**, panel layout top + bottom task bar | spec 14 |
| 7 | Hardware | detected devices + recommended driver profiles (chwd); NVIDIA: **CUDA on** (Turing and newer) | spec 07; unsupported cards show why. gpu-unlock is **not** an installer step: it is optional, off by default, in the toolbox's Hardware settings after install (ADR-0008) |
| 8 | Gaming | **on**: Steam, Heroic, GameMode, MangoHud, gamescope, GE-Proton (latest), Proton-CachyOS, Wine stack | spec 10; untick individually |
| 9 | Development | **Python versions as checkboxes** (3.10–3.13, all unticked; 3.14 is the system python; uv fetches missing versions on demand), conda: **Miniforge**, **Docker + Compose on** with mode choice: **docker group** or **rootless** (asked during install), AI CLIs (checkboxes, all off), local AI (Ollama, off) | spec 13 |
| 10 | Applications | Garuda's 16 categories + Craft suite; **Firefox ticked** in Browsers | search box; "selected: N, download: X GiB" |
| 11 | Network & security | firewall **firewalld** (ufw, none), **Tailscale on**, SSH server off, security profile **standard**; **reverse proxy optional** (off; Caddy default, nginx, traefik; "open 80/443?" note about router port forwarding) | spec 09 |
| 12 | Summary | everything chosen, disk changes in red, total download and disk use | Save profile; Install |
| 13 | Install | progress per step, log view, "copy log" | on failure: keep the log and offer "open rescue shell" |
| 14 | Done | reboot; list of first-boot steps (Secure Boot, TPM unlock, Tailscale login) | |

### One place per choice
Every choice is asked once (Genor 2026-12-01). Docker, Ollama and the AI CLIs are Development
choices; Steam, Heroic and GOverlay (with MangoHud) are Gaming choices; they are not offered again
in the application list. Apps every install already has (`git`'s `github-cli`, `btop`, `uv`; with a
desktop `flatpak`, `nvtop`; with KDE `discover`, `elisa`) show there as included, and Podman is
unavailable next to Docker (its `docker` command conflicts). The table lives in
`samurai-profile-plan` (`--app-owners`), used by both installers.

## Disk options (page 3, ADR-0012)
Both front-ends write `[disk]` (docs/plans/profile-schema.md). `samurai-disk` plans it, shows the
exact operations and applies them; the engine plans again as root before the first write.

| Mode | Choices | What is changed |
|------|---------|-----------------|
| **Erase** | root filesystem (btrfs, ext4, xfs), encryption, swap (zram, partition, file, none), swap size, hibernation | the whole disk: new GPT, 2 GiB ESP, root, optional swap partition |
| **Alongside** | free region, size to use, optional shrink of one ext4/NTFS partition, new or reused ESP, plus the erase choices | only new partitions in free space (and the one shrunk partition) |
| **Manual** | per partition: keep, format, delete, resize, create; mount point; filesystem; size; encrypt; unformatted partitions | exactly the listed partitions |

Safety contract (each line is tested):
1. Nothing is written before the whole plan passed the root-side checks and the passphrase is read.
2. `alongside` and `manual` carry the fingerprint of the reviewed disk; a changed disk is refused.
3. Partitions the profile does not name keep their table entry and bytes.
4. The live medium and disks or partitions in use (mounted, swap, open LUKS/LVM/RAID) are refused.
5. The summary lists every delete, format and resize with device, size, filesystem and label, and
   what stays; Install needs an explicit confirmation.
6. The old partition table is saved before the first change.
7. A reused ESP: only Samurai's own paths are written, `EFI/BOOT/` never, other systems' boot
   files never.

Features a choice switches off are printed under the plan (ADR-0012 table).

Not offered: LVM, software RAID, moving a partition, shrinking btrfs/xfs, BitLocker volumes, mounting
an existing LUKS container, XBOOTLDR, legacy BIOS.

Delivery slices (each testable on its own):
1. planner, schema, validator; 2. executor and engine; 3. boot changes (shared ESP, NVRAM entry,
Windows entry, swap/hibernation, non-btrfs); 4. terminal and graphical pages; 5. installed-system
tools (update, health, rescue, Secure Boot); 6. VM tests.

## `samurai-postinstall` (applies the profile)
Runs in the target chroot, idempotent, every step logged to `/var/log/samurai/install.log`:
1. `samurai-disk` partitions, encrypts, formats and mounts (ADR-0012); `samurai-install` installs the
   packages and generates fstab; then locale, users.
2. Remove live-only packages.
3. Repos and keyrings: `[samurai]`, `[cachyos]`, `[chaotic-aur]` with their keyrings (spec 02).
4. Kernels and headers.
5. Hardware: `chwd` profiles; CUDA if chosen (spec 07). These need network. Without it they are
   skipped and reported by health (`drivers.profile`); nothing is installed unattended later.
   gpu-unlock is never part of install: it is a post-install, opt-in toolbox action (spec 07, ADR-0008).
6. One pacman transaction with every selected package (desktop meta, gaming, dev, apps, AI CLIs).
7. Root commands from the catalog (enable services), then user commands as the new user via
   `runuser` (uv tools, vendor installers), each shown in the log with its exact command.
8. Desktop setup: theme, panel layout script, effects (spec 14) staged for first login.
9. initramfs (systemd hooks, `sd-encrypt`, `btrfs-overlayfs`, NVIDIA modules; gpu-unlock's module is
   added later, only if the user builds and enables it post-install),
   bootloader install — **Limine + `limine-snapper-sync`** by default, or the profile's
   `[boot].bootloader` choice (GRUB / systemd-boot / rEFInd; ADR-0003) — kernel command line via
   `samurai boot` (same `rd.luks.uuid` / keyfile contract for every bootloader).
10. Snapper, snap-pac, btrfs timers (spec 06; btrfs root only); security baseline (spec 09).
11. Write `hw-fingerprint`, `install-info.json`, `install-profile.toml`; first snapshot `install-complete`.

## First boot
`samurai welcome` opens once (Plasma's own Welcome Center does not start by itself, spec 14):
release notes; **Connect Tailscale** (if on); **Set up Secure Boot** (planned, not built, spec 09);
**Enrol TPM unlock** (if TPM2 and encryption); anything step 5 had to
defer; links to the setup assistant (the same catalog) and the toolbox.
