# 03 — Updates

Three separate things, often lumped together:
1. **System updates**: Arch packages, kernels included. They come from Arch mirrors via `pacman -Syu`.
2. **Our layer**: `[samurai]` packages. Same pacman transaction, from our repo.
3. **Distro releases**: a versioned milestone (`v0.3.0.x`). It is a new `samurai-release` package plus
   a new ISO, and release notes. Installed systems reach it through (2). Nothing else downloads anything.

ADR-0002 explains why there is no separate GitHub-Releases updater.

## `samurai update` (alias `samurai-update`, `update`)
A wrapper around one `pacman -Syu`, modelled on `garuda-update`. Stages run in order. Each stage
logs to `/var/log/samurai/update-<timestamp>.log` and the journal. Each can be skipped by config
where noted.

| # | Stage | What it does | Refuses / warns when |
|---|-------|--------------|----------------------|
| 0 | Preflight | not booted from a snapshot; network up; pacman lock free (a stale lock with no pacman process is removed after a prompt); clock synced; free space on `/` ≥ download+install size + 2 GiB (btrfs-aware, `btrfs fi usage`); AC power on laptops | booted from snapshot → offer `samurai snap rollback`; low space → offer `samurai clean` |
| 1 | Keyrings | `pacman -Sy`, then install only `samurai-keyring` / `archlinux-keyring` if outdated; the updater itself is updated inside the full transaction below | — |
| 2 | Mirrors | rank https mirrors with `reflector` on every run (Garuda-style: `--latest 20 --sort rate`), validate the result, keep the previous list as `.bak`, then `pacman -Sy`; a missing reflector or an unusable ranking keeps the current list and only warns | skippable: `--skip-mirrors` |
| 3 | News | fetch Arch news since the last successful update; show new items; items matching our "manual intervention" list need an acknowledgement unless an intervention (below) handles them | unacknowledged intervention news → stop with exit 3 |
| 4 | Pre interventions | run pending interventions of phase `pre` | an intervention fails → stop, nothing changed yet |
| 5 | Snapshot | snap-pac takes the pre/post pair automatically. We tag the pre snapshot `samurai-update <updater version>`, and refuse to continue if snapper is broken unless `--no-snapshot` is given | snapper unhealthy → stop, suggest `samurai snap repair` |
| 6 | Transaction | `pacman -Syu` + arguments contributed by interventions (e.g. `--overwrite <path>` for a known file conflict, answers to a replace prompt). `--noconfirm` only if `update.noconfirm = true` | pacman fails → print the snapshot id and the exact rollback command; exit 1 |
| 6b | Upstream packages | `samurai upstream update`: rebuild installed packages built from upstream releases (ADR-0011) whose pin is newer | download or build fails → warning; the installed version stays |
| 7 | Post checks | DKMS modules built for every installed kernel; initramfs and bootloader entry generation succeeded (parsed from the pacman log); kernel modules dir present for the running kernel; `.pacnew` count; failed units | any boot-critical check fails → big "do not reboot" warning, run `samurai health --fix boot` |
| 8 | Post interventions | phase `post` | — |
| 9 | Housekeeping | `paccache -rk3` (keep 3), `paccache -ruk0` (uninstalled); orphan notice (never auto-remove); Flatpak update if installed; AUR as the user only if `update.aur = true` | — |
| 10 | Report | summary: counts, kernel changed, reboot needed (kernel, systemd, glibc, mesa, nvidia, plasma, dbus), `.pacnew` files, news shown. JSON with `--json`; desktop notification via the notifier | exit 2 if reboot needed |

### Updater self-update safety
The updater and CLI executors are owned by the `samurai-tools` package, pulled in by
`samurai-release`. A full `pacman -Syu` updates them atomically with their dependencies; the newly
installed updater runs on the next update. Do not install `samurai-tools` from a standalone
`pacman -Sy` transaction. Stage 1 is limited to keyring packages, which have no dependencies.

### Kernel safety
- The default install has two kernels: `linux-cachyos` (default) and `linux-zen` (spec 10). Both
  appear in the boot menu, so each is the other's fallback. They come from different repos (CachyOS,
  Arch), so one bad upstream release cannot take out both.
- If a kernel's NVIDIA or gpu-unlock module fails to build, the post check says so, and the toolbox
  offers to boot the other kernel by default until it is fixed.
- We never pin or hold kernel versions by default. `samurai kernel hold <pkg>` exists for emergencies
  and adds an `IgnorePkg` entry with an expiry date that the health check reminds you about.

## Interventions (Garuda's best idea, kept)
When Arch ships a change that needs a manual step (an Arch news item, a file conflict, a package
replacement), we ship the fix inside `samurai-update`. Because stage 1 updates the updater first,
machines get the fix before the transaction that needs it.

- Location: `/usr/lib/samurai/interventions/<NNNN>-<slug>.toml`, plus an optional script beside it.
- Fields: `id`, `title`, `news_url`, `phase` (`pre` | `pacman-args` | `post`), `applies_if` (package
  installed/version constraints, path exists, file contains), `script` or `pacman_args`, `idempotent = true`.
- State: `/var/lib/samurai/interventions.done` (id + timestamp + result). Each intervention runs at most
  once per machine and is skipped on fresh installs that are already past it (`applies_if` decides).
- Every intervention gets a VM test: prepare a VM in the "before" state, run the update, assert the
  "after" state (spec 11).

## Update checker (`samurai-notifier`, user session)
- systemd **user** timer: 1 minute after login, then every 6 hours. A failed sync (network not up
  yet) is retried after 15, 30, 60 and 120 s; offline is recorded (`error=1`), never a failed unit.
- Uses `checkupdates` (temporary db copy, so it never touches the real sync db and cannot create a
  partial upgrade). Separate counts for Arch and `[samurai]`. With `arch-audit`, it flags packages
  that have known CVEs (security updates).
- Tray icon states: up to date / updates available (n) / security updates / reboot pending / health
  warning / snapshot problem. Clicking it opens the toolbox on the right page.
- Offer: a notification with a button when there are security fixes, updates pending and no update
  for `stale-days` (default 14, Garuda's threshold), health issues, `.pacnew` files or a pending
  reboot. The button is "Update now" (Toolbox > Updates) when updates are pending, else "Open Health"
  or "Open Updates". Fresh updates alone are announced without a button. The wait runs in a transient
  user unit (`samurai-update-offer`, at most 8 h), so the timer unit finishes at once.
- No nagging: the same state notifies at most once a day; "Remind me in 3 days" (or
  `samurai status --snooze N`) silences it.
- Settings, per user (`~/.config/samurai/notifier.conf`), in Toolbox > Updates and
  `samurai status --settings` / `--set auto-check=on|off` / `--set stale-days=N`. `auto-check` is on
  by default; off stops the timer run only, not a check asked for by hand.
- Also: new distro release notes installed.
- Optional pre-download (`notifier.predownload = true`): `checkupdates -d` fetches packages into the
  cache using the temp db. Nothing is installed. (Check during M3 that `-d` behaves this way without root.)
- Never installs anything on its own. Unattended updates are a non-goal for a rolling desktop.

## Adopting current defaults (`samurai adopt`, opt-in)
An update never installs what an older release did not install. `samurai adopt` does, and only when
asked. It is an executor in `samurai-tools` (`updates/samurai-adopt`); an old install gets it with
`samurai update`.

- **Selection:** `samurai-profile-plan` (the installer's planner), fed with the stored install profile.
  Nothing else chooses packages. Sets the profile never had (gaming, Tailscale) stay off unless asked:
  `--with gaming`, `--with tailscale`. Browsers and the installer-time `packages.install` list are not
  re-added.
- **User choices win:** a package whose last `pacman.log` action is a removal, one in `IgnorePkg`, or one
  conflicting with a package the user installed is left out. A Samurai meta or settings package that
  needs it is replaced by its other dependencies. A removal counts for packages the plan, a meta package
  or a group lists; plain libraries (which `pacman -Rns` takes along) come back with what needs them. A desktop that was removed gets no desktop defaults. A
  removed `[chaotic-aur]` stays removed (`--with chaotic`). A conflicting package installed only as a
  dependency (for example `jack2`) is replaced, and the preview says so.
- **Order:** preview (databases synced into a temporary directory, nothing changed) → confirmation →
  snapper snapshot → Chaotic-AUR keyring and mirrorlist (`pacman -U`, signatures checked against the
  pinned primary key) → `[chaotic-aur]` below Arch and CachyOS in `pacman.conf` → one
  `pacman -Syu --needed` → services and groups for what was added.
- **Upgrades:** pending upgrades stop it (exit 4, "run samurai update first") unless `--with-upgrade`;
  an outdated `samurai-tools` always does.
- **Configuration:** no `--overwrite`; a file in the way fails the transaction. On failure with nothing
  installed, `pacman.conf` is restored and the rollback command is printed.
- **System settings that come along** (all shown in the preview): the KDE system defaults in
  `/etc/xdg` (a user's own settings win); the security baseline, including the AppArmor kernel
  parameter `lsm=landlock,lockdown,yama,integrity,apparmor,bpf`, added to the Samurai boot entries
  after the transaction. A user's own `lsm=` parameter is kept, an unmanaged boot loader (GRUB) gets
  a note instead, and a parameter removed later is not added again (a failed attempt is retried).
  The parameter lives on the ESP, so a snapshot rollback keeps it. An existing
  `/etc/firefox/policies/policies.json` that no package owns is kept (ours becomes `.pacnew`).
- Idempotent: a second run reports "nothing to do" and takes no snapshot. State:
  `/var/lib/samurai/adopt.json`; log: `/var/log/samurai/adopt-<time>.log`.
- Limit: removals are known only as far back as the pacman logs on the machine reach.

## Distro releases
- A release = bump `VERSION` and `samurai-release`, regenerate the ISO, tag `v<VERSION>`, publish
  the GitHub Release with the ISO, `.sha256` and `.sig` (spec 08).
- Release notes ship **inside** `samurai-release` (`/usr/share/samurai/release-notes/<version>.md`).
  Installed systems get them through the signed package, so the notifier needs no network fetch and
  no extra trust path. The toolbox shows them once after the update that brought them.
- Release cadence: whenever the layer changes meaningfully; there is no fixed schedule (it is rolling).
