# 14 — KDE Plasma desktop setup

Applies when the installer's desktop choice is KDE Plasma (the default). Everything ships in
`samurai-settings-kde` and the theme packages. It is applied for new users through `/etc/skel` plus
a one-time first-login script, so no package ever overwrites an existing user's config.

## Theme (installer page 6a)
| Choice | Contents | Package |
|--------|----------|---------|
| **Breeze Dark** (default, Genor 2026-11-17) | KDE's own, no third-party dependency | — |
| Otto | dark, orange/yellow gradients: global theme, Plasma style, colour schemes, Kvantum style, window decoration, Konsole scheme (KDE Store 1360125 and related items) | `samurai-theme-otto` (+ `kvantum`) |
| Scratchy | dark, Catppuccin Macchiato palette, same set of parts (KDE Store 1898344) | `samurai-theme-scratchy` |

- Before packaging: confirm each theme's licence allows redistribution (KDE Store items are usually
  GPL or CC-BY-SA) and that it renders correctly on the current Plasma 6. If a licence does not allow
  redistribution, the package fetches the theme from the KDE Store at first login instead (KNewStuff,
  same as "Get New…"). This check is task M7a in spec 12.
- SDDM, Plymouth and Limine themes are matched to the chosen theme's colours (`samurai-branding`).
- Fonts: Noto Sans for the UI, JetBrains Mono Nerd Font for Konsole. Konsole's default profile uses
  fish (spec 10).

## Panel layout
```
┌─ top panel ───────────────────────────────────────────────────────────────────────────┐
│ [Launcher] [Pager]                         ··· [CPU0 12% 4.8GHz 54°C] [GPU0 3% 41°C] │
│                                                [systray] [clock] [show desktop]       │
└───────────────────────────────────────────────────────────────────────────────────────┘
                                 (desktop)
┌─ bottom panel, full width ────────────────────────────────────────────────────────────┐
│ [Konsole — ~/projects] [Firefox — Arch Wiki] [Dolphin — Downloads] [Steam]             │
└───────────────────────────────────────────────────────────────────────────────────────┘
```
- **Top panel**: the usual Plasma panel contents (launcher, pager, system tray, clock, show desktop),
  moved to the top edge. No task manager here.
- **Bottom panel**: full width, only the Task Manager, set to show **names, not just icons**
  (`iconsOnly=false`), no grouping (`groupingStrategy=0`, so every window shows its own title), all
  desktops, one row. When too many windows are open to fit, Plasma shortens titles to keep each
  button visible; full titles are guaranteed only while they fit. The toolbox has a "two rows when
  crowded" option.
- **Monitor widgets** (installer toggle, default on): Plasma System Monitor widgets in the top panel,
  right side, text-only face, one per device:
  - one per **physical CPU** (socket, not core): usage %, average clock in GHz, average temperature;
  - one per **GPU**: usage %, temperature.

### How the widgets are built
- A one-time first-login script, `samurai-plasma-layout`, autostarts from `/etc/skel` and removes its
  own autostart entry when done. It:
  1. counts sockets (`lscpu -p=SOCKET`) and GPUs (the sensors ksystemstats exposes, from
     `kstatsviewer --list`);
  2. writes a Plasma layout script with one System Monitor widget per device, using the sensor ids it
     found;
  3. applies it with `qdbus6 org.kde.plasmashell /PlasmaShell org.kde.PlasmaShell.evaluateScript`.
- Sensors to use (confirm the exact ids with `kstatsviewer --list` in the M7 VM spike):
  `cpu/all/usage`, `cpu/all/averageFrequency`, `cpu/all/averageTemperature`; `gpu/gpuN/usage`,
  `gpu/gpuN/temperature`. ksystemstats reads NVIDIA via `nvidia-smi` and AMD/Intel via sysfs.
- **Multi-socket gap**: ksystemstats has per-core and all-CPU sensors, but no per-socket usage or clock
  sensor. On single-socket machines (all of ours) `cpu/all/*` is exactly "per CPU". For multi-socket
  machines the spike chooses one of two options: per-socket temperature from lm_sensors (package
  temperature per socket) plus all-CPU usage and clock, or a small ksystemstats plugin that averages
  per socket (C++, maintained by us). The first is the v1 fallback.
- Same script also on demand: toolbox → Desktop → "Rebuild panel widgets". After a GPU change (spec
  07 fingerprint) the notifier offers it too, so a GPU swap updates the widgets.

## Speed-first effects (installer toggle "reduced effects", default on)
Written to `/etc/xdg/kwinrc` and `/etc/xdg/kdeglobals` defaults (users can change them in System
Settings; our values are only the starting point):
- Animations off: `AnimationDurationFactor=0` (instant).
- Off: blur, background contrast, translucency, wobbly windows, magic lamp, window open/close (scale),
  minimise (squash), maximise animation, sliding and fading popups, dim screen, login/logout fades.
- Kept: Overview, Desktop Grid and Present Windows. They cost nothing until you open them.
- Turning the toggle off in the toolbox restores KDE's own defaults.

## Other KDE defaults
- File indexing (Baloo): file names only, no content indexing. Content indexing is a known source of
  I/O and CPU spikes.
- Wayland session only. NVIDIA gets the kernel parameters from spec 07.
- Discover for Flatpak only (no PackageKit; spec 04).
- Plasma's Welcome Center never starts by itself (`/etc/xdg/plasma-welcomerc`: a version already
  seen, no update page); the Samurai welcome opens instead. The app stays in the menu.

## Samurai desktop dashboard (14b) — opt-in desktop surface
`pkgbuilds/samurai-desktop`: the desktop surface becomes a configurable
dashboard of QML plasmoid tiles. Windows, panels, shortcuts and the Plasma
launcher stay exactly as they are (Genor 2026-12-03: no custom launcher).
Never applied without asking — the installer profile key `[kde]
samurai_desktop` (default `false`), the toolbox (`samurai desktop apply`) or
`samurai-desktop apply` directly; installing the package changes nothing.

### Tiles
| Tile | Plasmoid | Notes |
|------|----------|-------|
| Console | `org.samurai.desktop.console` | Embeds Konsole's KPart (`konsolepart`) through the C++ QML module `org.samurai.desktop.terminal` (`SamuraiTerminal`). Tabs; per-tab command. Without the KPart it opens real Konsole windows instead — it never fakes a terminal. |
| SSH | `org.samurai.desktop.ssh` | Host grid read from the user's `~/.ssh/config` (alias, hostname, user, port; `Include` one level deep). No passwords or private keys are stored, printed or read; sessions run `ssh <alias>` through the user's agent. Switching hosts = switching tabs. |
| Clock/calendar | `org.kde.plasma.calendar` | KDE's own widget. External calendars (Nextcloud, Google) connect through Akonadi in System Settings, as usual. |
| Launchers | `org.samurai.desktop.launchers` | Pinned desktop-file ids (IDEs, AI CLIs) from the config plus docker/podman running/stopped counts from `samurai-tile-status` (read-only `ps` listings). |
| Email | `org.samurai.desktop.email` | Opens the real Thunderbird at the inbox. There is no real inbox embed — the tile does not fake one. |
| Logs (optional) | `org.samurai.desktop.logs` | `journalctl -f` and pacman history as real Konsole sessions. Off by default (`tiles` config list). |

### How it is applied
- `samurai-desktop` (Python) parses `/etc/samurai/desktop.toml` (system
  defaults) overridden by `~/.config/samurai/desktop.toml` (tiles, pinned
  apps, ssh patterns, console shell). It also writes the resolved SSH host
  list into the SSH tile config (`writeConfig hosts`).
- The "no desktop icons" step switches the desktop containment plugin from
  `org.kde.plasma.folder` to `org.kde.desktopcontainment` in
  `plasma-org.kde.plasma.desktop-appletsrc` (line-based edit, plasmashell
  stopped) and takes a `.samurai-desktop-backup` the first time it does.
- The tiles are then added through the Plasma scripting API (`qdbus6 …
  evaluateScript`); panels are never touched, so the two-panel Samurai
  layout from `samurai-plasma-layout` survives.
- New users get it at first login via the skel autostart entry, which
  postinstall installs only when the profile asked for it, and which
  removes itself after success (same pattern as `samurai-plasma-layout`).
- `samurai-desktop remove` (also run by `pre_remove` on package removal)
  restores the backed-up appletsrc — plain KDE, icons and everything.
- Wallpaper/theme: unchanged from `samurai-settings-kde`; no duplicate.

### Testing
- `tests/unit/test_desktop_layout.py`: config merge, SSH host list (no
  secrets in output), appletsrc transform round trip, tile script.
- `ci/test-desktop.sh`: Xvfb offscreen render of every tile through
  plasmoidviewer, terminal plugin built with `-Werror`; shellcheck on the
  shell bits; qmllint recorded.
- VM: applying the layout by keyboard and removing the package restoring
  plain KDE (`tests/vm/test_desktop_dashboard.py`).
