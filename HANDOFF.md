# HANDOFF — samurai-os

## Mission
Personal Arch-based distro: upstream Arch repos unchanged, CachyOS below Arch, signed Samurai repo,
guided installers and CLI/GUI toolbox. VM validation runs on genorbox1. Site: <https://genortg.github.io/samurai-os/>.

## Branch test/vm-gaps (2026-11-30, not merged, not published)
- Results and findings: `docs/releases/2026-11-30-vm-gaps.md`. Fixed: `--noconfirm` acknowledged
  manual-intervention news (GUI and any non-terminal run); toolbox called every Limine install "GRUB"
  on the gpu-unlock card; gpu-unlock build "succeeded" with no module without headers; systemd-boot
  default left on a removed entry; keyring repair left a root gpg-agent; dead `nl.cachyos.org`.
- Release together: `samurai-tools` 0.4.0-20, `samurai-toolbox-gui` 0.1.0-4, `samurai-gpu-unlock`
  2.0.0-2 (the new GUI needs the new tools' `boot_readable`). `test/secureboot-gaps` also touches
  `updates/` (rescue, snap): resolve pkgrel and rerun the samurai-tools checksums after merging both.
- Rerun: `tests/vm/test_{boot_loaders,keyboard,toolbox_actions,gpu_unlock}.py` (docstrings name the
  variables; parallel runs need distinct `SAMURAI_VM_MIRROR_PORT` and `SAMURAI_VM_RUN_ID`),
  `tests/hw/gpu-unlock-e2e.sh <pkg dir>`.

## Branch feat/secure-boot (2026-11-29, released as v0.0.1.113)
- `samurai security secureboot` (ADR-0010, `docs/security/secure-boot.md`): firmware starts signed UKIs
  itself, **no boot manager** (systemd-stub merges a loader's initrd). `samurai-tools` 0.4.0-19,
  `samurai-toolbox-gui` 0.1.0-3 (card on Kernels & boot). `diag info` boot line fixed.
- Test: `SAMURAI_TEST_SB_PKGS=<ci/build-pkgs.sh dir> SAMURAI_TEST_ISO=<iso> pytest -q -s
  tests/vm/test_secureboot.py` under the VM lock (builds docker image `samurai-sb-fw` once).
- 2026-11-29 results (commit `5bff771`): `test_secureboot` passed (18m46s, online install from the
  v0.0.1.101 ISO), `ci/test-gui.sh`, fmt/clippy/cargo test, 450 unit tests (3 skipped) passed.
  `ci/build-repo.sh` fails on the unchanged `samurai-chwd` (differs from the published 1.25.0-1: bump
  its pkgrel at release); with the published-file check pointed elsewhere it builds all 22.
- Release needs: repo first (new package depends: sbctl, sbsigntools, systemd-ukify, efibootmgr),
  then an ISO from this code (older live ISOs' `rescue bootloader` does not know the chain; the offline
  ISO closure was not built or tested with the new depends).
- Not covered: real firmware, CachyOS/zen/NVIDIA-sized images, offline ISO, TPM PCR 7 with Secure Boot,
  other boot loaders, snapshot boot entries (do not exist), panic of a validly signed image.
- Merge: `feat/gpu-unlock` may also bump `samurai-tools` / GUI pkgrel; resolve and rerun
  `ci/update-pkg-sums.py` + sums of `samurai-tools` (tests/unit/test_installer_apps.py).

## Released (2026-11-29): Secure Boot and optional gpu-unlock
- GitHub release `v0.0.1.113` (latest): online ISO, offline ISO in 4 parts, signed `SHA256SUMS`; asset
  digests match. Stable and testing carry 23 packages (`samurai-tools` 0.4.0-19, `samurai-toolbox-gui`
  0.1.0-3, `samurai-chwd` 1.25.0-2, new `samurai-gpu-unlock` 2.0.0-1).
- Secure Boot (ADR-0010): firmware boots signed UKIs, no boot menu. `docs/security/secure-boot.md`.
- gpu-unlock (ADR-0008): off by default; toolbox Hardware page or `samurai hw gpu-unlock
  build|enable`. Pins and review: `pkgbuilds/samurai-gpu-unlock/REVIEW.md`.
- Tested / not tested: `docs/releases/2026-11-29-verified.md`.
- Local copies: `build/rel-online-18` (released online ISO), `build/repo` (published packages).
  `repo.smart-samurai.pl` fallback mirror: not checked/synced.
- Website: Pages from `pages.yml` on changes under `site/`; keep its claims true on each release.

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
