# HANDOFF — samurai-os

## Mission
Personal Arch-based distro: upstream Arch repos unchanged, CachyOS below Arch, signed Samurai repo,
guided installers and CLI/GUI toolbox. VM validation runs on genorbox1. Site: <https://genortg.github.io/samurai-os/>.

### Releasing the repo
- Bump `pkgrel` of every package whose sources changed; `ci/bump-compiled.sh` for compiled ones
  (they never reproduce bytes). `SAMURAI_PUBLISHED_URL=https://repo.smart-samurai.pl/samurai/x86_64
  ci/build-repo.sh` -> `ci/publish-repo.sh build/repo x86_64` -> `~/samurai-mirror/bin/sync.py`.
- Hand-deployed plasmoids need `pacman -Su --overwrite '/usr/share/plasma/plasmoids/org.samurai.*'`.

## Now (2026-12-08): local branch `merge-migrate` = origin/main + migrate, NOT pushed/published
- Merge e27e950 (VERSION .302/.303): pkgrels tools 0.4.0-46, desktop-kde 0.1.0-18 (both sides
  changed: max+1), settings-kde 0.1.0-7, toolbox-gui 0.1.0-27 (migrate changed sources unbumped).
  Unit 862 passed/4 skipped; cargo fmt/clippy/test clean (294+15+1). Packages (unsigned):
  `build/localpkgs`. ISOs (release xz): `build/iso-merge-online` (sha `ae6ab11d…`),
  `build/iso-merge-offline` (local pkgs baked, 7.8 GB, sha `821d1671…`).
- VM gates passed: test_migrate_chain (online ISO, 24 min, YOUR-KDE/OLD-DATA/BACK-DATA/ROLLBACK OK,
  is-system-running = running x4), test_defaults, test_suspend (2nd run after a qga harness fix:
  `guest-exec-status` error replies now raise RuntimeError so post-resume reconnects retry).
- Static musl `samurai`: `.tmp/samurai-static-merge` sha256 `eaabdf4f…b4b2`.
  Garuda no-install test: `docs/migration/STEALTH-DRAGON-TEST.md` (CLI route; the GUI route
  needs the packages installed: fixed /usr paths + polkit policy).
- Held for Genor: push branch/main, build-repo (signed) + publish + mirror sync, signed ISO
  release, binary upload, stealth-dragon test. Online installs get tools -46 only after publish.

## 2026-12-08: click audit on the laptop, desktop-kde 0.1.0-17 + passkeys 0.1.0-6
- Dead buttons fixed: whole start menu (actions.sh missing for the taskbar), System settings,
  Switch user (Plasma 6.8), Hibernate visibility, strip clock; passkey notifications never expired.
  Table: docs/qa/desktop-widgets section 2026-12-08. Pending: lid close -> sleep: laptop unreachable at 09:2x (tailscale no reply, likely asleep);
  hand-test or re-run the logind/PowerDevil config + journal check when it is back.

## 2026-12-07: sleep masks were our QA helper; default browser + passkeys released
- Laptop masks came from `/tmp/nosleep.sh` (QA), not the installer; reverted. Guard: test_suspend.
- Browser choice + `samurai browser`, `samurai-passkeys`; pending: physical key, phone scan.

## 2026-12-07, branch `migrate` (merged above): migration chain, prep wizard, Your KDE
- Chain VM `tests/vm/test_migrate_chain.py` (fixture `migrate_garuda.py` v3; runner pattern
  `.tmp/merge/chain/run.sh` under `systemd-run --user`): Garuda VM -> static samurai scan/answers ->
  stick -> `samurai-install --migrate auto` -> Samurai + Your KDE -> rollback. Product bugs fixed on
  the way: import order (packages before /etc), installer binds /dev /proc /sys /run around import,
  rollback keeps consumed fstab devices commented. OpenSnitch + firewalld coexist.
- Prep wizard: toolbox page "Move to Samurai" (`MigratePage.qml`) over the CLI; helper verbs
  `migrate-scan`, `migrate-usb`; GUI click-through `tests/vm/test_migrate_wizard.py` (on Samurai).
- Your KDE: `samurai-session` (settings-kde 0.1.0-7), two login entries, per-session desktop files.
- Risk: with NVRAM entries lost, a migrated Garuda disk's fallback `EFI/BOOT/BOOTX64.EFI` is still
  Garuda's GRUB looking for `/@` -> `grub rescue` (Samurai's ESP is new).

## Earlier (2026-12-06/07, main)
- ISO v0.0.1.272 (Secure Boot splash fix), desktopd 0.6.0 (ssh tab folders, local shells,
  pin, switcher); laptop packages current, controlled reboot waits for Genor. Details:
  `git log`, `docs/qa/desktop-widgets`, `docs/DESKTOP-REQUIREMENTS.md`.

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

