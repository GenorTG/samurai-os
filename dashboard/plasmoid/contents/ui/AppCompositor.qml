/*
SPDX-FileCopyrightText: 2026 Samurai OS contributors
SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

A small Wayland display server inside the desktop, so a real app can live in a widget: it
has no window of its own and no taskbar entry (docs/APP-EMBEDDING.md). It is created once,
on first use, and outlives the widget's views, so closing the widget does not close the app.
*/
import QtQuick
import QtWayland.Compositor
import QtWayland.Compositor.XdgShell

WaylandCompositor {
    id: comp
    socketName: "samurai-embed"

    property var hostWindow: null
    readonly property ListModel surfaces: ListModel {}

    readonly property ListModel popups: ListModel {}

    // An app can destroy a window or menu and keep its wl_surface (hiding to the tray): the
    // entry then holds null. surfaceDestroyed alone never removed those.
    function prune() {
        for (let i = surfaces.count - 1; i >= 0; i--)
            if (!surfaces.get(i).toplevel || !surfaces.get(i).xdg) surfaces.remove(i)
        for (let i = popups.count - 1; i >= 0; i--)
            if (!popups.get(i).popup || !popups.get(i).xdg) popups.remove(i)
    }
    function track(xdgSurface) {
        xdgSurface.surface.surfaceDestroyed.connect(() => Qt.callLater(comp.prune))
    }

    WaylandOutput {
        sizeFollowsWindow: true
        window: comp.hostWindow
    }

    XdgDecorationManagerV1 { preferredMode: XdgToplevel.ServerSideDecoration }

    XdgShell {
        onToplevelCreated: (toplevel, xdgSurface) => {
            comp.prune()
            comp.surfaces.append({ toplevel: toplevel, xdg: xdgSurface })
            comp.track(xdgSurface)
        }
        onPopupCreated: (popup, xdgSurface) => {
            comp.prune()
            comp.popups.append({ popup: popup, xdg: xdgSurface })
            comp.track(xdgSurface)
        }
    }
}
