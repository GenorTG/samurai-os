# Running real apps inside our own surfaces

**Proven on 2026-12-19** on stealth-dragon (KWin Wayland, NVIDIA, 125 % scaling) with Caprine
and Whatsie. Genor: "works fucking amazing ... we'd use it more possibly".

A Qt item can be a small Wayland compositor (`QtWayland.Compositor`, package `qt6-wayland`).
An app started with `WAYLAND_DISPLAY=<our socket>` draws inside that item: the real app with
its own login, no KWin window, no taskbar entry, impossible to drag away. Prototype:
`docs/app-embedding/spike.qml`.

Use it for: messengers as tabs, and possibly any tool or dashboard app we want inside a widget.

## What made it work
- `XdgShell` + one `ui/AppSurface.qml` per toplevel; menus are our own `ui/AppPopup.qml`.
- `XdgDecorationManagerV1` with `ServerSideDecoration`: apps drop their own title bars.
- Sharpness at fractional scale: ask the app for the area in physical pixels, make it draw at
  the real scale (`--force-device-scale-factor` for Electron, `QT_SCALE_FACTOR` for Qt) and
  shrink the item by `1/scale`. `Screen.devicePixelRatio` says 2 at 125 %, so pass the real one.
- Electron needs `--ozone-platform=wayland`.
- Keep the offsets above the view whole physical pixels.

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

## Not solved or not tested yet
- A single-instance app already running outside must be quit first, tray included.
- Whatsie ignored the requested size on first map (2200x1520 for 1375x890).
- Caprine warns that Wayland ozone does not work with Vulkan.
- Clipboard, file dialogs, IME, drag and drop, notifications, calls: check each per app.
- X11-only apps would need Xwayland inside the compositor.
- A compositor crash takes its host process and every app in it: decide between plasmashell
  and a separate helper before shipping.
