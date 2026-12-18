/*
SPDX-FileCopyrightText: 2026 Samurai OS contributors
SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

A context menu that stays on screen: a plain Controls.Menu opens next to the pointer and was
cut off at the bottom of the screen. With margins the popup is moved back inside the window, and a
menu taller than the window gets the window's height and scrolls.
*/
import QtQuick
import QtQuick.Controls as Controls

Controls.Menu {
    id: menu
    // The desktop window spans the whole screen; the bars cover its top and bottom strips. The menu
    // keeps inside the part the desktop actually shows (the item named "samuraiDesktop").
    readonly property Item area: {
        for (let it = menu.parent; it; it = it.parent)
            if (it.objectName === "samuraiDesktop") return it
        return null
    }
    readonly property real winH: Controls.Overlay.overlay ? Controls.Overlay.overlay.height : 100000
    readonly property real topEdge: area ? Math.max(0, area.mapToItem(null, 0, 0).y) : 0
    readonly property real bottomEdge: area ? Math.min(winH, area.mapToItem(null, 0, area.height).y) : winH
    margins: 8
    topMargin: topEdge + 8
    bottomMargin: (winH - bottomEdge) + 8
    height: Math.min(implicitHeight, bottomEdge - topEdge - 16)
}
