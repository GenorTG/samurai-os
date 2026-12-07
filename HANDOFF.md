# HANDOFF — samurai-os

## Mission
Personal Arch-based distro: upstream Arch repos unchanged, CachyOS below Arch, signed Samurai repo,
guided installers and CLI/GUI toolbox. VM validation runs on genorbox1. Site: <https://genortg.github.io/samurai-os/>.

### Releasing the repo
- Bump `pkgrel` of every package whose sources changed; `ci/bump-compiled.sh` for compiled ones
  (they never reproduce bytes). `SAMURAI_PUBLISHED_URL=https://repo.smart-samurai.pl/samurai/x86_64
  ci/build-repo.sh` -> `ci/publish-repo.sh build/repo x86_64` -> `~/samurai-mirror/bin/sync.py`.
- Hand-deployed plasmoids need `pacman -Su --overwrite '/usr/share/plasma/plasmoids/org.samurai.*'`.

## Now (2026-12-07): console persistence, record, pop-out, AI sessions; ISO next

- **samurai-desktopd 0.5.0** adds: AI CLI session index (`aisessions.rs`: Claude Code
  jsonl, Codex rollouts, OpenCode sqlite, formats from the installed versions), console
  persistence (`terminals.rs`: cwd, scrollback + history scrubbed of secrets), recorder
  (`rec.rs`, `samurai rec`), `popin`. Unit: StateDirectory=samurai (0.5.0-2).
- **Console**: tabs persist (tabs.json; restore prints old output dimmed, runs nothing;
  ssh/command tabs wait for Enter); tmux server in its own scope (tabs survive plasmashell
  restarts); Record → script/service/timer (fish `fish_postexec` hook in vendor_conf.d,
  editable steps, `{{param}}` → args, systemd-analyze verify); Pop out = Konsole on the same
  tmux session (KDE re-scopes Konsole: closed via `samurai-desktopd popin`).
- **AI widgets**: sessions per project, click resumes in the project dir. Fixture-tested;
  **live test pending Genor's login** (no CLI logged in on the laptop).
- **Chess** packaged (samurai-chess, samurai-stockfish in [samurai]); captures fixed for FEN.
- **Gamepads**: Controllers in Gaming; xone/xpadneo catalog apps; no physical pad tested.
- **Boot fix** (mapper root) in installer + `samurai boot sync`; VM test extended
  (`test_boot_installed`: mapper root + passphrase after 100 s). **Controlled reboot waits
  for Genor's go**; it also proves tab restore and popped-window reopen after reboot.
- QA matrix: `docs/qa/desktop-widgets-2026-12-06.md`, `docs/qa/chess-2026-12-06.md`.
- VM `test_boot_installed` on online ISO 2026-12-07: install, mapper root, late passphrase
  (100 s), Esc, Polish, serial all pass; Secure Boot step fails: signed UKIs show the text
  prompt, no splash (same on 2026-12-03 rel20s3, pre-existing; open).
- Open: pinned sessions + quick switcher, remote cwd via OSC 7, bash/zsh recording,
  shellcheck not on the laptop. ISO **v0.0.1.269 released** (online + offline; offline VM install passes):
  <https://github.com/GenorTG/samurai-os/releases/tag/v0.0.1.269>.
- Dev loop: `.tmp/{dbuild,ddeploy,dev-deploy}.sh`, `.tmp/lshot.sh` (`QA_DIR=qa`; screenshot
  coords ×1.6 = screen). Laptop QA tools `~/qa/{click,drag,rdrag,wheel,type,minall,shot}`,
  `fakepad.py`; after a reboot: `sudo setsid -f python ~/qa/absd.py`.

## Earlier tonight: 0.1.0-7 (power menu, gaming, resize/zoom, clicked) -> `docs/DESKTOP-REQUIREMENTS.md`.

## Earlier 2026-12-06
- Desktop = Plasma containment `org.samurai.desktop`; strip + taskbar are panel applets.
  Palette from kdeglobals (`DesktopPalette.qml`, Kirigami.Theme is #000 in a containment).
  Console = QMLTermWidget in tmux. State writes via `code/state.sh`.
- Installed 2026-12-06 on the laptop: samurai-desktop-kde 0.1.0-6 (gaming + sandbox
  widgets), samurai-tools 0.4.0-28, toolbox-gui 0.1.0-11, whatsie 6.2.0-7, chwd 1.25.0-10;
  `pacman -Qkk` clean (71 files). The installed `sandbox.sh check` passes 7/7.
- The ISO v0.0.1.225 predates the gaming/sandbox widgets; the next ISO build picks up
  0.1.0-6 from `build/repo`.
- **ISO release v0.0.1.225** (2026-12-06, 8 assets on GenorTG/samurai-os): offline ISO
  installed behind a dead mirror and booted in QEMU. online `e8c313e4…57fdc`, offline `e0a8c316…b34945`.
- Next: reboot proof, ISO rebuild (installer cmdline fix), SSH tabs, installer UX.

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

