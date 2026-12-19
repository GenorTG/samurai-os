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

    function drop(toplevel) {
        for (let i = 0; i < surfaces.count; i++)
            if (surfaces.get(i).toplevel === toplevel) { surfaces.remove(i); return }
    }

    WaylandOutput {
        sizeFollowsWindow: true
        window: comp.hostWindow
    }

    XdgDecorationManagerV1 { preferredMode: XdgToplevel.ServerSideDecoration }

    XdgShell {
        onToplevelCreated: (toplevel, xdgSurface) => {
            comp.surfaces.append({ toplevel: toplevel, xdg: xdgSurface })
            xdgSurface.surface.surfaceDestroyed.connect(() => comp.drop(toplevel))
        }
    }
}
