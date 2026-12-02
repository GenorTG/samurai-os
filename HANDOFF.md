# HANDOFF — samurai-os

## Mission
Personal Arch-based distro: upstream Arch repos unchanged, CachyOS below Arch, signed Samurai repo,
guided installers and CLI/GUI toolbox. VM validation runs on genorbox1. Site: <https://genortg.github.io/samurai-os/>.

## Unreleased (2026-12-02): installer redesign + fixes (committed, not published)
- Graphical installer restyled: `components/Theme.qml` tokens, grouped step sidebar with ticks, card
  choices (whole row is a button, `Recommended`/`Default` badges), summary cards with "Change" links,
  collapsible log. Tab order kept (`tests/gui/drive_keyboard.py` OK); the VM GUI test is NOT rerun.
- Applications list no longer repeats Docker/Ollama (`engine.WIZARD_OWNED_APPS`); `vesktop` added
  (chaotic, communication); `samurai-tools` pkgrel 22 (catalog changed) — needs repo publish + new ISO.
- Install page shows pacman download/install progress (`progress.py`: bytes, package counts, current
  package, bar moves inside a stage) and "no output for N s" after 20 s. Real pacman output in the
  live ISO is unverified: needs one VM install.
- `samurai apps repair` (CLI + toolbox Repair… button, verbs `apps-repair`/`apps-reinstall`) and local
  catalog files `/etc/samurai/catalog.d/*.toml`; guide `docs/APPS-CATALOG.md`. Unit-tested only; no VM run.
- Laptop install log (2026-12-02): everything installed, then `cryptsetup close samurai-root` said "still in
  use" after `umount -R` and aborted a finished install. Fixed: retry + `--deferred`, DONE still logged
  (cause of the busy mapping not found: log now records holders/users on the next occurrence). Initramfs
  was built 6x (base, package set, apps transactions + postinstall); pacman's hook is now masked until
  postinstall's explicit build (now 4 builds: base transaction + postinstall; the base transaction must keep
  the hook, it creates presets + vmlinuz; pacstrap reads hooks from the LIVE system, only chroot
  transactions honour the target mask).
- VM proof (2026-12-02, `tests/vm/test_user_defaults.py`, online ISO `build/dev-online-1`, Genor's laptop
  choices: pl locale/keyboard, encrypted, cachyos+zen, limine, all gaming, py3.11-3.13, docker, 3 AI CLIs,
  18 apps): install rc 0 + DONE in ~12 min, boots to login, all chosen packages present. The VM test
  copies the checkout's install scripts over the ISO's; the ISO itself predates the last script fixes
  (rebuild before publishing). Heroic is now `heroic-games-launcher` (cachyos): `-bin` was silently
  replaced by it in the apps transaction.
- Open from that log: user apps run as a second `pacman -Su` after the 956-package set (extra 1.2 GiB
  download, and a `heroic-games-launcher-bin` -> cachyos replace prompt answered by default); folding
  them into the first transaction needs the apps planner in `samurai-profile-plan`. `snapper post
  snapshots: fatal library error, lookup self` appears in every chroot transaction (harmless so far).
- Screens: Arch image with pyside6+plasma-integration, `tests/gui/render_pages.py OUT` (Breeze Dark
  needs `~/.config/kdeglobals` = BreezeDark.colors).
## Branch `feat/installer-apps` (2026-12-01, not merged, nothing published)
- Vesktop (`vesktop-bin`, CachyOS), Cursor IDE (`cursor-bin`), Caprine (new `samurai-caprine`),
  WhatSie (new `whatsie`) in the catalog; official `discord` id unchanged. One place per installer
  choice (`OWNED_APPS`/`INCLUDED_APPS` in the planner); Gaming page groups launchers.
- Heroic is now CachyOS `heroic-games-launcher`: it replaces the `-bin` package on the first
  `-Su` (seen in a container; v0.0.1.149 asks for `-bin`). `samurai adopt` knows the rename.
- Release order: build + publish repo (`samurai-tools` 0.4.0-22, `samurai-caprine` 2.63.7-1,
  `whatsie` 6.2.0-1) BEFORE merging to main: CI `catalog` is red until the two new packages exist.
- With `feat/upstream-sources`: move `samurai-caprine` (121 MB binary) into
  `samurai-upstream/recipes` + `UPSTREAM_PACKAGES`; expect conflicts in planner, postinstall,
  adopt, tools PKGBUILD (take the higher pkgrel).
- Verified: unit tests, installer page renders (1280x800, 900x620), Arch container install and
  launch of the new apps. No VM install, no ISO build, no account logins.
- Cursor was renamed Grok Build on 2026-11-30; `cachyos/cursor-bin` 3.32.24-1 matches the official
  files but runs them on `electron40` (vendor ships 43.8.9; AUR says `electron43`). Recheck.
- Seen, not fixed: catalog `xtreme` asks for `xdman`, which CachyOS `xdm-app` replaces;
  `libreOfficeFresh`/`Still` and the two VS Code builds can be ticked together.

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

## Branch `feat/disk-options` (2026-12-01): real disk options, not merged
- ADR-0012, spec 08 "Disk options". Code: `installer/disk/samurai_disk` (planner, checks, executor),
  engine, graphical and terminal pages, `samurai update|snap|rescue|health`, Secure Boot refusal.
- Merge order: `samurai-tools` (pkgrel 22: collides with `feat/upstream-sources`, take the next
  free one and rerun the sums) is published before an ISO. `feat/boot-ux` edits the same
  `samurai-postinstall` bootloader block and `model.py`: resolve by hand, then rerun units + VM.
- Tests: `tests/unit/test_disk_*.py`; VM `test_disk.py`, `test_disk_install.py` with
  `SAMURAI_TEST_OVERLAY=1` on a released ISO. Results: `docs/releases/2026-12-01-disk-options.md`.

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
