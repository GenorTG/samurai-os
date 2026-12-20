/*
SPDX-FileCopyrightText: 2026 Samurai OS contributors
SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

The one place that decides who a scroll gesture belongs to. It lies over the widget grid and
sees every wheel event first.

With no widget focused (WidgetFocus.qml) the wheel always scrolls the desktop, whatever is under
the pointer. With one focused, the wheel over it goes to that widget's insides:
 - an inner list that could still move is scrolled here;
 - a "wheelRaw: true" item (terminal, embedded app, calendar): the event is declined, so it
   falls through to that item;
 - nothing there wants it: the desktop.
A gesture stays where it started until the wheel is quiet for idleMs; leaving the focused widget
hands it to the desktop. "wheelStop: true" marks an overlay nothing below may be reached through.
*/
import QtQuick

MouseArea {
    id: gate
    property Flickable desktop: null    // the grid
    property Item content: null         // the widgets, inside the grid
    property int idleMs: 350            // longer than the gap between notches of a steady wheel
    property real notch: 200            // pixels per wheel notch
    property real touchGain: 2.5        // touchpad pixels to page pixels

    property Item focusItem: null       // the focused widget's cell, null = none
    readonly property bool busy: quiet.running   // the desktop is being scrolled

    onFocusItemChanged: gate.owner = null

    property var owner: null            // Flickable or wheelRaw item the gesture started on
    property double last: 0

    acceptedButtons: Qt.NoButton        // clicks, drags and hover are not ours
    onWheel: (wheel) => wheel.accepted = gate.take(wheel.x, wheel.y, wheel.pixelDelta.y, wheel.angleDelta.y)

    // false: not ours, let it fall through to the item below
    function take(x, y, pixelY, angleY) {
        const now = Date.now()
        // Qt on Wayland gives a mouse wheel pixels too (about 15 a notch, at 120 units), so pixels
        // do not mean touchpad. A touchpad's angle is 12 x its pixels (qwaylandinputdevice.cpp).
        const stepped = pixelY === 0 || Math.abs(angleY - 12 * pixelY) > 14
        const d = stepped ? angleY / 120 * gate.notch : pixelY * gate.touchGain
        const inside = !!gate.focusItem && gate.focusItem.contains(gate.focusItem.mapFromItem(gate, x, y))
        if (now - gate.last > gate.idleMs || !gate.owner)
            gate.owner = (inside && gate.consumerAt(gate.focusItem, x, y, d)) || gate.desktop
        else if (!inside)
            gate.owner = gate.desktop
        gate.last = now
        const t = gate.owner
        if (t.wheelRaw === true) {
            if (t.contains(t.mapFromItem(gate, x, y))) return false
            return true             // still in the widget, beside it: nothing moves
        }
        if (t === gate.desktop) quiet.restart()
        if (d !== 0)
            gate.scroll(t, d, stepped)
        return true
    }

    // The topmost thing under the point that wants the wheel: an item, false for "nothing
    // below this counts", or null.
    function consumerAt(item, x, y, d) {
        const kids = Array.from(item.children).reverse().sort((a, b) => b.z - a.z)
        for (const c of kids) {
            if (!c.visible || !c.contains(c.mapFromItem(gate, x, y)))
                continue
            const hit = gate.consumerAt(c, x, y, d)
            if (hit !== null)
                return hit
            if (c.wheelRaw === true || gate.canScroll(c, d))
                return c
            if (c.wheelStop === true)
                return false
        }
        return null
    }

    // a Flickable that can still move this way (d > 0 = towards the top)
    function canScroll(it, d) {
        if (d === 0 || it.contentY === undefined || it.interactive !== true)
            return false
        const r = gate.range(it)
        return d > 0 ? it.contentY > r.min + 0.5 : it.contentY < r.max - 0.5
    }

    function range(it) {
        const min = it.originY - it.topMargin
        return { min: min, max: Math.max(min, it.originY + it.contentHeight + it.bottomMargin - it.height) }
    }

    function scroll(t, d, stepped) {
        const r = gate.range(t)
        // notches add up: a turn during the glide starts from where the glide was going
        const from = stepped && glide.running && glide.target === t ? glide.to : t.contentY
        const to = Math.max(r.min, Math.min(r.max, from - d))
        glide.stop()
        t.cancelFlick()
        if (!stepped) {             // a touchpad is already smooth: follow the finger
            t.contentY = to
            return
        }
        glide.target = t
        glide.from = t.contentY
        glide.to = to
        glide.start()
    }

    Timer { id: quiet; interval: gate.idleMs }

    NumberAnimation {
        id: glide
        property: "contentY"
        duration: 100
        easing.type: Easing.OutQuad
    }
}
