/*
SPDX-FileCopyrightText: 2026 Samurai OS contributors
SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

The desktop's scroll bar: a thin rounded handle, no track, hidden until the view scrolls or the
pointer is near it. The stock Plasma bar is a wide striped column that sat on top of the text and
lines of every widget.
*/
import QtQuick
import QtQuick.Controls as Controls

Controls.ScrollBar {
    id: bar

    DesktopPalette { id: pal }

    implicitWidth: pal.gw(8)
    padding: 2
    minimumSize: 0.08
    // show while moving, being dragged, or hovered; otherwise out of the way
    opacity: size >= 1 ? 0 : (active || hovered || pressed ? 1 : 0)
    Behavior on opacity { NumberAnimation { duration: 180 } }
    policy: Controls.ScrollBar.AsNeeded

    background: null
    contentItem: Rectangle {
        implicitWidth: 4
        implicitHeight: pal.gw(24)
        radius: width / 2
        color: bar.pressed ? pal.accent : Qt.rgba(pal.text.r, pal.text.g, pal.text.b, bar.hovered ? 0.55 : 0.32)
    }
}
