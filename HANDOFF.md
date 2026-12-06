# HANDOFF — samurai-os

## Mission
Personal Arch-based distro: upstream Arch repos unchanged, CachyOS below Arch, signed Samurai repo,
guided installers and CLI/GUI toolbox. VM validation runs on genorbox1. Site: <https://genortg.github.io/samurai-os/>.

### Releasing the repo
- Bump `pkgrel` of every package whose sources changed; `ci/bump-compiled.sh` for compiled ones
  (they never reproduce bytes). `SAMURAI_PUBLISHED_URL=https://repo.smart-samurai.pl/samurai/x86_64
  ci/build-repo.sh` -> `ci/publish-repo.sh build/repo x86_64` -> `~/samurai-mirror/bin/sync.py`.
- Hand-deployed plasmoids need `pacman -Su --overwrite '/usr/share/plasma/plasmoids/org.samurai.*'`.

## Now (2026-12-06 late): boot fix, desktopd 0.2.0, laptop on packages

- **Emergency-mode boot (fixed)**: encrypted installs had `root=UUID=<inner btrfs>`; only
  `dev-mapper-luks-*.device` gets cryptsetup's infinite timeout, so a passphrase typed after
  90 s ended in emergency mode. Installer writes `root=/dev/mapper/luks-UUID`
  (`test_kernel_cmdline.py`); `samurai boot sync` (kernel hook) migrates existing Limine/
  systemd-boot entries, backup + idempotent (Rust tests). Laptop limine.conf fixed by hand
  (backup `limine.conf.pre-mapper-root-20261206`). **Controlled reboot to prove it: waiting
  for Genor's OK** (someone must type the passphrase).
- ESP `sda1` dirty bit: `fsck.fat -n` on an image copy = dirty bit + boot-sector backup
  byte only, 16 files intact. Not repaired.
- **samurai-desktopd 0.2.0** (`desktopd/`): metrics, messengers, gaming switches, MPRIS,
  NVML held while busy. All widgets read `state.json`; scripts are fallbacks only.
  Laptop per 60 s: forks 4142 -> 135, plasmashell+children 1124 -> 348 ticks, daemon 91
  (incl. children). Profile with `SAMURAI_DESKTOPD_SKIP=media,gaming,messaging`.
- **Messaging widget** (0.1.0-8): unread from tray items, raise via KWin script, DND via
  Plasma inhibition; clicked. Non-zero count not seen live (Whatsie logged out).
- Fixed by clicking: media play/pause/prev never worked (playerctl verbs); "All widgets…"
  blank pane (unquoted `*`); Monitor 0 % (QML `state` name clash).
- `samurai apps list/check` 2.16 -> 1.21 s (parallel pacman queries). Not ported to Rust:
  the time is pacman re-reading sync DBs, not Python. `samurai health` 1.7 s, same cause.
- Laptop: packages from the repo, `pacman -Qkk` 0 changed for all samurai packages;
  dev overrides moved to `~/samurai-overrides-backup-*` (remove again after each dev loop).
- Dev loop: `.tmp/{dbuild,ddeploy,dev-deploy}.sh`; `.tmp/lshot.sh NAME 'cmd'` (laptop shell
  is fish: no bash loops in the cmd). QA pointer: `sudo setsid -f python ~/qa/absd.py` after a
  reboot (not a service).

## Earlier tonight: 0.1.0-7 (power menu, gaming, resize/zoom, clicked) -> `docs/DESKTOP-REQUIREMENTS.md`.

## Earlier 2026-12-06
- Desktop = Plasma containment `org.samurai.desktop`; strip + taskbar are panel applets.
  Palette from kdeglobals (`DesktopPalette.qml`, Kirigami.Theme is #000 in a containment).
  Console = QMLTermWidget in tmux. State writes via `code/state.sh`.
- Installed 2026-12-06 on the laptop: samurai-desktop-kde 0.1.0-6 (gaming + sandbox
  widgets), samurai-tools 0.4.0-28, toolbox-gui 0.1.0-11, whatsie 6.2.0-7, chwd 1.25.0-10;
  `pacman -Qkk` clean (71 files). The installed `sandbox.sh check` passes 7/7.
- The ISO v0.0.1.225 predates the gaming/sandbox widgets; the next ISO build picks up
  0.1.0-6 from `build/repo`.
- **ISO release v0.0.1.225** (2026-12-06, 8 assets on GenorTG/samurai-os): offline ISO
  installed behind a dead mirror and booted in QEMU. online `e8c313e4…57fdc`, offline `e0a8c316…b34945`.
- Next: reboot proof, ISO rebuild (installer cmdline fix), SSH tabs, installer UX.

## History
- Releases v0.0.1.113 … v0.0.1.225, laptop tests 2026-12-03/05 and repo release notes:
  `docs/releases/` and `git log`. Laptop rule: a bug found there is done when the fixed package
  is published.

## Open / unverified
- Secure Boot: `rescue rollback` with it on never run; no real firmware; Microsoft-signed media could
  probably start our image with an extra initramfs (untested); no module signature enforcement or
  lockdown; no independent security review.
- gpu-unlock: never loaded on a card by this project. With the target card gone, health says
  "disabled" and the toolbox hides the section although the boot parameter stays (CLI `disable` works).
- VM only: no real hardware, TPM or NVIDIA GPU, no game launched.
- GRUB: installing another kernel can silently change the default (version sort put `cachyos-lts`
  above `cachyos`); `GRUB_TOP_LEVEL` fixes it by hand. Consider setting it in the installer.
- Terminal (attended) installer asks no keyboard layout: it always writes `us`.
- Installs made before this branch keep `nl.cachyos.org` in `pacman.conf` (other servers answer).
- Offline ISO build is slow because mksquashfs re-compresses the 5.5 GB package cache with xz.
- Never re-run `ci/release-iso.sh --publish` for a published tag after a commit.
- `publish-testing-repo.yml` skips publishing (no secrets); once secrets exist, a package push to main
  publishes to testing by itself.

## Map
- Specs `docs/specs/` and ADRs are the product truth. M0–M4 done.
- Two ISO flavors: `SAMURAI_ISO_FLAVOR=offline|online ci/build-iso.sh <fresh-abs-dir>`; unpublished
  packages: add `SAMURAI_LOCAL_PKGS=<repo dir>` (offline only). Offline bakes a local pacman repo.
- Release: `ci/release-iso.sh <online> <offline> --sign --publish` (needs `gh` on PATH). Order: repo
  first, ISOs second.
- Package selection: `installer/samurai-profile-plan` only; schema `docs/plans/profile-schema.md`;
  inventory `docs/plans/defaults-inventory.md`. NVIDIA: one `NVIDIA-MODULE` provider per install.
- Live ISO boots Plasma (user `live`); `installer/gui` writes the profile, root helper runs `samurai-install`.
- `toolbox/`: Rust CLI (`samurai-core`, `samurai-cli`: status, health, diag, clean, fix, mirrors, boot,
  kernel, hw, security, firewall, welcome); executors stay shell (`adopt` is Python).
  `samurai apps` = `updates/samurai-apps` (never `-Sy`, catalog `catalog/`).
- GUI `toolbox/gui` (Kirigami): CLI `--json` only; `pkexec` helper allowlist, one polkit action per verb
  (`docs/reviews/toolbox-gui-threat-review.md`).
- Security default: firewalld public zone (dhcpv6-client; ssh only with ssh_server).
- **Root hardening rules (keep):** programs resolve only from `TRUSTED_PATH` with a scrubbed env; under
  sudo `diag bundle --out` stays inside the caller's home and user-file targets run via `System::run_as`;
  VM harness HTTP mirror binds 127.0.0.1.

## Next
1. Hardware checks: Secure Boot on a spare machine; gpu-unlock on a 3090 (Genor's machine, with OK).
2. Installer: Expert mode, geo-IP, size estimate, chwd step, manual/dual-boot disks, translations,
   NVIDIA live entry. Branding: SDDM and Limine themes.

3. CLI/GUI: more spec-05 checks, `fix audio|pacman|reinstall-all`, `queue`, D-Bus helper,
   `firewall watch`.
4. Module signing + lockdown for Secure Boot; independent review of the boot chain.
- Signing key backup: Vaultwarden, restore-tested 2026-11-27 (docs/KEYS.md).

## Commands
- `bash scripts/install-hooks.sh` once per clone (per-commit BUILD bump).
- Arch tooling only inside archlinux containers; never edit a running script (AGENTS.md gotchas).
- `python3 -m pytest -q tests/unit`; `bash ci/test-gui.sh`; `bash ci/test-hw.sh [--e2e]`; VM:
  `SAMURAI_TEST_ISO=<iso> SAMURAI_VM_RUN_ID=<id> pytest -q -s tests/vm/test_<x>.py` under
  `/tmp/samurai-vm.lock`. Host has no cargo: `.tmp/cargo.sh` (container).
- Release gate (local, `.tmp/`): `rel18.sh` (fails on skips), `rel18-release.sh`; `suite.sh` does not set
  `SAMURAI_TEST_HW_PKGS` / `SAMURAI_TEST_SEC_PKGS`.
- `test_adopt` needs the v0.0.1.75 online ISO, `SAMURAI_TEST_PROFILE_REF=v0.0.1.75`, the new tools
  package and `SAMURAI_TEST_EXTRA_PKGS` (the other unpublished packages).

## Durable product decisions
- Name Samurai OS; Qt6/QML toolbox; Breeze Dark default (Otto/Scratchy optional, licence check first).
- Python versions per-version opt-in; Miniforge; Docker group-vs-rootless at install; AI CLIs opt-in.
- gpu-unlock firmware/modules never published (ADR-0008).

