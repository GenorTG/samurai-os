# HANDOFF — samurai-os

## Mission
Personal Arch-based distro: upstream Arch repos unchanged, CachyOS below Arch, signed Samurai repo,
guided installers and CLI/GUI toolbox. VM validation runs on genorbox1. Site: <https://genortg.github.io/samurai-os/>.

### Releasing the repo
- Bump `pkgrel` of every package whose sources changed; `ci/bump-compiled.sh` for compiled ones
  (they never reproduce bytes). `SAMURAI_PUBLISHED_URL=https://repo.smart-samurai.pl/samurai/x86_64
  ci/build-repo.sh` -> `ci/publish-repo.sh build/repo x86_64` (and `x86_64-testing`) ->
  `python3 ~/samurai-mirror/bin/sync.py --keyring ~/samurai-mirror/bin/build-key.txt ~/samurai-mirror/www`.
- Bench laptop: `ssh -i ~/.ssh/samurai-laptop samurai@100.94.186.122` (fish; wrap in `bash -c`). sudo needs
  the password (not stored anywhere): root steps wait for Genor. Repeated failed logins get the IP cut briefly.
- Hand-deployed plasmoids need `pacman -Su --overwrite '/usr/share/plasma/plasmoids/org.samurai.*'`.

## 2026-12-11: migrate entry-level ticks + conflict check (not released)
- `migrate/conflicts.rs`: path/unit rules by area (audio, display, gpu, network, boot, systemd, power,
  firewall, distro, shell, security), levels conflict/base (left out by default) and review (kept, flagged).
  Item JSON carries `flags`; `scan` text has a "Possible conflicts" section; `home.base-overrides` info item.
- Omit keys `<item>:<entry>` flow answers `[items].omit` -> CLI `--omit/--keep-entry` -> manifest -> import
  (units dropped from enable list too). Both installer copies pass `[items].omit` as repeated `--omit`.
- GUI: conflict check card (one row per area + all flagged entries), per-item "N of M kept", accordion
  per-entry ticks grouped by area with tri-state area tick. `--open-entries` = screenshot hook.
- Verified: 306 samurai-core tests, clippy clean, real scan in an Arch container, shots in
  ~/.openclaw/workspace/samurai-shots/mig-groups/. Test .run: build/mig-groups/ (pkgrel 6 unpublished; bump
  pkgrel before a release). Not yet VM-tested end to end (install with omit list): next step.

## 2026-12-10: released (Genor's OK) + bench laptop verified
- Full repo build EXIT=0, published stable (68) + testing (72), mirror synced: desktop-kde 0.1.0-20,
  samurai-migrate 0.1.0-5 (a11y name), toolbox-gui 0.1.0-33, whatsie 6.2.0-27, compiled bumps.
- Release v0.0.1.326: app tarball now 0.1.0-5 (sha256 647e4c62…1188), SHA256SUMS re-signed, old asset deleted.
- Bench laptop upgraded (pacman -Syu --overwrite plasmoids, RC=0): desktop-kde 0.1.0-20, tools 0.4.0-53;
  plasmashell restarted, no QML errors; no-idle settings intact (AutoSuspendAction=0, Autolock=false).
- Console checks with real input (ydotool + KWin cursorPos feedback; ydotool rel moves are accelerated):
  wheel-up -> tmux copy-mode scroll=20; killed tab client 401260 -> reattached 402601 within 0.5 s, wheel
  works after; htop sets mouse_any_flag=1 and gets clicks; 0 `^[[` lines in 300 lines of scrollback.
  Shots: ~/.openclaw/workspace/samurai-shots/s1210/. vim/vi/nvim are not installed on the laptop: untested.
- pacman -Qkk: no samurai package altered; only Arch noise (/boot perms, os-release, vlc plugins.dat, edited /etc backups).

## Console mouse fix (2026-12-09): released + laptop-verified 2026-12-10
- Cause seen on the laptop: the Local tab's tmux client was dead (no process on its pty, `tmux list-clients`
  empty). NativeTerminal.qml only set started=false onFinished, so the widget stayed in the client's
  alternate screen with no reader: the wheel became Up/Down keys and the idle tty echoed `^[[A^[[B`.
  Fix d8aed0a: reattach on finish (400 ms, max 3 within 10 s). Also 9e92d0f: tmux `mouse on` + DECSET resets.
- Release (needs OK, AGENTS ad859c1): full `ci/build-repo.sh` (compiled bumps 63f484b, ~25 min) ->
  publish -> sync; laptop `pacman -Syu` (desktop-kde 0.1.0-20), restart plasmashell, kill the tab's tmux
  client and check it reattaches; wheel/htop/vim checks; `pacman -Qkk`. Stopped build left no partial packages.

## Bench laptop
- bench laptop: idle dim/screen-off/auto-suspend/auto-lock OFF on purpose (Genor 2026-12-09, powerdevilrc + kscreenlockerrc, backups *.bak-bench-20261209). Not a QA leftover: never revert.

## 2026-12-09: release v0.0.1.326 complete (migration mode)
- <https://github.com/GenorTG/samurai-os/releases/tag/v0.0.1.326>, latest, 9 assets verified, SHA256SUMS signed.
  Online `64486c77…1057`, offline (5 parts) `469817da…48f0`, app tarball 0.1.0-3 `d1d8f1a5…4290`.
- Smoke: release online ISO's own installer, cancel at the migration screen: images identical.
- App click-through VM run 20 PASSED through stick writing (`MIGRATE-APP-OK`), with an unsigned
  samurai-migrate built from main (Accessible.name on the ISO field, 5c0fb81).
- Published samurai-migrate 0.1.0-4 does NOT contain the a11y name (another session's build; run 18
  proved it). Waiting for Genor's OK (heavy-build rule): full `ci/build-repo.sh` with
  `ci/bump-compiled.sh`, publish + mirror sync, then `ci/build-migrate-app.sh` and swap the release
  tarball (rerun release-iso from `git worktree add <dir> v0.0.1.326`, delete the old asset). Cosmetic
  for users: the field only lacked a screen-reader name.
- STEALTH-DRAGON-TEST.md names v0.0.1.326 assets + sha256.

## PAUSED 2026-12-08 ~16:20 (Genor needs the CPU): exact resume point
Done this session (main, pushed):
- Fix: install-time leftover scan used `pacman --root X -Ql` (paths come out `X/...`): every old-root
  file looked unowned, `/opt/<app>` state never carried. Now `--dbpath` only (leftover.rs).
- Fix: GUI `answers` (runs as user, rescans) dropped root-only items after "Scan as administrator";
  MigratePage now `--add`s every chosen item after an admin scan.
- Published stable + testing + mirror synced: samurai-tools 0.4.0-51, samurai-migrate 0.1.0-3,
  toolbox-gui 0.1.0-31, chwd 28, desktopd 11, chess 15, stockfish 14, passkeys 9, whatsie 25.
- Tarball: `build/mig-app/samurai-migrate-0.1.0-3-x86_64.tar.gz` (sha256 d1d8f1a5…4290).
- Installer GUI confirm PASSED (`.tmp/mig/vm-confirm-16.log`: leftover.opt.fixture-app copied,
  blob.bin 64 MiB 0 exclusive (reflink), OLD-DATA-OK, BACK-DATA-OK, ROLLBACK-OK,
  MIGRATE-GUI-CONFIRM-OK, 1 passed in 26:37) with static `.tmp/samurai-static-fix`.
- App click-through: KWin on the Garuda fixture ignores the QEMU tablet (gotcha); the test now
  presses via AT-SPI (`tests/vm/atspi_press.py`). Run 15 reached Save (exposed the answers bug),
  run 16 passed Save + answers asserts then died on a deleted ISO; run 17 = last state, see
  `.tmp/mig/vm-app-17.log`.
Next, in order:
1. Run 17 passed scan(admin)/items/packages/Your KDE/left-behind/Save/answers asserts, then
   failed at the ISO path field: its AT-SPI name is '' (role `text`), not the placeholder. Fix:
   `Accessible.name: "Path of a verified image"` on the `isoPath` TextField in MigratePage.qml
   (a real a11y gain; needs migrate/toolbox-gui pkgrel bump + republish) or, test-only, focus the
   empty-named `text` node. Then rerun `rm -f .vm/mig-app-migrate-app-VARS.fd;
   SAMURAI_TEST_MIGRATE_ISO=$(ls $PWD/build/iso-merge-online/*.iso) TESTS=app RUN_SUFFIX=-18 bash .tmp/mig/vm.sh`.
   Shots: ~/.openclaw/workspace/samurai-shots/toolbox/mig-app-migrate-app-*.png.
2. ISOs: `build/iso-rel-online/work` is root-owned (left by a killed build): remove with
   `docker run --rm -v $PWD/build:/b archlinux rm -rf /b/iso-rel-online /b/iso-rel-offline`, then
   `bash .tmp/mig/isos.sh` (online then offline, ~25+40 min, background exec).
3. `ci/release-iso.sh <online.iso> <offline.iso> --app build/mig-app/samurai-migrate-0.1.0-3-x86_64.tar.gz --sign --publish`
   -> release URL + sha256.
4. docs/migration/STEALTH-DRAGON-TEST.md GUI route: put the released tag URLs + sha256 in.

## Now (2026-12-08 pm): visual migration — Samurai Migrate app + installer migration screen
- Pushed to main (4af420b+). Repo published stable + testing: samurai-tools 0.4.0-49,
  samurai-toolbox-gui 0.1.0-30, **samurai-migrate 0.1.0-2** (new), compiled bumps (chwd 27,
  desktopd 10, chess 14, stockfish 13, passkeys 8, whatsie 24). Mirror synced.
- Samurai Migrate (`toolbox/gui/migrate/`, `-DSAMURAI_APP=migrate`): MigratePage as a 9-step
  wizard (scan → items → per-package → desktop/encryption → "what will NOT come over" → save →
  fetch+verify → stick → done). Package: Qt6/Kirigami only + static musl `samurai` and
  `migrate-helper` (migrate-* verbs only, CLI beside itself) in /usr/lib/samurai-migrate, own
  polkit policy. Tarball: `ci/build-migrate-app.sh` (no AppImage, reason in the script),
  released with `ci/release-iso.sh --app`. Root launch finds the user's Wayland/X11 session.
- Rust: `leftover.rs` ("nothing left behind": unowned old-root files grouped per service/app,
  reflink copy at install), `superseded_by_samurai` (GRUB, garuda/zen kernels, snapper-support,
  ufw dropped), skipped docker/podman/libvirt drop their packages + /var/lib data.
- Installer: `samurai-install --preview-json` / `--confirm-host`, helper requests
  `{"migrate":"preview"|"run"}`, `qml/pages/Migrate.qml`. Disk planner probe mounts that are
  busy in the live session are retried then lazily detached (found by the VM test).
- VM: test_migrate_installer_gui cancel PASSED (qemu-img compare: identical); confirm: see
  release notes / report. test_migrate_app: tarball user+root and clean package install pass;
  the click-through stalls because the pointer never reaches KWin on the Garuda fixture
  (diagnostics added; open). Fixture v4 = Plasma + leftover state.
- Docs: docs/MIGRATION.md (app, leftover, installer screen), STEALTH-DRAGON-TEST.md (GUI route),
  stealth-dragon-inventory.md (real leftover scan + acceptance coverage table).
- Known: live ISO poweroff can hang >180 s after the GUI (test pulls the plug); a lost NVRAM
  entry still falls back to Garuda's GRUB on the old ESP (`grub rescue`).

## 2026-12-08: click audit on the laptop, desktop-kde 0.1.0-17 + passkeys 0.1.0-6
- Dead buttons fixed: whole start menu (actions.sh missing for the taskbar), System settings,
  Switch user (Plasma 6.8), Hibernate visibility, strip clock; passkey notifications never expired.
  Table: docs/qa/desktop-widgets section 2026-12-08. Pending: lid close -> sleep: laptop unreachable at 09:2x (tailscale no reply, likely asleep);
  hand-test or re-run the logind/PowerDevil config + journal check when it is back.

## 2026-12-07, branch `migrate` (merged): migration chain, prep wizard, Your KDE
- Chain VM `test_migrate_chain.py` (Garuda fixture -> static samurai -> stick -> `--migrate auto`
  -> Samurai + Your KDE -> rollback); `samurai-session` (settings-kde 0.1.0-7); OpenSnitch +
  firewalld coexist. Toolbox wizard VM: `test_migrate_wizard.py` (on Samurai).

## History
- 2026-12-06/07: ISO v0.0.1.272, desktopd 0.6.0, sleep masks were a QA helper, default browser +
  passkeys released (git log, docs/qa/desktop-widgets).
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

