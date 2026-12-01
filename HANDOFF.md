# HANDOFF — samurai-os

## Mission
Personal Arch-based distro: upstream Arch repos unchanged, CachyOS below Arch, signed Samurai repo,
guided installers and CLI/GUI toolbox. VM validation runs on genorbox1. Site: <https://genortg.github.io/samurai-os/>.

## Branch `feat/boot-ux` (2026-12-01, unmerged, VM run r2 partial)
From Genor's first laptop test: silent text screen on the live ISO, Next enabled without network.
- Cause (reproduced on the .149 online ISO): `console=ttyS0` last, so copy-to-RAM progress and
  boot status went to the serial port only; the monitor kept one kernel error line.
- Live + installed Plymouth screen (`samurai-branding`, NEW package: publish before an online ISO
  from this branch can install), XKB layout for the passphrase prompt, verbose entries, network
  gate in both installers (the terminal one erased the disk before failing offline).
- VM r2: live splash progress/messages, failed boot screen, verbose entry, installer network gate
  and BIOS boot passed. `test_boot_installed.py` failed after changing vconsole to Polish and
  rebuilding initramfs: the next reboot timed out; screenshot shows systemd emergency mode. The
  timeout was partly a VM harness bug: after the first reboot it leaves QEMU at reboot=reset, while
  the next wait expects shutdown. The test now restores reboot=shutdown before each guest reboot and
  captures screen/OCR, QMP state and guest journal on timeout. Why the Polish boot reached emergency
  mode remains unconfirmed; rerun after the separate net-test gate is cleared.
- VM rerun is gated: `samurai-os-net/.tmp/vm-downloads.log` ends `VM-RC=1` (package count timed
  out at 211/212). Do not acquire `/tmp/samurai-vm.lock` until the parent clears this prerequisite.
- Proven before VM: unit 506 pass; Arch container page render and `tests/gui/network_gate.py`;
  real `plymouthd` theme render; online ISO `build/bux-iso1` built (older than the final theme/XKB
  commits).
- Merge conflicts: `fix/installer-downloads` (samurai-install + ISO copy, AGENTS; keep BOTH the
  pre-erase check and their retry loop) and `feat/upstream-sources` (postinstall, profile-plan,
  samurai-tools pkgrel/sums, VERSION, AGENTS). `vm.py` gets `network()` and their `set_link()`.
- Gaps: Polish passphrase boot unverified; serial-console installed boot, Secure Boot UKIs and real
  hardware/NVIDIA/high-DPI untested. Existing installs get no boot screen; later kernel additions
  can copy `splash` into fallback entries. Publish `samurai-branding` before online installation.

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
- `test_channel` from an old release: `SAMURAI_TEST_ISO=<old online iso>`, `SAMURAI_TEST_CHANNEL=stable`,
  `SAMURAI_TEST_TOOLS_VERSION=<new>`, `SAMURAI_TEST_PROFILE_REF=<old tag>` (download the old ISO from its
  release).

## Durable product decisions
- Name Samurai OS; Qt6/QML toolbox; Breeze Dark default (Otto/Scratchy optional, licence check first).
- Python versions per-version opt-in; Miniforge; Docker group-vs-rootless at install; AI CLIs opt-in.
- gpu-unlock firmware/modules never published (ADR-0008).
