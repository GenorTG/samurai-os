# Toolbox expansion: from "shows" to "does" (2026-12-18)

Goal (Genor): the Samurai Toolbox mostly *showed* information. Make it useful for basic and advanced
Arch maintenance and Samurai configuration: real actions behind buttons, safe confirmations, the
log panel, and tests. Rules kept: one mechanism (spec 01 "CLI first"): GUI -> `samurai` CLI or a
validated verb of `toolbox/gui/common/operations.cpp` run by `gui-helper` through pkexec; one polkit
action per verb; system logic in `samurai-core` behind the `System` trait with unit tests.

## 1. Audit: what each page showed vs. what it let you do (before)

| Page | Shows | Lets you do (before) | Gap |
|---|---|---|---|
| Overview | health count, kernel, last update, restart-needed | links to Health/Updates | no fix from here |
| Health | every check result, evidence | generic "Repair", safe-repair-all, 4 fixed repairs (lock, keyring, keyring reset, dkms), .pacnew keep/take/diff | ManualOnly findings (mirrors, keyring, outdated, btrfs errors, microcode, firewall, disk full ...) had text only |
| Applications | catalog, installed state | install/remove/repair/reinstall, bundles | fine |
| Cleanup | what each target frees | clean pkgcache/journal/coredumps/orphans + user caches | fine; no journal size choice |
| Kernels & boot | kernels, boot settings, Secure Boot | install/remove/default kernel, timeout, parameters, Secure Boot setup/sync | no initramfs / boot-menu regeneration |
| Hardware | devices, driver profiles, gpu-unlock | apply profile, accept hardware, gpu-unlock | no GPU load/power view |
| Web & sign-in | browser, passkeys | set browser, passkeys on/off | fine |
| Updates | updates, news, mirrors | update, mirror refresh | no key refresh, no verify |
| Snapshots | list | create/delete | fine |
| Move to Samurai | scan, wizard | write USB stick | fine |
| Diagnostics | system info, logs | support bundle | read-only by nature |
| Welcome | first steps | open links | fine |

Missing completely: routine upkeep (TRIM, btrfs scrub/balance, journal size, initramfs, boot menu,
microcode, orphans list, package verification), systemd units, performance knobs, network exposure,
desktop appearance.

## 2. What was added

### CLI (all native Rust in `samurai-core`, dispatched in `samurai-cli`)
| Command | Module | Notes |
|---|---|---|
| `samurai maintain status\|trim\|verify\|scrub\|balance\|journal SIZE\|initramfs\|bootloader\|microcode\|orphans` | `maintain/` | `pacman -Qkk` parser (config-file changes split off), btrfs scrub/balance state parsers, journal size 16M..64G, microcode by `vendor_id`; every change needs root and a fixed argv |
| `samurai services list\|start\|stop\|restart\|enable\|disable\|reset-failed\|blame [--user]` | `services/` | unit names `x.service\|timer\|socket` only; stop/restart/disable refuse dbus, logind, journald, udevd, polkit, display managers, getty, user@; `enable`/`disable` use `--now`; `blame` parses `systemd-analyze` durations |
| `samurai perf status\|governor\|profile\|zram\|swappiness\|scheduler\|thp\|autostart\|gpu` | `perf/` | values must be in the kernel's own list (governors, schedulers, THP modes) or a range; sysfs writes via the new `System::write_raw`; persistence in files this tool owns (below); zram refuses to overwrite a hand-written `zram-generator.conf` |
| `samurai ui show\|set corners\|bar-scale\|widget-scale\|reset\|restart-shell\|layout` | `ui/` | `~/.config/samurai/ui.json` (the file the desktop's Appearance menu writes); keeps unknown keys; refuses to rewrite a file it cannot read back whole; `restart-shell` calls the new `samurai desktop restart` |
| `samurai firewall listening\|enable\|disable` | `firewall/` | `ss -H -tulnp` parser (exposed vs loopback), firewalld on/off; `open`/`close` already existed |

Persistent settings (delete the file to undo): `/etc/sysctl.d/99-samurai-swappiness.conf`,
`/etc/tmpfiles.d/samurai-thp.conf`, `/etc/udev/rules.d/60-samurai-ioscheduler.rules`,
`/etc/systemd/zram-generator.conf` (marked `# samurai-managed`).

### Privileged verbs (36 new in `operations.cpp`; policy: one action each)
Read-only, no password in the active session: `maintain-status`, `maintain-verify`,
`maintain-scrub-status`, `maintain-balance-status`, `services-list`, `services-blame`, `perf-status`,
`perf-gpu`, `net-listening`, `firewall-status`, `firewall-presets`.
Password (`auth_admin`): `maintain-trim|scrub-start|balance-start|initramfs|bootloader|microcode|journal SIZE`,
`service-start|stop|restart|enable|disable UNIT`, `service-reset-failed[-unit]`,
`perf-governor NAME`, `perf-swappiness N`, `perf-thp MODE`, `perf-scheduler DISK NAME`,
`perf-zram-on[-size MIB]`, `perf-zram-off`, `firewall-open|close TARGET`, `firewall-enable|disable`.
Validators: journal size, unit name, choice word, number ranges, whole-disk names (never partitions),
firewall preset or `port/proto`. `Arity::Fields` now allows positional fields (empty flag).

### GUI (Kirigami, Washi components: Card, WButton, WNotice, ConfirmDialog, LogPanel)
New `components/ActionRow.qml` (title, explanation, button) and five pages:
- **Maintenance**: mirrors, keyring, package cache, orphans (listed), file verification, microcode,
  DKMS, TRIM, btrfs scrub/balance, journal size, initramfs, boot menu, failed units, `.pacnew` list
  with diff/keep/use-new/remove-identical.
- **Performance & power**: governor, power profile (power-profiles-daemon), zram on/off/size,
  swappiness, THP, I/O scheduler per disk, last-boot analysis with Disable buttons, login programs
  with toggles, GPU load/VRAM/temperature, driver-profile apply.
- **Services & startup**: system and own-account units, search, failed filter, start/stop/restart/
  enable/disable (protected units locked).
- **Network & firewall**: listening ports split into reachable/local-only, firewalld on/off,
  presets and `port/proto` allow/close.
- **Desktop**: corners, bar and widget text size, reset, restart plasmashell, widget list (read-only).

Health "Fix it": every finding the Toolbox can act on gets buttons next to the generic Repair
(`quick` map in `HealthPage.qml`): failed units (clear state / Services), keyring, mirrors, outdated
and partial upgrade (Updates), disk free (clean cache / Cleanup), btrfs errors (scrub), kernels and
ESP space (Kernels), microcode, GPU/gamepads (Hardware), firewall and listening (Network), pacnew
(Maintenance), snapshots. `tests/unit/test_toolbox_pages.py` checks each key is a real check id.

## 3. Verification
- `toolbox/`: fmt, clippy `-D warnings` and tests in the `archlinux:base-devel` container
  (`.tmp/cargo.sh` pattern): green; the new modules carry ~100 tests (parsers, argument refusals,
  root checks, fixed argv, persistence files).
- `python3 -m pytest tests/unit/test_gui_helper.py` (argv for every verb, 70+ refusals, one polkit
  action per verb, only reads without password) and `tests/unit/test_toolbox_pages.py` (pages use
  only verbs the helper accepts, pages registered and built, page jumps point at real pages).
- `qmllint` (stealth-dragon) on the new pages and `HealthPage.qml`: exit 0.
- Not done: ISO/repo build, the GUI compiled and clicked through (CMake/Qt6 build on stealth-dragon
  or a VM), a VM test per feature (spec 11).

## 4. Open / next
- GUI build + click-through on stealth-dragon; then a `tests/gui` walk of the five pages.
- VM tests: `maintain trim|journal|initramfs`, `services` on a throwaway unit, `perf swappiness|thp|
  scheduler|zram` (needs zram-generator), `firewall enable|disable|listening`.
- zram `off` relies on an empty `/etc/systemd/zram-generator.conf` masking the packaged default:
  verify on a real install (the device is released with `swapoff` meanwhile).
- Not built: broken-symlink scan, widget taskbar entry editing and layout reset (the layout is shown
  read-only; `samurai desktop disable|enable` still restores/rebuilds the stock layout), CPU cap
  (`samurai-cpucap` keeps its own button), per-unit `mask`.
- Every page runs one task at a time (shared `Backend`); long tasks stream into the log panel.
