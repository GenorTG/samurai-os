# HANDOFF — samurai-os

## 2026-12-29: desktop froze on every switch (desktop-kde 47; live check on stealth open)
- perf: Plasma5Support keeps a property per executable source name ever seen; unique names (times in
  commands, state JSON) grew it for hours. Names now come from `code/tag.js`; `state.sh` fills `@now@`/`@iso@`.
- Still unique, user driven only: search text, saved layouts/tabs. Rule: never put a time or counter in a command.

## 2026-12-28: messengers break on stealth (desktop-kde 45; works on stealth per Genor)
- Seen: apps autostarted 8 s after login got ERR_NETWORK_CHANGED; Vesktop stayed on "Discord failed to mount".
- Changed: login start waits 20 s; "Restart app" button; a hung app is killed. Trigger of the network change unknown;
  the "mangled picture" is not reproduced. Needs a live check.

## Migrator on fan-dragon's layout (2026-12-20; on beta, nothing released)
- No swap partition: btrfs shrunk, new 4 GiB ESP; recovery for a cut run; fstab/crypttab; container stores
  reflinked; old swap files kept or removed by choice. docs/MIGRATION.md.
- Proof: unit + cargo tests, `tests/disk/loop_shrink.sh`; VM `test_migrate_fandragon.py` (power cut while
  installing, second run, old swap removed, old system boots) and `test_migrate_chain.py` (swap partition) pass.
- Untested: GUI swap checkbox (no screenshot or GUI VM run), power cut inside the btrfs resize, real hardware.
- Genor's stick must be written by the new samurai-migrate (0.1.0-28 `.run`, built locally).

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

## 2026-12-20: "Move it here" crash + double redraw (desktop-kde 42; on beta, not deployed or published)
- Crash: Qt's shell integration + a view with no output. `AppSurface` is now a `WaylandQuickItem`; tab switch
  rebuilds the picture only after a size change. See docs/APP-EMBEDDING.md.
- Verified in a GPU container. Open: live check on stealth, menus/submenus by click, Electron apps.

## 2026-12-20: update offer after login (tools 66, toolbox-gui 39; on beta, not deployed or published)
- `samurai-notifier`: 1 min after login, offline retry, notification button to Toolbox, once a day, snooze; on/off and days in Toolbox > Updates.
- Verified: unit tests (fake tools), GUI offscreen. Not tried: live Plasma (button click, offer unit, timer), real offline boot, VM.

## 2026-12-20: grab crash at startup (desktop-kde 41, finding 151; on beta, not deployed or published)
- No `grabToImage` in the console; scale comes from `Window.devicePixelRatio`. Alt+Tab snapshot is guarded.
- `tests/gui/terminal_scale.sh`: offscreen 1.25, 1500 create/destroy. Crash never reproduced; live Wayland 1.25 unchecked.

## 2026-12-20: hidden app tabs draw nothing (desktop-kde 38; on beta, not deployed or published)
- `AppSurface.qml` takes hidden views off the output: hidden-tab app 60 -> 0 fps, CPU 0 %. See docs/APP-EMBEDDING.md.
- Headless container only. Open: live check on stealth (real messengers, unread/notification while hidden, menus).

## 2026-12-20: gpu-unlock build on AppArmor installs (gpu-unlock 2.0.0-3, tools 65; on beta, not published)
- `build` now works under `/var/tmp` (Arch's curl profile blocked `/var/lib`); `build` prints display/laptop warnings.
- VM (AppArmor enforced): old failed, fixed built for linux, zen, cachyos 7.3.9. No GPU: unlock and boot untested.

## 2026-12-20: one taskbar highlight (desktop-kde 37; on beta, not deployed or published)
- App entry, widget button or Desktop, else none (`ui/shown.js`). The desktop writes `open` into
  `/tmp/samurai-desktop-title.json` (all screens); Meta+D comes from `KWindowSystem.showingDesktop`.
- `sh tests/gui/taskbar_highlight.sh`: real taskbar + desktop offscreen; window list and Meta+D are stubs.
  Not tried on a live KWin session (real windows, virtual desktops, Meta+D, multi-screen).

## 2026-12-20: Toolbox > Tailscale (tools 64, toolbox-gui 38; on beta, not published or deployed)
- `samurai tailscale` (samurai-core `tailscale/`) + `TailscalePage.qml`; sidebar entry only when tailscale is installed.
- Serve add/remove run as the user (operator); never `reset`, Funnel or `cert`. Listening and operator-set use the helper.
- Verified: Rust tests (fake system), CLI against fake `tailscale`/`ss` in a container (`tests/unit/tailscale/out-*.json`),
  offscreen render. Not tried: a real tailscaled, clicking the buttons, the polkit dialogs; no VM test yet (spec 11).

## 2026-12-20: embedded app stretch + switch-off (desktop-kde 36; on beta, not deployed or published)
- Stretch = stale Qt scene graph node; fixed in `MessagingPane.qml` (rebuild via `paintEnabled`). Switch-off and
  "Move it here" quit the main process first; Element (system electron) is now found. See docs/APP-EMBEDDING.md.
- Proven headless with stand-in Electron apps only; live check on stealth still open.

## 2026-12-20: widget focus (desktop-kde 35; on beta, not deployed or published)
- Unfocused: wheel always scrolls the desktop. Click or 3 s hover focuses (`WidgetFocus.qml`, `FocusRing.qml`);
  click outside, Esc or another window unfocuses. Terminals and embedded apps keep Esc. Appearance: on/off, delay.
- Scroll was broken by design: any inner list or terminal where a gesture started took it (ebba293).
- Verified headless (offscreen, real Dashboard): `tests/gui/tst_widget_focus.qml`. Not tried live: touchpad,
  real terminal/embedded app (Esc, hover), GPU rendering, CPU. Toolbox `ui` CLI has no hover keys (it keeps them).

## 2026-12-20: messengers start inside the widget (desktop-kde 34; not published or deployed)
- Login start, the ExecCondition gate, clean "Move it here", no-stretch sizing: `docs/APP-EMBEDDING.md`.
- Verified: unit tests; the widget's view code with real Caprine in a GPU container (headless kwin); systemd skip.
- Unverified: a real login/plasmashell run, notifications and tray from a never-shown app, Caprine quitting on
  move. The squeeze on stealth-dragon was not reproduced: only a window refusing the area's size was.
- Removing the widget leaves its apps running unseen until logout. No VM test yet (spec 11).

## 2026-12-19: dashboard scrolling (`WheelGate.qml`; not deployed or published)
- Cause of the slowness (from Qt 6.12 source, not measured live): Wayland wheel events carry `pixelDelta` ~15/notch.
- One gate owns every gesture (350 ms idle). Inner lists scroll only if the gesture starts on them (no click needed);
  a list already at its end passes it on. Own-wheel items declare `wheelRaw`, covering overlays `wheelStop`.
- Test: `tests/gui/tst_wheel_gate.qml` (qmltestrunner, offscreen). Not tried with a real touchpad, terminal or app;
  speed knobs: `notch` 200, `touchGain` 2.5.

## 2026-12-19: Samurai Light (on beta, not deployed, not published)
- `SamuraiLight.colors` (generated, `scripts/gen-kde-colors.py` from BreezeLight), global theme `org.samurai.desktop.light`,
  Appearance dialog Dark/Light (`code/set-colors.sh`); `theme.sh` shadows the Konsole scheme while light; light logo and
  `starship-light.toml`. Dark stays the default. settings-kde 10, settings-shell 3; bump desktop-kde at release.
- Text already printed in an open terminal keeps its colours after a switch; running embedded GTK apps keep
  `GTK_THEME` until restarted. SDDM, splash, Alt+Tab stand-in and installer stay dark.
- Not seen: System Settings pages, Konsole window, GTK/embedded apps in light, filled start-menu app list, gaming covers.

## 2026-12-19: embedded apps, menus + dark theme (on beta, not deployed, not published)
- Own popup items (`ui/AppSurface.qml`, `AppPopup.qml`, `code/popup-place.js`); `GTK_THEME` in `embed-run.sh`.
  Verified headless with an Electron test app; not yet on the live desktop. Deploy needs Genor's OK (plasmashell
  restart closes embedded apps); copy the whole plasmoid, then bump desktop-kde pkgrel at release.
- Fixed (headless only): fractional-scale menus/clicks (output scale 2, no forced app scale) and the 19:24
  crash (EGLStream leaked one `sync_file` per frame; now linux-dmabuf, `environment/50-samurai-desktop.conf`).
  The variable needs a new login; `embed-run.sh` refuses to embed without it. The laptop's user override needs
  the same line in `~/.config/environment.d/`. Embedding stays inside plasmashell: any driver or compositor
  crash still takes the desktop and the apps with it; a separate host process is the real fix.

## 2026-12-19: start mark + Steam toasts (desktop-kde 32, not published or deployed)
- `StartMark.qml`; `dashboard/session/toast-place` + `samurai-toast-place.service` (live findings, last two).
- Unverified: a real Steam toast. The helper handles only override-redirect windows titled `notificationtoasts*`;
  if Steam's is managed, use a KWin script instead. Why Steam's area is wrong (likely started before the
  panels) is inferred. Multi-monitor uses the global work area only.

## 2026-12-19: desktop sized for 100% on the 16" 1440p laptop
- `DesktopPalette`: `density 1.25`; `fw/fb` text (floor 11 px), `gw/gb` geometry. New pixel sizes go through them.
- Panel height follows the bar slider (`actions.sh bar-height`, set by the strip). desktop-kde 31, tools 61; not published.
- stealth-dragon runs this code from a user override (`~/.local/share/plasma/plasmoids/org.samurai.*`), kept because the
  packaged 29 burns a core. `~/.local/bin/samurai-density-retire.sh` (plasmashell ExecStartPre drop-in) deletes override,
  drop-in and itself at the first shell start after `samurai-desktop-kde` leaves 0.1.0-29. Panels are 58 px; scale 1.
- Fixed on the way (finding 148): idle plasmashell 99% CPU (Homebrew gdbus vs `dbus-wait.sh`); measured 1% after. It predated this work.
- Open: finding 147 (rare start-up crash). Not seen on screen: Messaging, Sandbox, console side panel/switcher, chess dialogs,
  native panel menus and tooltips, start-menu settings page. Lint and unit tests only for those.

## 2026-12-19: channels + merged console
- Work on `beta`; `main` moves only via `ci/promote-stable.sh` after Genor approves (docs/RELEASE-CHANNELS.md).
- Console absorbs SSH hosts and AI panes ("Connect" panel, saved launches); widgets can take their own row.
  samurai-desktop-kde 24. VM-clicked: saved launch, hosts, settings, AI empty state, row drag.
  Not clicked: AI pane with a tool installed, a successful SSH login, narrow widget panel.

## 2026-12-16: stealth-dragon migration state (Genor attempts the real install; no backup of its 2 TB)
- Single dev line: `main` (worktree `~/projects/samurai-os-migrate` still on local `merge-migrate`, same tip; switch + delete it).
- Released: `migrate-v0.1.0-14` (<https://github.com/GenorTG/samurai-os/releases/tag/migrate-v0.1.0-14>, sha256
  `00b9b8a1…71ee`). Real admin scan of stealth-dragon: 66 items, no warnings, no chatterbox/oobabooga.
- VM chain `tests/vm/test_migrate_chain.py` (prep -> stick -> install -> boot checks -> omit list -> rollback)
  passed twice (1500 s, 1187 s). Fixed on the way: tiny `/var/lib/<svc>` kept when a custom unit names it.
- 2026-12-16 bug: `config.users` runs BEFORE `packages.explicit`, so memberships in groups packages create
  (docker, libvirt, sambashare) were dropped. Fix: `users()` re-run after packages (`import.rs`); unit test
  `users_merge_adds_memberships_of_groups_packages_created_later`; fixture has `docker` + chain asserts
  `id -nG`. Pipeline `.tmp/pipe15.sh` (tests -> static -> fast online ISO -> chain), out `.tmp/pipe15.out`.
- stealth-dragon facts (read-only ssh): disk nvme1n1: p1 ESP 300M, p2 btrfs (@ @home @root @srv @cache @log @tmp),
  p3 swap 68.8G -> new ESP; subuid/subgid default only; groups incl. docker libvirt kvm sambashare; linger on.
  USB stick is whatever `lsblk -dno PATH,TRAN` shows as usb (sdc on 12-16, sdd earlier): recheck before dd.
- Builds are cached now (`ci/cache.sh`, `ci/builder-image.sh`; warm migrate pkg 5 s, ISO ~4 min fast build).
- Washi restyle of the migrate app is on main (36cff98); needs a `.run` build (0.1.0-15+), unreleased.
- Not provable in a VM: router DHCP / Tailscale IP continuity, real Secure Boot. Final ISOs: online
  `ed127ddc…d18e` (pre group fix), not published; offline ISO is stale.
- Plans: `docs/PLAN-usage-widget.md` (AI usage widget, after the migration).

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
- Since VM-tested end to end (see 12-16). Gaps: no per-file view inside a part; `.ssh`/`.gnupg` parent dirs of a
  per-file copy get 0755; cron spool needs a root scan; Steam game ticks only change the plan/report.

## 2026-12-11: entry-level ticks + conflict check
- `migrate/conflicts.rs`: conflict/base (left out by default)/review levels; omit keys `<item>:<entry>` flow answers
  `[items].omit` -> CLI `--omit/--keep-entry` -> manifest -> import; GUI conflict card; `--open-entries` shot hook.

## 2026-12-10: released + bench laptop verified (condensed)
- Stable repo (68) + testing (72) published; bench laptop on desktop-kde 0.1.0-20; `pacman -Qkk` clean.

## Bench laptop
- bench laptop: idle dim/screen-off/auto-suspend/auto-lock OFF on purpose (Genor 2026-12-09, powerdevilrc + kscreenlockerrc, backups *.bak-bench-20261209). Not a QA leftover: never revert.

## Migration mode
- `toolbox/gui/migrate/`, `ci/build-migrate-app.sh`, docs/MIGRATION.md. Lid-close sleep on the bench laptop unverified.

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

- Multi-display (2026-12-19): per-screen widget modes, VM-verified only; see docs/MULTI-DISPLAY.md. Not in the ISO built from 7c93ff5.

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
- **Toolbox expansion (branch openclaw/toolbox-expand, 2026-12-18, not merged/built/clicked yet):**
  `docs/TOOLBOX-EXPANSION.md` has the audit and plan. New native commands `samurai maintain|services|perf|ui`
  and `firewall listening|enable|disable`, `desktop restart`; 36 new helper verbs (+policy, tests in
  `test_gui_helper.py`); pages Maintenance, Performance & power, Services & startup, Network & firewall,
  Desktop; Health quick-fix buttons. Cargo: `.tmp/cargo2.sh`-style container run (fmt+clippy+test green).
  Open: build + click the GUI on stealth-dragon, a VM test per feature (spec 11), zram-off check on real hw.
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

