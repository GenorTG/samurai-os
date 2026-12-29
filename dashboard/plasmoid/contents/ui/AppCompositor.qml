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
import "../code/tag.js" as Tag

WaylandCompositor {
    id: comp
    socketName: "samurai-embed"

    property var hostWindow: null
    // Apps draw at the next whole scale and the desktop shrinks the picture. Qt's compositor has
    // no fractional scale: forcing 1.25 in an app put its clicks and menus in the wrong place.
    property int appScale: 1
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

    // Unread counts from the windows' titles ("(3) ..."), for every embedded messenger that puts
    // one there (Discord/Vesktop, Slack, Element, Caprine...). Only the leading number is taken;
    // the title itself is never stored, logged or sent. samurai-desktopd reads the file the
    // staging call writes (desktopd/src/messaging.rs title_counts) and the taskbar shows the sum.
    readonly property var messengerIds: ["whatsie", "signal", "telegram", "vesktop", "discord", "element", "caprine", "slack", "thunderbird"]
    property string published: ""
    property int quiet: 0
    function leadingCount(title) {
        const m = /^\s*[\(\[](\d{1,4})\+?[\)\]]/.exec(String(title || ""))
        return m ? parseInt(m[1]) : 0
    }
    function titleCounts() {
        const out = {}
        for (let i = 0; i < surfaces.count; i++) {
            const t = surfaces.get(i).toplevel
            if (!t) continue
            const id = String(t.appId).toLowerCase()
            for (let k = 0; k < messengerIds.length; k++) {
                if (id.indexOf(messengerIds[k]) < 0) continue
                const n = leadingCount(t.title)
                if (n > (out[messengerIds[k]] || 0)) out[messengerIds[k]] = n
                break
            }
        }
        return out
    }
    function publishCounts() {
        const text = JSON.stringify({ counts: titleCounts() })
        // unchanged: rewrite only as a heartbeat (desktopd drops a file older than 90 s)
        if (text === published && ++quiet < 15) return
        quiet = 0
        published = text
        Tag.stage("embedcounts", text)
    }
    Timer { interval: 2000; running: true; repeat: true; onTriggered: comp.publishCounts() }

    WaylandOutput {
        sizeFollowsWindow: true
        scaleFactor: comp.appScale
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
