# HANDOFF — samurai-os

## Mission
Personal Arch-based distro: upstream Arch repos unchanged, CachyOS below Arch, signed Samurai repo,
guided installers and CLI/GUI toolbox. VM validation runs on genorbox1. Site: <https://genortg.github.io/samurai-os/>.

## Notes from the merged branches
- `docs/releases/2026-12-02-integration-notes.md` (per branch; open: apps run as a second `pacman -Su`).

## Release v0.0.1.169 (2026-12-03): published
- GitHub release is Latest; 7 assets match local sizes. Test pre-release `v0.0.1.159-test1` deleted.
- Tag is on a commit after the ISO source `7e5f2af` (release records, mirror, build-script changes).
- ISOs kept in `build/rel-{online,offline}-20`. Notes: `docs/releases/2026-12-03-v0.0.1.169-{new,verified}.md`.
- Backup mirror `https://repo.smart-samurai.pl` is live (NPM proxy to `ci/mirror/`, db identical to GitHub).
- Known: Secure Boot setup loses the graphical prompt (unlock after that restart unverified).
- Next: Genor tests the offline ISO on his laptop. `SAMURAI_ISO_FAST=1` is not yet exercised by a build.

## Integrated and published (2026-12-02)
- Merged into `main`: feat/installer-apps, fix/installer-downloads (samurai-fetch), feat/boot-ux,
  feat/disk-options, feat/upstream-sources, plus this session's installer redesign, live package
  progress, apps repair + local catalog, initramfs hook mask and Heroic from CachyOS. Unit suite 771.
  Side branches/worktrees (`samurai-os-*`) still exist: their content is in `main`, delete when sure.
- Published to GitHub: `main` pushed (CI green), repo channels `x86_64-testing` and `x86_64` carry
  `samurai-tools` 0.4.0-22, `samurai-toolbox-gui` 0.1.0-5, `samurai-chwd` 1.25.0-4 and the new
  `samurai-branding`, `samurai-caprine`, `whatsie`, `samurai-upstream`; legacy Proton-GE/Python/
  Miniforge files stay (`ci/legacy-packages.txt`). Guide: `docs/MIRRORS-AND-PUBLISHING.md`.
- NOT done: no new release ISO is published; the new installer pages (disk, boot screen, network gate)
  keep their old look inside the new theme; `docs/releases` has no note for this integration.

## Released (2026-12-01): `v0.0.1.149`, fix release after v0.0.1.113
- Release assets verified (7 files). Kept locally: ISOs in `build/rel-{online,offline}-19`, `build/repo`.
- Merged `test/vm-gaps`, `test/secureboot-gaps`; stable carries `samurai-tools` 0.4.0-21, GUI 0.1.0-4,
  `samurai-gpu-unlock` 2.0.0-2, `samurai-chwd` 1.25.0-3. ISOs built from `f34cb14`.
- Notes and evidence: `docs/releases/2026-11-30-{new,verified,vm-gaps}.md`.
- GitHub answered HTTP 618 on repo downloads during the VM gate; reruns passed.
- Next: retries for downloads; working second mirror (`repo.smart-samurai.pl` fails TLS; Genor to
  decide hosting, GitHub Pages proposed); branch `feat/upstream-sources` (large third-party packages
  from upstream, separate session).

## Released (2026-11-29): Secure Boot and optional gpu-unlock
- GitHub release `v0.0.1.113`: online ISO, offline ISO in 4 parts, signed `SHA256SUMS`; asset
  digests match. Stable and testing carry 23 packages (`samurai-tools` 0.4.0-19, `samurai-toolbox-gui`
  0.1.0-3, `samurai-chwd` 1.25.0-2, new `samurai-gpu-unlock` 2.0.0-1).
- Secure Boot (ADR-0010): firmware boots signed UKIs, no boot menu. `docs/security/secure-boot.md`.
- gpu-unlock (ADR-0008): off by default; toolbox Hardware page or `samurai hw gpu-unlock
  build|enable`. Pins and review: `pkgbuilds/samurai-gpu-unlock/REVIEW.md`.
- Tested / not tested: `docs/releases/2026-11-29-verified.md`.
- Local copies: see the `v0.0.1.149` entry above.
- Website: Pages from `pages.yml` on changes under `site/`; keep its claims true on each release.

## Laptop test 2026-12-03 (v0.0.1.169): fixes on `main`, in no ISO yet
- Choice indicator centred; advanced swap (zram on/off, size, compression, swappiness; graphical and
  profile only, not the terminal wizard); both installers preselect Genor's 12-02 picks (pl, Warsaw,
  2 browsers, py 3.11-3.13, 3 AI CLIs, apps). Offline closure adds ungoogled-chromium, opencode, codex.
- All indicators (choices, disk cards, notices, check and step badges) are vertically centred.
- Install progress fixed against the 12-02 laptop log (stuck "0 of N", stage jumping on optional
  dependency lines). Replay-tested only.
- Samurai SDDM theme + desktop/lock wallpaper in `samurai-settings-kde` 0.1.0-3 (needs repo publish
  before the next ISO). Greeter test mode only; no real login, lock screen or first-login VM run.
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
- `test_channel` from an old release: `SAMURAI_TEST_ISO=<old online iso>`, `SAMURAI_TEST_CHANNEL=stable`,
  `SAMURAI_TEST_TOOLS_VERSION=<new>`, `SAMURAI_TEST_PROFILE_REF=<old tag>` (download the old ISO from its
  release).

## Durable product decisions
- Name Samurai OS; Qt6/QML toolbox; Breeze Dark default (Otto/Scratchy optional, licence check first).
- Python versions per-version opt-in; Miniforge; Docker group-vs-rootless at install; AI CLIs opt-in.
- gpu-unlock firmware/modules never published (ADR-0008).
