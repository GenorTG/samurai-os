# AGENTS.md — samurai-os

Personal Arch-based distro: a thin layer on plain Arch (ADR-0001). Specs in `docs/specs/` are the
source of truth; decisions in `docs/adr/`; open decisions in `docs/specs/OPEN-QUESTIONS.md`.

## Layout
`installer/` (engine, profile planner, GUI, disk planner) · `iso/` (archiso profile; committed copies of
installer files) · `updates/` (the `samurai` shell executors) · `toolbox/` (Rust CLI + Kirigami GUI) ·
`catalog/` (app lists) · `pkgbuilds/` ([samurai] packages) · `ci/` (build, publish, release) ·
`tests/{unit,vm,gui,hw}` · `docs/` (specs, ADRs, release records) · `site/`. Details: spec 01.

## Commands
- `bash scripts/install-hooks.sh`: once per clone; per-commit BUILD bump in `VERSION`
  (`SAMURAI_NO_BUMP=1` to skip).
- Unit: `python3 -m pytest -q tests/unit`. ISO: `SAMURAI_ISO_FLAVOR=offline|online ci/build-iso.sh <fresh abs dir>`.
  Test builds: add `SAMURAI_ISO_FAST=1` (zstd; never release it). Builds run at low CPU priority.
- VM: `SAMURAI_TEST_ISO=<iso> SAMURAI_VM_RUN_ID=<id> flock /tmp/samurai-vm.lock python3 -m pytest -q -s tests/vm/test_<x>.py`.
- Publish: `docs/MIRRORS-AND-PUBLISHING.md`.

## Rules

- **One place per feature** (Genor 2026-12-20): each thing has one UI home (updates = Toolbox > Updates)
  and every menu, button, notification or shortcut routes there. Never build a second version.
- **Performance is a top priority, always** (Genor 2026-12-19): our apps and widgets must be fast,
  responsive and light. Keep work off the UI thread, use multiple cores where it helps, no idle
  polling or animation, stop work in hidden panes. Measure CPU on real hardware before calling
  UI work done; a core pinned at idle is a bug.
- Retention (Genor 2026-12-19, disk was 94% full): one ISO per flavour in `build/`; a finished ISO build removes its own `work/` and `offline-pkgs/`; a passing VM run removes its disks; builds and VM tests refuse to start on a near-full disk. Enforced in `ci/build-iso.sh`, `tests/vm/conftest.py`. After ad-hoc VM or build work run `python3 ci/prune.py` (dry run), then `--apply`. Logs and notes stay.
- Branches (Genor 2026-12-19): work and push on `beta`; `main` = stable, moved only by `ci/promote-stable.sh` after Genor says so (docs/RELEASE-CHANNELS.md).
- Never rebuild or shadow an Arch package; never add a package epoch (spec 02).
- Performance-relevant code goes in Rust (`samurai-desktopd`, or the toolbox crates). Shell
  and Python only for thin glue, or where a measurement shows Rust gains nothing; state that
  number in the commit (Genor 2026-12-06). Widgets read daemon state, never poll scripts.
- pacman is the only installer; tools wrap it (ADR-0002).
- Every toolbox feature is a CLI command first; the GUI is a client (spec 01).
- Every feature needs a VM test before it counts as done (spec 11).
- Creating or pushing to public GitHub repos, generating the real signing key, and any install on
  real hardware need Genor's explicit OK.
- Heavy builds need Genor's OK first (Genor 2026-12-09): ISO builds (`ci/build-iso.sh`, online or
  offline), full repo rebuilds (`ci/build-repo.sh`), and system updates on genorbox1 eat the box's
  CPU/RAM for long stretches. Ask in one line (what, why, ~how long) and wait. Unit tests, cargo
  checks and single-package builds don't need it. An OK covers that one build, not later ones.
- One dev branch (`main`) when working alone; no long-lived side branches (Genor 2026-12-14). Archive dead ones as tags.
- Default to the fastest route (Genor 2026-12-15): VM tests and release builds use the online ISO; build the offline ISO only when a test needs it.
- VM disks live in `.vm/` (git-ignored). Clean overlays and old ISOs after test runs.
- Retention (Genor 2026-11-25): keep only the newest ISO per flavor in `build/`; delete superseded builds, their work/profile/offline-pkgs dirs, VM disks and old test logs as new ones roll out. No need to ask.

## Gotchas
- **CI must be green (Genor 2026-12-20).** `ci/checks.sh` is the CI job; the pre-push hook (`scripts/install-hooks.sh`) and `ci/release-beta.sh` run it. Never push with `--no-verify`; after a push check `gh run list -b beta -L 1`.

- Embedded messengers: signal the main process only (helpers too = SIGTRAP); gate autostart units per name (`app-.service.d` also hits menu launches); test compositor work with `--gpus` containers + `kwin_wayland --virtual`, not on the laptop (2026-12-20).
- Never `ShellSurfaceItem` for embedded apps: its maximize/fullscreen handling dereferences a null output and crashes plasmashell (2026-12-20).
- Hidden embedded views must leave the `WaylandOutput` (`AppSurface.follow`): Qt calls back unseen surfaces at 60 fps.
- Embedded apps are verified by pixels (headless KWin, NVIDIA dmabuf, animating and static clients, scale 1 and 1.25): correct item/buffer sizes hid a magnified picture (2026-12-20). Software GL does not reproduce the real buffer path.
- SDDM greeter must stay on Wayland (2026-12-20): Xorg 26.1 rejects the NVIDIA 580xx driver ABI and the X11 greeter left a black screen after LUKS. Recovery: tty2, drop-in in `/etc/sddm.conf.d/`, restart sddm.
- Dashboard wheel goes through `ui/WheelGate.qml`, focus through `ui/WidgetFocus.qml` (Genor 2026-12-20): unfocused, the wheel always scrolls the desktop; inside a focused widget only. A new item that handles the wheel itself (not a Flickable) needs `property bool wheelRaw: true`; one that needs Esc needs `property bool escOwn: true`. Tests: `tests/gui/tst_{wheel_gate,widget_focus}.qml`. Never name a QML function `focus` on an Item (it is a property; the call fails at run time).
- **Visual review (Genor 2026-12-19):** UI work is not done until every state it touches was screenshotted in the VM and judged critically: each widget small and enlarged, every menu, submenu, popup, tooltip and info box, and each state (empty, loading, error, filled, hover, pressed, on/off). Check: one button style, sharp corners, visible gaps between clickables, no clipped borders, text never on an edge, nothing under the pointer or resizing on hover, readable in every colour scheme. Say which states were not captured.
- **Clip edges eat borders at 125 % (Genor 2026-12-19):** anything with `clip: true` (ScrollView, ListView, Flickable) keeps 2px of air between its edge and a bordered child. Check other panes and dialogs on a fractional-scale screen.
- **System switches show the system's state** (`ui/LiveSwitch.qml`, `volume-wait.sh`), never a daemon sample or a remembered click; a click may set it ahead and must read it back.
- A list that depends on a selection clears on switch, says it is loading, and drops late answers for the old selection.
- `bash ci/lint.sh` (shellcheck + qmllint) before a release; no new warnings.
- Tooltips (2026-12-18): never use the attached `ToolTip.visible/text` form in dashboard QML; it opens at the pointer, on top of the item, so the item cannot be clicked. Use `Tip { shown: ...; text: ... }` (`dashboard/plasmoid/contents/ui/Tip.qml`, below the item, clear of the pointer). Any plasmoid dir that uses it must get Tip.qml in its PKGBUILD install list.
- VM OCR (`toolbox_gui.Desktop.find`) matches whole words after stripping punctuation: a
  phrase that ends inside a word ("Type the computer" vs "computer's") never matches. Pick
  phrases on word boundaries (2026-12-08).
- Never start `ci/build-repo.sh` with `&` inside an agent exec: the call returns and kills it mid-run,
  leaving a signature for a package that the next run rebuilds -> "bad signature on <pkg>" (2026-12-08).
  Use a background exec; after a killed run, delete that package's .pkg.tar.zst+.sig before rebuilding.
- Keep a test machine awake with `systemd-inhibit --what=sleep:idle` held for the session, never
  `systemctl mask sleep.target` or kwriteconfig edits to powerdevilrc: a QA helper (`/tmp/nosleep.sh`,
  2026-12-04) left the laptop's sleep targets masked and idle-suspend off for days, read as an
  installer bug. Masks in `/etc/systemd/system` dated after `install-info.json` are not the installer.
  Full footprint (journal 12-04 11:46:22 + same-day ssh): `sed` IdleAction/HandleLidSwitch=ignore in
  `/etc/systemd/logind.conf`; mask sleep/suspend/hibernate/hybrid-sleep.target; kwriteconfig as root
  (`/root/.config/{kscreenlockerrc,powermanagementprofilesrc}`) and as the user (powerdevilrc AC/Battery
  sections, powermanagementprofilesrc idleTime=0, kscreenlockerrc Autolock/LockOnStart/Timeout/
  AutoLogout off). All reverted 2026-12-07 (backups `*.bak-nosleep-20261207`). A QA change to a test
  machine is reverted at the end of the session and listed in HANDOFF.
- Fake-system test fixtures for hardware (hidraw, uevent, udev) must copy the real device's values
  verbatim from the target: the TPM key is `HID_NAME=linux-passkey FIDO2`, and a guessed
  `linux-passkey` let a broken filter pass its test and ship (0.4.0-42, 2026-12-07).
- Chess widget (`chess/` + `ChessPane.qml`): an ongoing game's `result` is `"*"`, never
  `""`. Stockfish is AUR-only (chaotic-aur), not in Arch's repos. Inside a
  `SoundEffect` (a QObject) `parent` is undefined: reach the Item through its id.
- Plasma5Support `executable` DataSource: a connected source never runs again, so the same
  command a second time does nothing. Every one-shot source calls `disconnectSource(source)`
  in onNewData (23 did not: second Pause, re-launch, re-check all dead, QA 2026-12-06).
- One QML error (e.g. a duplicated `onNewData`) replaces the whole desktop with an error
  page. Check `journalctl --user -u plasma-plasmashell` after every deploy, before clicking.
- Encrypted root: the kernel cmdline must say `root=/dev/mapper/luks-<LUKS_UUID>`, never
  `root=UUID=<inner fs>`. systemd-cryptsetup-generator puts an infinite job timeout only on
  `dev-mapper-luks-*.device`; the by-uuid unit keeps the 90 s default, so a passphrase typed
  after 90 s means emergency mode (laptop 2026-12-06, remote reboot nobody was at).
- samurai-desktopd (zbus): a D-Bus method handler must never make a blocking D-Bus call on
  its own connection; the reply needs the executor the handler occupies (SetDnd froze the
  daemon). Queue the work to the main thread (`Cmd`). Never hold the state mutex across a call.
- Never launch apps from a hardened unit with `systemd-run --scope`: the app stays its
  child and inherits ProtectSystem/MemoryDenyWriteExecute (Electron dies). Use a transient
  service with `-p ExitType=cgroup`. On Wayland a single-instance "raise" is refused
  without an activation token; raise through a KWin script (`org.kde.kwin.Scripting`).
- QML: never name a property `state` on an Item (it is QtQuick's states property; the
  value silently never arrives). Quote every argument passed through `sh` from QML:
  `add *` globbed into a file name and created a blank pane (2026-12-06).
- Panel applets: stock Qt controls render black-on-dark (palette is #000) and a QtQuick
  `Menu` is clipped to the 46px panel window, so it never shows. Draw controls with
  `DesktopPalette` colours; menus are `PlasmaExtras.Menu` + `openRelative()` (2026-12-06).
- Anything the desktop launches must go into its own `systemd-run --user --scope` (`app()`
  in `code/*.sh`), detached with `setsid -f`: otherwise it lives in plasmashell's cgroup
  and dies on every shell restart or crash.
- bwrap `--new-session` removes the controlling tty: no interactive shell can run. Add it
  only where `/proc/sys/dev/tty/legacy_tiocsti` != 0. A sandbox check must include an
  interactive-tty case, and its "home hidden" proof must be a canary, not `~/.config`.
- Plasma 6.8 ksmserver: `logout`/`logoutAndReboot`/`logoutAndShutdown`; `org.kde.LogoutPrompt`
  returns success and draws nothing on this install.
- Desktop QA scrolling: `~/qa/wheel X Y N` works; park the pointer where no terminal or inner list will pass under it (e.g. 1500,900), or the terminal eats the wheel and the page looks stuck.
- Desktop QA: click with `~/qa/click` on the laptop (absolute uinput tablet); ydotool's
  relative moves are accelerated 2x and its 0xC0 click does not register on Plasma.
- genorbox1 is Debian: archiso, makepkg and pacman run only inside `archlinux` containers.
- `lsblk -no NAME,PARTTYPENAME` prints TREE prefixes (`|-vda1`, `├─vda1`) — parsing it with awk
  yields a garbage device (`/dev/|-vda1`). Always use `lsblk -lno` for column parsing (2026-11-18:
  this silently broke the rescue ESP keyfile detection under LC_ALL=C).
- Garuda's wiki pages are JS-rendered (`web_fetch` returns nothing). Read Garuda sources on GitLab
  (`garuda-linux/applications/*`, `garuda-linux/pkgbuilds`) instead.
- chwd reads profiles only from `/var/lib/chwd/db/{pci,usb}/` (hard-coded in `src/consts.rs`).
- gpu-unlock firmware/modules must never be published (repo, ISO, CI artifacts): NVIDIA firmware has no
  redistribution approval (ADR-0008). Build on the target only.
- `catalog/garuda-setup-wizard.toml` is generated: edit `catalog/samurai.toml` (overrides) or re-run
  `scripts/import-garuda-catalog.py` against Garuda's toolbox `setup-wizard.data.ts`.
- Never replace `/usr/bin/python` (Arch's python is the system python; extra versions live in `/opt/samurai/python`).
- `iso/pacman.conf` configures mkarchiso package resolution, not the live ISO's runtime pacman; mirror it into `iso/airootfs/etc/pacman.conf` when live installs need extra repos. Offline `pacman -U` targets have no sync DBs, so postinstall must verify cached packages locally rather than use `pacman -S`.
- pacstrap's `-C` config is for resolving packages only; copy the live `pacman.conf` and `pacman.d` into `/mnt` after either online or offline install so CachyOS/Samurai remain enabled on the installed system.
- Build ISO packages only from a fresh staged profile: exclude the prior generated `pkg-cache` when copying `iso/`, then inject the current output's exact offline closure; otherwise old versions accumulate and pacman `-U` reports duplicate targets.
- Arch's current KDE editor package is `kate` (not `kwrite`); keep offline package checks keyed to package names actually present in the baked closure.
- Set `SAMURAI_VM_RUN_ID` when rerunning VM scenarios to namespace qcow2, serial logs, screendumps, and generated profiles instead of overwriting prior evidence.
- Set `SAMURAI_TEST_ISO` to run the VM suite against an isolated-build ISO without copying or renaming the image under `build/`.
- VM serial waits should fail immediately on pacstrap's explicit install errors as well as `FATAL`; otherwise a known failed install burns the full 40-minute scenario timeout.
- For package transactions against an already mounted target, use pacman's `--sysroot`, not `--root`; `--root` relocates files but runs hooks against the live ISO, leaving target kernel/initramfs artifacts ungenerated. Stage `--config` inside the sysroot too: `--sysroot /mnt` resolves `/tmp/foo.conf` as `/mnt/tmp/foo.conf` (pacman(8), `--root` / `--sysroot`, https://man.archlinux.org/man/pacman.8.en).
- Before offline `pacman --sysroot` transactions, bind `/dev`, `/proc`, `/sys`, and `/run` into the target; hooks otherwise fail on `/dev/stdin` and procfs while pacman can still return success. Use non-recursive binds: recursive binds clone busy live-ISO mounts. Pacman hooks may start a target-root `gpg-agent` holding `/mnt/dev/null`; stop it with `chroot /mnt gpgconf --homedir /etc/pacman.d/gnupg --kill gpg-agent` before unmounting. Assert selected `/boot` kernel/initramfs files before unmounting.
- Never edit `ci/build-iso.sh` (or any running script) while a build runs: bash reads scripts incrementally, so the running build executes shifted bytes (2026-11-22: bogus `s: unbound variable` after mkarchiso, rename step skipped).
- NVIDIA kernel-module packages all provide `NVIDIA-MODULE` and conflict: one provider per install. Prebuilt modules only when every selected kernel has one; otherwise `nvidia-open-dkms` for all (2026-11-22: cachyos-prebuilt + zen-dkms made the offline `-U` unresolvable).
- The VM harness QGA chardev accepts one host client. Close each `GuestAgent` before opening another or rebooting; otherwise the next guest-exec can connect but never receive a response.
- `linux-cachyos-headers` depends on CachyOS's `pahole` (newer pkgrel than extra's); with CachyOS below Arch, plain `pahole` resolves to extra and the transaction fails. Install headers only for DKMS, and pin `cachyos/pahole` on the online path; the offline repo carries the CachyOS build.
- `samurai-tools` is x86_64 since 0.4.0 (Rust CLI built in `build()`); build Rust only inside the archlinux container (`ci/build-repo.sh` installs `rust`). Its `.install` legacy cleanup cannot help first installs: pacman checks file conflicts before `pre_install`, so the installer passes `--overwrite` (see `SAMURAI_OWNED_OVERWRITE`).
- `cargo fmt` rewraps macro calls and struct literals across lines: python/sed edits that match one-line text silently miss them (2026-11-24, three failed replaces in one session). After `cargo fmt`, grep the real text before scripting an edit, or edit with the native edit tool.
- Limine boots the FIRST entry in `limine.conf`. Any code editing the menu must decide who is first (2026-11-25: removing the default kernel entry made a foreign entry the default; VM screendump showed the panic). When a VM reboot test hangs, take a QMP `screendump` before the timeout kills the VM: bootloader errors never reach the serial log.
- Never `pkill -f <pattern>` (or a pgrep/kill loop over /proc/*/cmdline) from an exec command that contains the pattern: it kills its own shell. Stop the systemd unit, or kill the exact PID from a separate command.
- A published package file name never changes bytes: pacman caches by name and verifies the db checksum; makepkg is not reproducible. `ci/build-repo.sh` reuses the stable file when contents match and fails with "bump pkgrel" when they differ (2026-11-26: a release nearly overwrote three unchanged base packages).
- Toolbox GUI: any new privileged action goes into `toolbox/gui/common/operations.cpp` (validator + fixed
  argv) AND `data/org.samurai.toolbox.policy` (unit test enforces the pair); never `*_keep`, never a path
  argument. Dynamic text in QML is `Plain`/`Text.PlainText`. Run `ci/test-gui.sh` after QML edits.
- GUI VM tests read the screen with tesseract: set `OMP_THREAD_LIMIT=1` (OpenMP spins for minutes next to a
  busy VM), click dialog buttons relative to Cancel, and expect small grey text to be missed.
- VM tests skip (exit 0) when their package variables are unset: `hw` needs `SAMURAI_TEST_HW_PKGS`, the
  `security*` tests `SAMURAI_TEST_SEC_PKGS`. A release gate must fail on "skipped", not just rc (2026-11-28:
  four scenarios "passed" in 0.5 s).
- GUI VM tests: before blaming the app, screenshot at page open and OCR that file; tesseract drops the
  letter before a button's ellipsis ("Create bundl...").
- Check `gh run list -w CI` after every merge and before a release: CI ran red from a merge to the
  v0.0.1.113 release unnoticed (a vendored patch lacked its license text in `LICENSES/`).
- `samurai apps` must never spawn pacman once per package name (55 calls = 31 s in a VM).
- Package selection for an install lives only in `installer/samurai-profile-plan` (postinstall, the
  wizard's lists and the offline ISO closure read it). A new choice = planner + `validate-profile.py`
  + `docs/plans/profile-schema.md` + unit test; offline-carried choices go into
  `everything_offline_profiles()`.
- Installer indicators (radio, check box, icon, step number) are vertically centred in their row;
  selectable rows use `components/Choice.qml`. A UI complaint covers every control of that kind.
- Parsers of pacman output are tested with lines from a real non-terminal install log: no sizes or
  `(n/m)` counters there, and optional-dependency lines can contain our log markers (2026-12-03).
- Genor's laptop runs the installed system (2026-12-03): a bug found there is done only when the fixed
  package is published (repo flow in `docs/MIRRORS-AND-PUBLISHING.md`: testing, check, stable).
- Verify a system config by what the program reads, not by the file existing: sddm's `default.conf`
  silently overrode our `10-` file, and a greeter run with `--theme` could not show it (2026-12-03).
- Local PKGBUILD sources: run `ci/update-pkg-sums.py` after editing one. `iso/airootfs` holds
  committed copies of installer files (unit tests fail on drift; copies in `usr/local/bin` are 755).
- A branch whose `[samurai]` packages are unpublished is tested with `ci/build-pkgs.sh` +
  `SAMURAI_LOCAL_PKGS=<dir> ci/build-iso.sh` (offline flavor only). Online installs of such a branch
  fail until the packages are published; release order is repo first, ISO second.
- KDE reads `LookAndFeelPackage` only from the `[KDE]` group; the system default lives in
  `/etc/xdg/kdeglobals` (`samurai-kde-defaults`). A `[General]` copy in skel was ignored and installs came
  up light while the tests grepped the file and passed (2026-11-26). Assert the effective value in a live
  session (`kreadconfig6 ... ColorScheme`), not file contents.
- Arch builds Wine as pure WoW64 (2026-11-26): most `lib32-*` Wine libraries no longer exist.
- Hold `/tmp/samurai-vm.lock` only while a VM test runs: an interactive VM session under the lock
  blocks every other lane (2026-11-26).
- Graphical installer (`installer/gui`, ADR-0009) is a front-end only: new choices go to the planner and
  schema first, then `model.py` + a QML page. Layout check without a VM, in an Arch container:
  `tests/gui/render_pages.py OUT` and `tests/gui/drive_keyboard.py` (`QT_QPA_PLATFORM=offscreen`).
- The Plasma controls style gives every button an automatic Alt+letter mnemonic: a letter `Shortcut`
  becomes ambiguous and silently never fires. Use arrows / Ctrl combinations.
- A root helper that sets a private umask passes it to `samurai-install`, which `mkdir`s directories of
  the new system: spawn the engine with `umask=0o022` and create secret files with explicit modes.
- Anything that writes the ESP and then says "reboot" must leave no second mount of it and `sync`:
  `rescue rollback` left `/esp` mounted (keyfile lookup), and a power-off gave a 0-byte `vmlinuz`
  (Limine "Kernel file too small", 2026-11-26). VM tests must not add the `sync` for the tool.
- GUI VM tests: the Plasma splash stays up after `plasmashell` starts and eats clicks (wait for
  `ksplashqml` to exit); the pointer hides the label it clicked from tesseract, which also misses large
  page headers (assert on page content).
- A fresh offline install has no sync databases: VM tests that install packages run `pacman -Syu` first.
- Disk behaviour lives only in `installer/disk/samurai_disk` (ADR-0012): `samurai-install` and both
  installers never call partition, mkfs or cryptsetup tools themselves. New disk choice = `request.py`
  + `plan.py` + validator key list + schema doc + unit tests (`test_disk_*`) + `tests/vm/test_disk.py`
  with before/after hashes of untouched partitions. Never `wipefs --force` a partition.
- `-drive ...,serial=` is rejected by QEMU (VM dies silently, "serial socket never appeared").
- VM tests run a branch's installer on a released ISO with `SAMURAI_TEST_OVERLAY=1` (no ISO build).
- Live-only files live in `/usr/lib/samurai-installer/`: `samurai-install` copies every
  `/usr/local/bin/samurai-*` into the installed system.
- QGA replies can be `{"error": …}` (agent restarted after a resume forgets exec pids): `qga.py`
  raises RuntimeError for them so reconnect loops retry; never index `["return"]` unchecked
  (test_suspend KeyError, 2026-12-08).
- VM tests must keep draining the serial socket: with nobody reading, the guest blocks on the serial
  console (PID 1 hung in `tty_wait_until_sent` mid-reboot, `systemctl` timing out).
- Plasma autologin needs `DisplayServer=wayland` in SDDM: with the default X11 server, stopping it right
  after the autologin kills the new session. Live keyboard changes need `kwriteconfig6 --notify`.
- A PKGBUILD source ending in `.asc`/`.sig` is taken as a detached signature by makepkg (build fails with
  "PGP signatures could not be verified"): ship key files under another source name.
- Never make a package start owning a `/usr/local/bin/samurai-*` path that existing installs hold as an
  unowned ISO copy (`samurai-profile-plan`): their next `samurai update` fails with a file conflict. New
  library-like files go under `/usr/lib/samurai/`.
- `samurai adopt` selects nothing itself (the planner does); a default added by a new release must be in
  the planner or a meta package, or adopt will not bring it to old installs.
- `ci/build-pkgs.sh` output that a queued VM test reads must be replaced file by file, never `rm -rf`ed:
  the test may take the VM lock at any moment.

- chwd: never call `chwd --force`/`-r` (they `pacman -Rdd` DKMS and headers first) and keep
  `packages = '...'` to `[A-Za-z0-9- ]` (the Lua helper cuts the list at other characters). It offers
  the open NVIDIA modules to every NVIDIA card, pre-Turing included. Read the source at the pinned
  tag: master's profiles/ids differ (2026-11-28: Kepler lost `nouveau` on tag 1.25.0).
- Hardware logic is tested without hardware by `ci/test-hw.sh [--e2e]` (fake `/sys/bus/pci` mounted
  into an unprivileged container). Never make that container privileged: package hooks could load
  modules into the host kernel.
- Redirect sysctls: the kernel ORs `conf/all` with the interface value, so set `all`, `default` and `*`
  (`all = 0` alone changed nothing, 2026-11-28). Assert the per-interface `/proc/sys` values.
- Never call `firewall-cmd` (or anything polkit-guarded) from an unprivileged login-time path: it can
  raise a password dialog. `samurai welcome` and non-root `samurai security status` must not.
- VM tests that rebuild their check object after a reboot must carry earlier failures over (a failed
  pre-reboot check passed silently, 2026-11-28).
- The installed system's serial login shell is fish: it waits 10 s for terminal queries and swallows
  typed input; wait that out, then `exec bash --norc` and wait for its prompt.
- Run VM tests as `systemd-run --user` units: `nohup`/background from an agent shell gets reaped.
- AppArmor on Arch kernels needs `lsm=...,apparmor,...` on the command line; the installer adds it
  when `samurai-settings-security` is installed, `samurai adopt` adds it through `samurai boot`.
- `ProtectKernelModules=yes` hides `/usr/lib/modules` in USER units too (systemd 262 VM, 2026-11-28):
  never set it on a unit that looks at installed kernels.
- pacman does not report a file conflict for an unowned file listed in the new package's `backup=`: the
  user's file stays and ours lands as `.pacnew` (checked in a container, 2026-11-28).
- `nl.cachyos.org` lost its DNS record (2026-11-28; removed 2026-11-30, `cdn77` took its place). v0.0.1.75
  installs still list it first, with fallbacks; VM tests must not fail on a mirror's error line alone.
- Secure Boot (ADR-0010): never sign a bare kernel or add `sbctl sign -s /boot/vmlinuz-*`; sbctl's
  mkinitcpio hook does that and stays masked. Never sign a boot manager either: `systemd-stub` merges a
  loader's `initrd` into a signed UKI even with Secure Boot on (2026-11-29, found by the VM test; a
  tamper test must offer a NEW file, an overwritten one looked "ignored"). Every new boot-file writer must go through
  `secureboot::sync` when `/etc/samurai/secureboot.conf` exists.
- Treat everything on the ESP as hostile under Secure Boot: sign only root-filesystem inputs (the
  initramfs copy the mkinitcpio hook takes), and keep `systemd.import_credentials=no` in signed command
  lines (an unsigned ESP credential was accepted on a VM without TPM, 2026-11-29).
- OVMF rewrites the `Timeout` variable at every boot: assert `efibootmgr -t` before restarting.
- `ci/build-repo.sh` can fail on an unchanged source-built package (`samurai-chwd`, 2026-11-29: newer
  rustc, different binary). Source unchanged since publish: `SAMURAI_UNREPRODUCIBLE="samurai-chwd ..."`
  keeps the published file; changed source or toolchain-linked ABI: bump pkgrel.
- A DKMS install "succeeds" with no module for a kernel without headers (prebuilt-NVIDIA CachyOS installs
  have none): anything that builds a DKMS module installs headers first and checks the `.ko` afterwards.
- The ESP is root-only: a toolbox page that shows boot state must read it through `win.readSystem` (helper
  verb + polkit action), never `Backend.query`. gpu-unlock status read unprivileged called every Limine
  install GRUB (2026-11-30).
- `--noconfirm` (implied without a terminal; the toolbox passes it) must never answer a safety gate
  (`updates/samurai-update` news).
- Screenshots viewed in a chat are downscaled: take click coordinates from the real PNG.
- Installer UI work: render every page with `tests/gui/render_pages.py` in an Arch container (pyside6, plasma-integration, `~/.config/kdeglobals` = BreezeDark.colors for the live look) and keep Tab order (`tests/gui/drive_keyboard.py`); the VM test drives the wizard by keys. QML `AbstractButton` already has `toggled()`: Choice uses `picked(bool)`.
- Apps catalog guide: `docs/APPS-CATALOG.md` (local `/etc/samurai/catalog.d`, repair, checklist for a new app).
- Install-time pacman transactions run with `90-mkinitcpio-install.hook` masked (`/dev/null` symlink in the target); `samurai-postinstall` builds each initramfs once and removes the mask. Anything that needs an initramfs before that point must build it itself (2026-12-02: 6 builds per install before).
- One place per installer choice: a new section-owned app goes into `OWNED_APPS` (or
  `INCLUDED_APPS` when a meta package pulls it) in `samurai-profile-plan`; unit tests tie
  `INCLUDED_APPS` to the PKGBUILD depends (2026-12-01).
- Repackaged Electron releases: check modes before trusting them. Caprine's official `.deb` and
  `.pkg.tar.zst` ship world-writable binaries and a self-updater that runs the package manager
  (`pkgbuilds/samurai-caprine/REVIEW.md`).
- pacman with `XferCommand` (libalpm 7.1, `download_external`) keeps no server error count: every file
  walks the whole mirrorlist from the top and every failure costs a hard-coded `sleep(2)`. The live
  mirrorlist stays short (6) and `installer/samurai-fetch` does the demoting (2026-12-01: 425 mirrors
  + `--retry-all-errors` = hours of "hang" after a network drop).
- libalpm's own downloader gives a package `.sig` no second mirror and times out after a fixed 10 s:
  one Wi-Fi stall ended a 3.5 GB install (2026-12-01). Download in a repeatable `-Sw` step through
  `samurai-fetch --retry`; never re-run an install transaction. Files in flight sit in
  `CacheDir/download-*/` until the invocation ends (count them recursively).
- `samurai-install` pauses instead of failing when it has someone to ask (`SAMURAI_FETCH_ASK`: tty, or
  the answer file the GUI helper writes). Keep new network steps inside that.

- The LAST `console=` on a command line is `/dev/console`: systemd status and initramfs output go
  only there. The live ISO had `console=ttyS0` last, so a laptop showed one kernel error and then a
  black screen for minutes (2026-12-01). Keep `console=tty1` last on user-facing entries.
- Plymouth (26.x source): a serial console on the command line turns the graphical splash off unless
  `plymouth.ignore-serial-consoles`; its passphrase prompt reads `XKBLAYOUT` from `vconsole.conf`,
  never `KEYMAP` (without it: US keys); simpledrm is ignored for `DeviceTimeout` unless
  `plymouth.use-simpledrm`. Never add the plymouth hook to an existing install without writing the
  XKB lines (that is why `samurai adopt` does not select the boot screen).
- systemd-stub (262) appends `console=uart,io,0x3f8 console=hvc0 console=tty0` to a UKI whose
  command line has no `console=` when it finds a serial/VirtIO console (VMs, PCs with a UART);
  Plymouth then forces the text "details" splash. Signed images carry
  `plymouth.ignore-serial-consoles` (`secureboot::signed_cmdline`). The packaged `samurai` is
  `/usr/local/bin/samurai`: a test binary dropped in `/usr/bin` is never run.
- archiso's failure paths call `launch_interactive_shell` without the emergency hooks: the live
  hook `samurai-loading` replaces that function so a splash never covers the shell.
- Boot-screen and installer-network checks: `tests/unit/test_boot_splash.py`,
  `tests/gui/network_gate.py` (Arch container), `tests/vm/test_boot_splash.py`,
  `test_installer_network.py` (online ISO), `test_boot_installed.py` (+ `SAMURAI_TEST_SPLASH_PKGS`).

- GE-Proton, Miniforge and the extra Pythons are NOT `[samurai]` packages (ADR-0011): recipes live in
  `pkgbuilds/samurai-upstream/recipes/` (a bump also bumps `samurai-upstream` pkgrel), the planner's
  `UPSTREAM_PACKAGES` must match, and no `[samurai]` package may depend on one.
- Publishing and mirrors (GitHub primary): `docs/MIRRORS-AND-PUBLISHING.md`. Never drop a package from stable that the released ISO still installs (`ci/legacy-packages.txt`).
- VM GUI test on a loaded host: keys sent while the installer renders or runs the disk planner (synchronous on the UI thread after picking a disk) get lost or auto-repeated; the test waits. Moving the planner off the UI thread is still open.
- ISO builds are heavy on this 6-core box (offline: xz mksquashfs, ~40 min on all cores); do not run two builds plus a VM when timing matters.
- VM fixtures cached as a file (`migrate_garuda.build()`) must be built under `.part` and renamed on
  success: a SIGKILLed build skips Python cleanup and left a half-installed disk every later run
  reused (UEFI shell, 2026-12-07). A headless Firefox in a build chroot leaves processes no `kill -9` removes and
  `places.sqlite` stays locked (3 builds): fixtures write the profile with sqlite3 instead.
- VM fixtures built with `genfstab` inside a cloud-image builder: genfstab also lists the
  builder's own active swaps (`/proc/swaps`), so the fixture inherits a `/swap/swapfile` line
  (old system came up `degraded`, 2026-12-07). Filter swap lines. Test sticks/disks reused by
  name must be recreated, not `truncate`d: the last run's bootable image boots first.
- `pacman --root X -Ql` prints `X/...` paths: list another root's files with `--dbpath X/var/lib/pacman`
  only. With `--root` every old-root file looked unowned and the installer's leftover ids
  (`leftover.opt`) missed the stick's (`leftover.opt.<app>`): /opt state silently stayed behind (2026-12-08).
- Samurai Migrate's `answers` runs as the user and scans again: anything only an admin scan sees must be
  passed by id (`--add`), or it drops out of the stick's answers (2026-12-08, VM run 15).
- Garuda VM fixture: KWin never takes the QEMU tablet (evdev gets events, KWin lists the device, cursor
  never moves; bus/vmport changes did not help). GUI tests there press controls via AT-SPI
  (`tests/vm/atspi_press.py`, app started with `QT_LINUX_ACCESSIBILITY_ALWAYS_ON=1`); keyboard works.
- A kept `*-VARS.fd` whose boot entries name devices the VM no longer has lands in the UEFI shell:
  delete the VARS when a test's device list changes (2026-12-08).
- Console tmux: with `mouse off`, tmux mirrors a pane's mouse-reporting mode to QMLTermWidget and forwards every event into the pane, so a mode left on by a dead program / dropped ssh types `^[[<35;..M` into the shell. Keep `mouse on` + the per-prompt mode reset (bashrc, .zshrc, samurai-console.fish, console.sh command loop); `tests/unit/test_console_mouse.py` drives a real tmux (2026-12-09).
- bench laptop (100.94.186.122): idle timers off on purpose (Genor 2026-12-09); not a QA leftover, do not revert. powerdevilrc AC/Battery/LowBattery AutoSuspendAction=0, TurnOffDisplayWhenIdle/DimDisplayWhenIdle=false, kscreenlockerrc Autolock=false (backups `*.bak-bench-20261209`). Lid-close sleep and manual Sleep stay; no systemd masks.
- Migrate entry omits (`<item-id>:<entry>`, entry = unit name for `services.system-enabled`, else a path; a
  directory key covers everything below it): pass one `--omit` per key, never comma-join (paths hold commas).
  The stick's offline manifest carries no omit list: the installer must read `[items].omit` from the answers
  and pass it to `import`, or every left-out entry comes back. Base/conflict levels live in
  `migrate/conflicts.rs`; review entries are kept (2026-12-11).
- genorbox1 has no cargo: fmt/clippy/test run in `archlinux:base-devel` (`.tmp/cargo-fmt.sh` pattern: copy the
  tree, `cargo fmt`, copy formatted sources back). A host `cargo ... | grep` "passing" silently means nothing ran.
- Migrate app screenshots: `--step N --grab f.png --grab-after 25000`, `--open-entries` opens every item's
  entry ticks, `-qwindowgeometry WxH` makes the offscreen window tall enough to capture them.
- **Live use is the real test (Genor 2026-12-17).** stealth-dragon is a real work/gaming laptop migrated for
  real. Every bug found in live use gets one numbered line in `docs/migration/STEALTH-DRAGON-LIVE-FINDINGS.md`
  the same turn, then is fixed in all four places it can live: the OS packages, the migrator, the installer,
  the ISO. VM tests ran as root with a clean tty and missed: empty PARTUUIDs as a user, pacman prompts without
  a tty, package-owned /etc files copied before their package, a firewall zone without ssh. Test as the real user,
  with no tty, with the package step failing.
- Order inside an import matters: packages first, then /etc leftovers, then enabling units. Anything that
  assumes a package exists must skip and report when it does not. Never let one item's failure block the rest.
- Tooltips inside a Plasma PANEL applet (strip/taskbar, 46 px window) must be `PlasmaCore.ToolTipArea`; a QtQuick `ToolTip`/`Tip` popup is clipped or re-placed there and blinks. `Tip.qml` is for tall windows only.
- QML `containmentMask: QtObject { function contains(point: point) : bool }` must be typed exactly like that; an untyped `contains(point)` is silently never called (2026-12-18, cost three rounds on the console wheel). Prove it with a one-line `console.log` before trusting it.
- Plasma picks the containment for a NEW screen from the lnf `defaults` group `[Desktop][org.kde.plasma.desktop] Containment=`, not `[Desktop]`.
- Qt's compositor never sends `wl_pointer.frame`; Chromium/Electron apps cannot scroll without it, so
  embedded ones connect through `code/frame-proxy.py`. New Chromium apps need the `chromium` args in `embed-run.sh`.
- In containment QML `screenGeometry` is global but `availableScreenRect` is screen-local.
- Temporary sudo on a test machine: put `NOTAFTER=YYYYMMDDHHMMSS+0100` in the sudoers rule itself and verify it is gone afterwards. A `systemd-run --on-active` cleanup timer is lost on reboot (stealth-dragon kept passwordless sudo 2026-12-17..19).
- AppArmor (security settings) confines `/usr/bin/curl` (also inside makepkg): it writes only below home
  and temp directories. Service-account downloads go under `/var/tmp`; test them with the profile enforced
  (2026-12-20, gpu-unlock failed on a real install while the VM test passed).
