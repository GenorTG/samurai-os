# HANDOFF — samurai-os

## Mission
Personal Arch-based distro: upstream Arch repos unchanged, CachyOS below Arch, signed Samurai repo,
guided installers and CLI/GUI toolbox. VM validation runs on genorbox1. Site: <https://genortg.github.io/samurai-os/>.

### Releasing the repo
- Bump `pkgrel` of every package whose sources changed; `ci/bump-compiled.sh` for compiled ones
  (they never reproduce bytes). `SAMURAI_PUBLISHED_URL=https://repo.smart-samurai.pl/samurai/x86_64
  ci/build-repo.sh` -> `ci/publish-repo.sh build/repo x86_64` -> `~/samurai-mirror/bin/sync.py`.
- Hand-deployed plasmoids need `pacman -Su --overwrite '/usr/share/plasma/plasmoids/org.samurai.*'`.

## Now (2026-12-06 evening): audit of the unattended work, everything clicked

Genor: two days of unattended work left much untested. Requests + honest state:
`docs/DESKTOP-REQUIREMENTS.md` (section "2026-12-06 audit"). Fixed and clicked on the laptop:
- **Strip**: buttons drew black-on-dark (Qt palette is black in panels) and its menus were
  QtQuick Menus clipped by the 46px panel window, so nothing ever opened. Now own-colour
  buttons + PlasmaExtras (QMenu) menus; new **power menu** (lock, sleep, hibernate when
  logind allows, switch user, log out, restart, shut down).
- **actions.sh**: Plasma 6 ksmserver has `logoutAndReboot`/`logoutAndShutdown` (no
  `reboot`/`shutdown`); KDE's LogoutPrompt draws nothing on 6.8 -> kdialog confirm, then
  ksmserver. New dependency `kdialog`.
- **Taskbar**: S = start menu (it activated the first window); show-desktop = right corner.
- **Every launch runs in its own `app-samurai-*.scope`**: apps started from the desktop
  lived in plasmashell's cgroup and died with it (Steam "didn't open").
- **Gaming** rebuilt for playing: continue-playing hero, cover library (Steam all drives
  + Heroic), one game-mode switch (PowerDevil profile + held GameMode client + sleep/idle
  inhibit, restores the old profile), MangoHud via Steam's env, live GPU/VRAM/CPU.
- **Clock**: ISO week, six fixed rows sized from the space, wide layout, month nav.
- **Widgets**: width/height (settings + drag grip), scroll inside, grid scrolls, zoom
  from the cell to full screen and back; tmux `window-size latest` for the zoomed console.
- **Sandbox**: `open` asks for the project (kdialog), never falls back to an unjailed
  shell; `--new-session` only where `legacy_tiocsti != 0` (it killed every interactive
  tab); check 8/8 with a canary + interactive-tty check.
- QA tools on the laptop: `~/qa/click X Y [left|right|none]`, `~/qa/drag`, `~/qa/shot`
  (absolute uinput tablet `~/qa/absd.py`, run as root). Dev loop: `.tmp/dev-deploy.sh`.
- Open: restart/shut down not executed live; desktop right-click menu + widget header
  buttons are still stock controls (contrast unchecked); Heroic launch unverified (no
  games); wheel over a scrolled Clock changes month.
- Idea logged (Genor asked): shell-script polling -> one Rust backend daemon; QML stays.

## Earlier 2026-12-06
- Desktop = Plasma containment `org.samurai.desktop`; strip + taskbar are panel applets.
  Palette from kdeglobals (`DesktopPalette.qml`, Kirigami.Theme is #000 in a containment).
  Console = QMLTermWidget in tmux. State writes via `code/state.sh`.
- Installed 2026-12-06 on the laptop: samurai-desktop-kde 0.1.0-6 (gaming + sandbox
  widgets), samurai-tools 0.4.0-28, toolbox-gui 0.1.0-11, whatsie 6.2.0-7, chwd 1.25.0-10;
  `pacman -Qkk` clean (71 files). The installed `sandbox.sh check` passes 7/7.
- The ISO v0.0.1.225 predates the gaming/sandbox widgets; the next ISO build picks up
  0.1.0-6 from `build/repo`.
- **ISO release v0.0.1.225** (2026-12-06): online 2,107,064,320 B `e8c313e4...57fdc`;
  offline 8,342,478,848 B `e0a8c316...b34945`, split .001-.005. The offline ISO installed
  behind a dead mirror and booted in QEMU: 8 panes at 1280x800, SURFACE-OK, no Samurai QML
  errors. Release `v0.0.1.225` on GenorTG/samurai-os (8 assets).
- Next: panel/menu polish, SSH manager native tabs, installer UX (disk choices, progress,
  saved defaults), Secure Boot and encrypted-path VM runs.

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
  release).

## Durable product decisions
- Name Samurai OS; Qt6/QML toolbox; Breeze Dark default (Otto/Scratchy optional, licence check first).
- Python versions per-version opt-in; Miniforge; Docker group-vs-rootless at install; AI CLIs opt-in.
- gpu-unlock firmware/modules never published (ADR-0008).

