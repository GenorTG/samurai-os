/*
SPDX-FileCopyrightText: 2026 Samurai OS contributors
SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

The one tooltip of the Samurai UI. The attached `ToolTip.visible/text` form opens at the pointer,
on top of the thing being pointed at: it covers the button, so it cannot be clicked (a recurring
complaint, 2026-12-18). This one sits below its item, clear of the pointer; near the bottom of a
tall window it sits above instead. Declare it inside the item it describes:

    Tip { shown: mouse.containsMouse; text: "What this does" }
*/
import QtQuick
import QtQuick.Controls as Controls

Controls.ToolTip {
    id: tip

    property bool shown: false
    readonly property Item anchorItem: parent

    visible: shown
    delay: 450
    timeout: -1

    // below the item with a gap; above it only when the window is tall and the item sits low
    readonly property real winH: anchorItem && anchorItem.Window.window ? anchorItem.Window.window.height : 0
    readonly property real winW: anchorItem && anchorItem.Window.window ? anchorItem.Window.window.width : 0
    readonly property real itemBottom: anchorItem ? anchorItem.mapToItem(null, 0, anchorItem.height).y : 0
    readonly property bool above: winH > 300 && itemBottom + implicitHeight + 16 > winH

    y: anchorItem ? (above ? -implicitHeight - 8 : anchorItem.height + 8) : 0
    x: {
        if (!anchorItem) return 0
        const centred = (anchorItem.width - implicitWidth) / 2
        if (winW <= 0) return centred
        const left = anchorItem.mapToItem(null, centred, 0).x
        const shift = left < 4 ? 4 - left : (left + implicitWidth > winW - 4 ? winW - 4 - left - implicitWidth : 0)
        return centred + shift
    }
}
