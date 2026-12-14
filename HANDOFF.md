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

## 2026-12-14: per-part selection for everything (not released; branch merge-migrate)
- `Item.parts` (`model.rs` Part: entry/label/group/bytes/note) + `migrate/parts.rs`: every item opens into
  separately tickable pieces. dotfiles per ~/.config|~/.local/share folder; browsers per profile; chat apps one
  item per app (`apps.chat-*`, Copy); CLI tools one item per source (`apps.cli-*`, Keep); Steam libraries +
  games; ComfyUI folder/venv/config/models/nodes/service; user+system units, timers, drop-ins, *.wants links;
  new items fonts/themes/autostart/cron; libvirt, containers, flatpak, NetworkManager connections, ssh/gpg files.
- Omit semantics (docs/MIGRATION.md "Entry and part selection"): path keys of apps.*/services.*/home.* are ONE
  namespace (`bundle::omitted`); Keep items: files never move, an unticked piece is left out of the plan and
  named in the import report (`left_out_note`); home.base-overrides stays advice-only (home kept whole).
- GUI: parts rows with label+size+note, group ticks, "N of M kept", rows below an unticked folder greyed.
- Verified: fmt/clippy clean, 315 samurai-core tests (9 new), pytest tests/unit 882 passed, real scan + shots in an
  Arch container (~/.openclaw/workspace/samurai-shots/mig-fine/), .run `build/mig-fine/samurai-migrate-0.1.0-7-*.run`
  (pkgrel 7, unpublished). NOT VM-tested end to end (install with omit list); no ISO/repo build, no release.
- Gaps: no per-file view inside a part (a model folder is one part); `.ssh`/`.gnupg` parent dirs of a per-file copy
  get 0755 from make_parents (files keep modes); cron spool needs a root scan; Steam game ticks only change the
  plan/report (libraries are what get registered).

## 2026-12-11: entry-level ticks + conflict check (47188fc, not released)
- `migrate/conflicts.rs`: path/unit rules by area, levels conflict/base (left out by default) / review (kept,
  flagged); item JSON `flags`; `scan` "Possible conflicts" section. Omit keys `<item>:<entry>` flow answers
  `[items].omit` -> CLI `--omit/--keep-entry` -> manifest -> import; both installer copies pass `--omit`.
- GUI conflict card, per-item "N of M kept", area ticks; `--open-entries` = screenshot hook.

## 2026-12-10: released (Genor's OK) + bench laptop verified (condensed)
- Full repo build, stable (68) + testing (72) published, mirror synced (desktop-kde 0.1.0-20, samurai-migrate
  0.1.0-5, toolbox-gui 0.1.0-33); release v0.0.1.326 app tarball 0.1.0-5 (sha256 647e4c62…1188), SHA256SUMS re-signed.
- Bench laptop upgraded (desktop-kde 0.1.0-20, tools 0.4.0-53); console mouse fix verified with real input
  (tab client reattach d8aed0a, tmux `mouse on` 9e92d0f; wheel/htop ok, vim untested: not installed there).
  Shots ~/.openclaw/workspace/samurai-shots/s1210/. pacman -Qkk: no samurai package altered.

## Bench laptop
- bench laptop: idle dim/screen-off/auto-suspend/auto-lock OFF on purpose (Genor 2026-12-09, powerdevilrc + kscreenlockerrc, backups *.bak-bench-20261209). Not a QA leftover: never revert.

## 2026-12-09: release v0.0.1.326 (migration mode) + 12-08 app work (condensed)
- <https://github.com/GenorTG/samurai-os/releases/tag/v0.0.1.326> (later app tarball 0.1.0-5). Samurai Migrate app
  (`toolbox/gui/migrate/`, `ci/build-migrate-app.sh`, tarball released with `ci/release-iso.sh --app`), installer
  migration screen (`--preview-json` / `--confirm-host`), `leftover.rs` ("nothing left behind"), VM tests
  `test_migrate_installer_gui`, `test_migrate_app` (AT-SPI presses, `tests/vm/atspi_press.py`), docs/MIGRATION.md,
  STEALTH-DRAGON-TEST.md. Known: live ISO poweroff can hang >180 s; a lost NVRAM entry falls back to Garuda GRUB.
- Click audit on the laptop (12-08): dead start-menu/settings buttons fixed (desktop-kde 0.1.0-17+), table in
  docs/qa/desktop-widgets. Lid-close sleep on the laptop still unverified.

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

