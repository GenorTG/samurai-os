# Running real apps inside our own surfaces

**Proven on 2026-12-19** on stealth-dragon (KWin Wayland, NVIDIA, 125 % scaling) with Caprine
and Whatsie. Genor: "works fucking amazing ... we'd use it more possibly".

A Qt item can be a small Wayland compositor (`QtWayland.Compositor`, package `qt6-wayland`).
An app started with `WAYLAND_DISPLAY=<our socket>` draws inside that item: the real app with
its own login, no KWin window, no taskbar entry, impossible to drag away. Prototype:
`docs/app-embedding/spike.qml`.

Use it for: messengers as tabs, and possibly any tool or dashboard app we want inside a widget.

## What made it work
- `XdgShell` + one `ui/AppSurface.qml` (a `WaylandQuickItem`, see "No Qt shell integration") per toplevel; menus are our own `ui/AppPopup.qml`.
- `XdgDecorationManagerV1` with `ServerSideDecoration`: apps drop their own title bars.
- Fractional screen scale: the output advertises the next whole scale (`appScale`), apps are told
  nothing else, and the item stays at the widget's size. Do not force a fractional scale in the app
  (`--force-device-scale-factor`, `QT_SCALE_FACTOR`): Qt's compositor has no fractional scale, and
  Electron then read pointer coordinates as physical pixels (a click at 400,200 arrived at 200,100)
  and clipped its menus. Checked at output scale 2 in a headless KWin: clicks exact, three menu levels.
- `QTest` waits do not flush a compositor's clients: keep something repainting in a compositor test.
- Electron needs `--ozone-platform=wayland`.
- Keep the offsets above the view whole physical pixels.

## Buffers: linux-dmabuf, never EGLStream (2026-12-19)
By default Qt's compositor offers NVIDIA clients only `wl_eglstream_display`. Every frame then left a
`sync_file` descriptor open in the host and in the app (about 60 per second with a GL or Qt client);
plasmashell held 809 of them when it died at its 1024 limit. With
`QT_WAYLAND_HARDWARE_INTEGRATION=linux-dmabuf-unstable-v1` the count stays flat. The variable must be in
plasmashell's environment before the compositor is made (`environment/50-samurai-desktop.conf`).
Measure: host and client in `kwin_wayland --virtual`, count `sync_file` in `/proc/<pid>/fd` every 5 s.
On this path NVIDIA and Mesa clients both draw; the Telegram software-rendering workaround has not
been retested.

## In the Messaging widget (2026-12-19)
`ui/AppCompositor.qml` (owned by the desktop, made on first use) and `code/embed-run.sh`.
- A compositor created after the window is up works (tested in a headless KWin on the laptop).
- Telegram draws nothing with NVIDIA EGL ("Failed to create QRhi"): it runs on Mesa software.
- Test with the screen locked: `kwin_wayland --virtual`, then read surface state; no screenshots of chats.

## Menus and theme (2026-12-19)
- Do not use `autoCreatePopupItems`: Qt places menus at the unconstrained spot (no flip, slide or resize) and
  ignores the shadow margin, so submenus land outside the widget. `code/popup-place.js` applies the rules.
- Popups need `focusOnClick: false`: moving keyboard focus to a menu makes the app close all its menus.
- GTK (Electron menu bars, Thunderbird) takes `gtk-theme` from gsettings on Wayland and ignores the dark
  colour scheme: `embed-run.sh` sets `GTK_THEME=Adwaita:dark`. Read at app start, not switched live.
- Test clicks with `qmltestrunner` (`mouseClick`) in `kwin_wayland --virtual`; a throwaway
  `--user-data-dir` for Electron, never the user's running apps.

## Login start and moving in (2026-12-20)
- With a Messaging widget on a Samurai desktop, enabled messengers start inside it at login
  (`Dashboard.qml` -> `messenger-gate autostart`). Their autostart units, ours or the apps' own, ask
  `messenger-gate outside` through an `ExecCondition` drop-in and are skipped; no user file is edited.
  Without the widget, the desktop or the dmabuf variable they start in the tray as before.
- A prefix drop-in cannot do this: `app-.service.d` also matches apps started from the menu.
- "Move it here" signals the main process only. Signalling Electron's helpers with it crashes it (SIGTRAP).
- A window smaller or larger than the area is scaled uniformly, never stretched (Caprine refuses < 400 px).

## Stale picture and quitting (2026-12-20)
- Qt 6.12 can keep a surface's scene graph node scaled for an earlier buffer (size changed while the
  view was hidden, or during the first map): item, buffer and geometry numbers all look right, the app is
  drawn magnified until a tab switch. Fix: drop and rebuild the node (`paintEnabled`) after a size or
  change. Keeping views visible with `opacity: 0` did not help, nor did `update()`. Check pixels, not sizes.
  Rebuild only after a size change (at once on show if it happened while hidden): rebuilding on every
  show drew the app, blanked it for 50 ms and drew it again on each tab switch.
- Caprine and Vesktop move their main process to `app-<name>-<pid>.scope`: never `systemctl stop` the
  embed unit first (it holds only helpers); `embed-run.sh stop` signals the main process.

## Hidden apps draw nothing (2026-12-20)
- Qt sends frame callbacks to every surface with a view on the `WaylandOutput`, visible or not. A hidden
  `AppSurface` (and its subsurfaces) sets `output = null`; shown again it rejoins and the app goes on.
- A closed widget has no views at all. Apps keep running (timers, network, D-Bus: notifications, tray, unread).
- Measured in a container (headless KWin, RTX 3090, scale 1 and 1.25), app on a hidden tab, before -> after:
  Electron 60 -> 0 fps, desktop process 5-7 % -> 0 %, app 7-10 % -> 0 % of a core; Qt on Mesa software
  60 -> 0 fps, app 66 % -> 0 %.

## No Qt shell integration (2026-12-20)
- Never use `ShellSurfaceItem`. On `xdg_toplevel.set_maximized` / `set_fullscreen` its integration reads
  `view->output()` unchecked (qtwayland 6.12.1, `qwaylandxdgshellintegration.cpp:151-185`). Hidden views
  have no output, so any app that asks while hidden (Thunderbird remembering a maximized window, at
  "Move it here") took plasmashell down. `AppSurface` is a `WaylandQuickItem`; the pane answers the requests.
- Proven in a GPU container (headless KWin, real Thunderbird 162 with a throwaway profile): old code
  segfaults, new code keeps running; Qt clients asking maximized, fullscreen and both in a row too.

## Not solved or not tested yet
- A single-instance app already running outside must be quit first, tray included.
- Whatsie ignored the requested size on first map (2200x1520 for 1375x890).
- Caprine warns that Wayland ozone does not work with Vulkan.
- Clipboard, file dialogs, IME, drag and drop, notifications, calls: check each per app.
- X11-only apps would need Xwayland inside the compositor.
- A compositor crash takes its host process and every app in it: decide between plasmashell
  and a separate helper before shipping.
