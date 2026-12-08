# HANDOFF — samurai-os

## Mission
Personal Arch-based distro: upstream Arch repos unchanged, CachyOS below Arch, signed Samurai repo,
guided installers and CLI/GUI toolbox. VM validation runs on genorbox1. Site: <https://genortg.github.io/samurai-os/>.

### Releasing the repo
- Bump `pkgrel` of every package whose sources changed; `ci/bump-compiled.sh` for compiled ones
  (they never reproduce bytes). `SAMURAI_PUBLISHED_URL=https://repo.smart-samurai.pl/samurai/x86_64
  ci/build-repo.sh` -> `ci/publish-repo.sh build/repo x86_64` -> `~/samurai-mirror/bin/sync.py`.
- Hand-deployed plasmoids need `pacman -Su --overwrite '/usr/share/plasma/plasmoids/org.samurai.*'`.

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

