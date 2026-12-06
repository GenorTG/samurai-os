# HANDOFF — samurai-os

## Mission
Personal Arch-based distro: upstream Arch repos unchanged, CachyOS below Arch, signed Samurai repo,
guided installers and CLI/GUI toolbox. VM validation runs on genorbox1. Site: <https://genortg.github.io/samurai-os/>.

### Releasing the repo (learned the hard way, 2026-12-05)

`ci/build-repo.sh` builds everything in a container and refuses to publish a version whose
bytes differ from the one already on the release. That is correct, but it fails at the END
of a ten-minute build, one package per run. Before starting a release:

- bump `pkgrel` for every package whose sources changed since the published set (the
  release's asset list names the published versions);
- bump it for **compiled** packages unconditionally (`whatsie`, `samurai-wine`,
  `samurai-tools`, `samurai-chwd`): a rebuilt binary never matches the published bytes;
- the container copies each `pkgbuilds/<pkg>` into `/build` and mounts the repo read-only
  at `/src`, so a PKGBUILD cannot reach `$startdir/../../dashboard` — resolve the tree
  (`[ -d "$startdir/../.." ] || /src`) or stage it in `ci/build-packages.sh`, and every
  name in `samurai-tools`' `source=()` must be staged there too.

### Releasing, continued (2026-12-05, second release)

- Compiled packages never reproduce their bytes; `ci/bump-compiled.sh` moves their pkgrel
  (samurai-tools, samurai-chwd, samurai-toolbox-gui, whatsie) and `--check` says whether a
  release needs it. Every other collision this session was a package whose sources changed
  without a bump.
- GitHub's release assets stall on a big download (samurai-miniforge sat at 4 KB for 15
  minutes). The mirror serves the same file instantly, so a release build can point
  `SAMURAI_PUBLISHED_URL=https://repo.smart-samurai.pl/samurai/x86_64`.
- Upgrading a machine that was ever deployed by hand needs
  `pacman -Su --overwrite '/usr/share/plasma/plasmoids/org.samurai.*'`: those copied files
  are not owned by any package, and pacman refuses to overwrite unowned files.
- Released set 2026-12-05b: samurai-tools 0.4.0-25, samurai-desktop-kde 0.1.0-3,
  samurai-toolbox-gui 0.1.0-8, samurai-chwd 1.25.0-7, whatsie 6.2.0-4. The laptop runs it
  and every plasmoid file is owned by the package.

## Released (2026-12-05)

`[samurai]` repo published to `GenorTG/samurai-repo` tag `x86_64`: 27 packages, db + files
signed, all verified. The test laptop upgraded with `pacman -Su` and now runs
samurai-tools 0.4.0-24, samurai-desktop-kde 0.1.0-2, samurai-desktop-base 0.1.0-2,
samurai-toolbox-gui 0.1.0-7, qmltermwidget 2.0.0.git1-1 from the repo -- the dev copies in
`~/.local/share/plasma/plasmoids` and `~/.local/lib/qt6/qml` are gone, so what runs is what
the package ships. Verified after the switch: the console opens and
`echo packaged-ok` typed into it arrives intact.

## Now (2026-12-06): widgets, a KDE-scheme palette, and an updater that runs

- The desktop is a Plasma **containment** (`org.samurai.desktop`); `samurai desktop
  enable|disable|status` works and status prints shell pid, surface size and the pane list.
- New widgets: **Search** (`code/search.sh`: installed .desktop entries + desktop actions,
  launched through gtk-launch), **Services** (`code/services.sh`: `systemctl --user`
  directly; system units are listed unprivileged and changed through `pkexec`, so polkit
  asks for the password and the desktop never sees it), **AI tool** (one widget per
  installed CLI, list from `code/ai.sh`, so a toolbox install adds its widget), and Logs
  categories (`code/logs.sh`: system, services, user, boot, desktop, security, packages,
  docker, python, AI - each offered only when the machine can produce it).
- **Gaming** (`code/gaming.sh`): Steam libraries are parsed from libraryfolders.vdf
  (second drives included), launch goes through gamemoderun/mangohud when the switches are
  on, and the power chip is a real `powerprofilesctl` toggle. The laptop has Steam but no
  library yet, so the empty state is what was seen live; parsing was verified with a
  fixture (Portal 2 across a second library, redistributables skipped, appid validated).
- **Sandbox** (`code/sandbox.sh` + `SandboxPane`, console `+` menu, AI "Sandbox" button):
  bubblewrap jail with a private empty home, only the project mounted, no session bus and
  no real `~/.ssh`/`~/.config`; the offline profile has no network; review is read-only.
  `sandbox.sh check` is the proof and passed all six checks on the laptop (home hidden,
  system readable, project writable, network on/off, project read-only).
- Colours: `DesktopPalette.qml` + `code/theme.sh`. **Kirigami.Theme and Platform.Theme both
  resolve to #000000 inside a containment** (verified in the live shell), so the palette
  reads `kdeglobals` and refreshes every 30 s; a light-scheme change was captured. A
  component named `Palette` is a trap: QtQuick already exports one.
- Grid: three columns; a short row grows its last widget to fill, and rows get height by
  weight (search/console/services/clock/AI = 2). A stale request file is primed away at
  startup or the desktop enters arrange mode on login.
- Console remains QMLTermWidget (real pty inside tmux). Focus rule: MouseArea takes the
  press, `forceActiveFocus()`, then `mouse.accepted = false`. Dialogs stay in-scene
  `OverlayCard`s (a Qt dialog opens behind the desktop). State writes go through
  `code/state.sh`; `file://` XHR needs `QML_XHR_ALLOW_FILE_READ=1`; tmux calls redirect all
  three streams; the executable engine is shared and must never be polled at frame rate.
- Updater fixes in this release: the notifier unit no longer uses mount/user-namespace
  hardening (pacman's alpm DownloadUser cannot be mapped there, so `checkupdates` failed
  with EINVAL and the desktop said "up to date" with 65 updates pending); the demo
  intervention is gone; update logs are 0644; `samurai snap list` exits 4 for non-root; the
  unowned /usr/local/bin copies are migrated away only when disowned and digest/header match.
- The toolbox rail is branded and follows the scheme (built and grabbed on the laptop).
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

## Earlier releases (docs/releases/)
- v0.0.1.169 (2026-12-03) published; v0.0.1.149 (12-01) installer integration; v0.0.1.113 (11-29)
  Secure Boot (ADR-0010) + optional gpu-unlock (ADR-0008). Secure Boot unlock after the graphical
  prompt restart is still unverified.

## Released (2026-11-29): `v0.0.1.113`
- Secure Boot (ADR-0010, `docs/security/secure-boot.md`) and optional gpu-unlock (ADR-0008, off by
  default). Tested / not tested: `docs/releases/2026-11-29-verified.md`.

## Laptop test 2026-12-03 (v0.0.1.169): installed and in use. Fixes on `main`, installer ones in no ISO
- Rule (Genor): errors found on the installed system are fixed AND shipped as package updates.
- `settings-kde` 0.1.0-5: login theme actually applies (`zz-samurai.conf`; greeter stays on X11),
  global theme + colour scheme + splash, one-time switch for existing users; 0.1.0-6 asks before
  changing the wallpaper. Not run on real hardware/VM.
- Published to stable: terminal greeting/prompt/colours (`settings-shell` 0.1.0-2, `settings-kde` 0.1.0-4).
- Choice indicator centred; advanced swap (zram on/off, size, compression, swappiness; graphical and
  profile only, not the terminal wizard); both installers preselect Genor's 12-02 picks (pl, Warsaw,
  2 browsers, py 3.11-3.13, 3 AI CLIs, apps). Offline closure adds ungoogled-chromium, opencode, codex.
- All indicators (choices, disk cards, notices, check and step badges) are vertically centred.
- Install progress fixed against the 12-02 laptop log (stuck "0 of N", stage jumping on optional
  dependency lines). Replay-tested only.
- Samurai SDDM theme + desktop/lock wallpaper in `samurai-settings-kde` 0.1.0-3 (published to testing +
  stable 2026-12-03 with `samurai-tools` 0.4.0-23, GUI 0.1.0-6, chwd 1.25.0-5, whatsie 6.2.0-2). Greeter test mode only; no real login, lock screen or first-login VM run.
- Not run: VM GUI/attended tests, ISO build, GUI render of the new swap fields. More findings coming.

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

2. Installer: Expert mode, geo-IP, size estimate, chwd step, translations,
   NVIDIA live entry. Defaults: Plymouth/branding.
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

