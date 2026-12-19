# Multi-display widget desktop

## Audit (before this work)
- A new screen got Plasma's stock folder desktop: our look-and-feel did not name a containment for new screens.
- One Dashboard runs per screen, but all shared one layout file and one set of duties (heartbeat, request file, title).
- Insets mixed global `screenGeometry` with screen-local `availableScreenRect`, so non-primary screens were laid out wrongly.
- Three fixed columns: unreadable on a portrait screen.

## Design
- Per screen, one mode: `main` (the main widgets; several screens set to it mirror each other), `own` (its own widgets), `off` (no widgets).
- Defaults: primary `main`, others `own` (Clock, Monitor, Media).
- Remembered per monitor set in `~/.config/samurai/displays.json`; a screen seen in another set keeps its setting.
- Main widgets stay in `dashboard.json`; `main` follows whichever screen is primary.
- One leader instance handles requests, heartbeat and title; instances talk through `code/screens.js` (no polling).
- Columns by width: 3 (>= 900 px), 2 (>= 520 px), 1. Stored widget spans are not changed.

## Use
Right-click the desktop, "Screens (which widgets where)…". Widget settings have "Move to screen N".

## Verified in the VM (QEMU virtio-vga, 3 virtual outputs)
Defaults; mirror and off; own layout and moving a widget; unplug and replug; primary change;
scale 1.25; portrait rotation; settings kept across a plasmashell restart; unit tests.

## Not verified
- Real hardware: EDID names and serials, mixed-DPI panels, cables and docks, DPMS, wake from sleep.
- Pointer clicks in the Screens dialog and "Move to screen" buttons (driven through the request file).
- Dragging a Konsole window onto a console on another screen.
- One console mirrored on two screens of different size (the smaller view may be cropped).

## Limits
- Top bar and taskbar exist on the primary screen only. Wallpaper is not handled per screen.
- A screen that already got the folder desktop before this update keeps it. Change it on that screen in
  "Desktop and Wallpaper" > Layout > Samurai desktop (menu path not tested).
