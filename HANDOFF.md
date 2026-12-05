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

## Now (2026-12-04): the dashboard IS the desktop

- `dashboard/plasmoid` is a Plasma **containment** (`org.samurai.desktop`,
  `X-Plasma-ContainmentType: Desktop`), shipped by `samurai-desktop-kde` to
  `/usr/share/plasma/plasmoids/`. Enabling it points the desktop containment at the
  plugin (`~/.config/plasma-org.kde.plasma.desktop-appletsrc` → `[Containments][1] plugin`).
  Backup before switching: `~/appletsrc.before-samurai`.
- Verified live on the test laptop via `~/.cache/samurai-desktop/status.json`:
  `1920x1080`, 6 panes, engine ticks, CPU 41%, GTX 1050, net 380 B/s — i.e. the
  containment instantiated, is full-screen, and its panes receive data.
- Console is a real terminal, not a picture of one: `NativeTerminal.qml` embeds
  **QMLTermWidget** (the emulator behind cool-retro-term), so the widget owns the pty and
  a keystroke is a key event. `Terminal.qml` loads it through a Loader, so a missing
  `qmltermwidget` package costs one pane, never the desktop. `code/console.sh <id>
  [command]` is the program: it runs the session inside `tmux -L samurai-desktop`, which
  keeps work alive across tab close / plasmashell restart, and gives ssh tabs their
  command. Verified live: `echo native-ok` typed with ydotool arrives intact.
  `term.sh`, `ansi.js` and `TerminalView.qml` are gone — the relay and the screen-dump
  renderer were the hack.
  - A Plasma desktop does not hand the keyboard to whatever was clicked: take the press in
    a MouseArea, `forceActiveFocus()` the terminal, then set `mouse.accepted = false` so
    the widget still gets selection and links.
  - `shellProgramArgs` exists on `QMLTermSession` (QStringList) even though the upstream
    example never shows it; without it the only way to pass a session id is a generated
    launcher script.
- Dialogs cannot be QtQuick Controls dialogs. They open their own window, and this item
  lives in the desktop window -- the full-screen always-bottom layer KWin never raises, so
  the dialog is placed *behind* the desktop and the menu item looks dead. `OverlayCard.qml`
  draws the widget chooser and the widget settings inside the scene instead. Verified.
- An ssh tab keeps its session when the connection ends: `console.sh` writes a session
  script (`<command>` then `exec $SHELL`) and runs it with `sh`. The one-liner version
  never worked -- tmux runs that string with the user's login shell, and fish rejects
  POSIX-only `${SHELL:-/bin/sh}`, killing the session instantly. Closing a tab kills its
  session (`console.sh close <id>`), so tabs stop leaking shells.
- SSH pane is a connection manager (add/edit/delete/group/filter/import/probe) opening
  terminal tabs; store `~/.config/samurai/connections.json`.
- Hard-won rules (do not undo):
  - `Qt.btoa(string)` is NOT standard base64 on Qt 6 → all state writes go through
    `code/state.sh write <path> <json>` (JSON as one argument).
  - Qt 6 blocks `file://` XHR without `QML_XHR_ALLOW_FILE_READ=1` →
    `/usr/lib/environment.d/50-samurai-desktop.conf`.
  - Mutating `tmux` calls must redirect all three streams, or the daemon holds the
    Plasma executable engine's pipe and every pane goes silent.
  - The engine is one shared process: never poll it at frame rate.
- Next: `samurai desktop enable|disable|status` subcommand (parse + `updates/samurai-desktop`
  executor, still missing); hide/absorb the panel; installer opt-in; screenshot pass once
  the laptop is unlocked.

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

