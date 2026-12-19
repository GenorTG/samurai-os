/*
SPDX-FileCopyrightText: 2026 Samurai OS contributors
SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

The Samurai mark: a hexagon with an S; `fill` 0..1 floods the S with the accent from the middle
outwards. Drawn in a 30x30 grid and scaled to the item, so it stays centred at any size.
*/
import QtQuick

Canvas {
    id: mark

    property real fill: 0
    property color accent
    property color ink

    onFillChanged: requestPaint()
    onAccentChanged: requestPaint()
    onInkChanged: requestPaint()
    onWidthChanged: requestPaint()
    onHeightChanged: requestPaint()

    function sPath(c) {
        const r = 5.4
        c.beginPath()
        c.arc(15, 15 - r, r, -35 * Math.PI / 180, -270 * Math.PI / 180, true)
        c.arc(15, 15 + r, r, -90 * Math.PI / 180, 145 * Math.PI / 180, false)
    }
    onPaint: {
        const c = getContext("2d")
        c.reset()
        c.scale(width / 30, height / 30)
        c.lineCap = "round"
        c.lineJoin = "round"
        c.beginPath()
        for (let k = 0; k < 6; k++) {
            const a = (60 * k - 90) * Math.PI / 180
            const x = 15 + 13 * Math.cos(a), y = 15 + 13 * Math.sin(a)
            if (k === 0) c.moveTo(x, y); else c.lineTo(x, y)
        }
        c.closePath()
        c.strokeStyle = mark.accent
        c.lineWidth = 1.8
        c.stroke()
        c.lineWidth = 3
        c.strokeStyle = mark.ink
        sPath(c)
        c.stroke()
        if (fill > 0.001) {
            const h = fill * 26
            c.save()
            c.beginPath()
            c.rect(0, 15 - h / 2, 30, h)
            c.clip()
            c.strokeStyle = mark.accent
            sPath(c)
            c.stroke()
            c.restore()
        }
    }
    Component.onCompleted: requestPaint()
}
