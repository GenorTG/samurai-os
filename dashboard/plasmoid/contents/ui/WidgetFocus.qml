/*
SPDX-FileCopyrightText: 2026 Samurai OS contributors
SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

Which widget has the focus, and everything that changes it. It lies over the whole desktop:

 - a press on a widget focuses it, a press anywhere else unfocuses (the press is only watched,
   never taken, so the widget still gets its click);
 - Esc unfocuses, unless the keyboard is in the focused widget's terminal or embedded app
   ("escOwn: true"), which need Esc themselves: click outside to leave those;
 - leaving the desktop for another window unfocuses;
 - hovering focuses after a delay (the widget's own ring counts it and calls focus()).

Only the focused widget gets the wheel (WheelGate.qml).
*/
import QtQuick
import QtQuick.Window

Item {
    id: root

    property Item content: null     // the widgets ("cell-N" children), inside viewport
    property Item viewport: null    // what of them is on screen
    property var panes: []
    property bool blocked: false    // arranging, enlarged or a dialog open: no focus

    property int index: -1
    property Item item: null        // the focused cell
    property string key: ""         // what was focused: a different widget in the slot is not it

    function keyOf(i) { const p = root.panes[i]; return p ? p.type + "\n" + p.title : "" }
    function cell(i) {
        const kids = root.content ? root.content.children : []
        for (let k = 0; k < kids.length; k++)
            if (kids[k].objectName === "cell-" + i) return kids[k]
        return null
    }
    function give(i) {
        const c = root.blocked ? null : root.cell(i)
        root.key = c ? root.keyOf(i) : ""
        root.item = c
        root.index = c ? i : -1
    }
    function clear() { root.give(-1) }

    // the widget under this point (our coordinates), or -1
    function at(x, y) {
        if (!root.viewport || !root.viewport.contains(root.viewport.mapFromItem(root, x, y))) return -1
        for (let i = 0; i < root.panes.length; i++) {
            const c = root.cell(i)
            if (c && c.contains(c.mapFromItem(root, x, y))) return i
        }
        return -1
    }

    // is the keyboard in something of the focused widget that uses Esc itself?
    readonly property bool escTaken: {
        let own = false
        for (let i = root.Window.activeFocusItem; i; i = i.parent) {
            if (i.escOwn === true) own = true
            if (i === root.item) return own
        }
        return false
    }

    onBlockedChanged: if (blocked) root.clear()
    onPanesChanged: if (root.index >= 0 && root.keyOf(root.index) !== root.key) root.clear()

    PointHandler {
        enabled: !root.blocked
        acceptedButtons: Qt.AllButtons
        onActiveChanged: if (active) root.give(root.at(point.position.x, point.position.y))
    }
    Shortcut {
        sequences: ["Escape"]
        enabled: root.index >= 0 && !root.escTaken
        onActivated: root.clear()
    }
    Connections {
        target: root.Window.window
        ignoreUnknownSignals: true
        function onActiveChanged() { if (root.Window.window && !root.Window.window.active) root.clear() }
    }
}
