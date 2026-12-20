/*
SPDX-FileCopyrightText: 2026 Samurai OS contributors
SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

A widget's hover and focus border. A thick plain ring, with the accent flowing into it: from the
bottom-left corner up, across and down to the bottom-right one, and from the bottom-right corner
along the bottom to the bottom-left one. Both go clockwise and arrive together at progress 1.

Cheap on purpose: nothing is repainted. The same bordered rectangle is shown through four
clipping strips, one per side, and only their length changes.
*/
import QtQuick

Item {
    id: ring

    property real progress: 0       // 0..1
    property color base
    property color accent
    property real radius: 0
    property int thickness: 4

    // how far the long way round (left, top, right) has got
    readonly property real travelled: progress * (width + 2 * height)
    readonly property real leftLen: Math.max(0, Math.min(height, travelled))
    readonly property real topLen: Math.max(0, Math.min(width, travelled - height))
    readonly property real rightLen: Math.max(0, Math.min(height, travelled - height - width))
    readonly property real bottomLen: progress * width
    readonly property real strip: Math.max(thickness, radius)

    Rectangle {
        anchors.fill: parent
        color: "transparent"
        radius: ring.radius
        border.width: ring.thickness
        border.color: ring.base
    }

    component Flow: Item {
        clip: true
        visible: width > 0 && height > 0
        Rectangle {
            x: -parent.x
            y: -parent.y
            width: ring.width
            height: ring.height
            color: "transparent"
            radius: ring.radius
            border.width: ring.thickness
            border.color: ring.accent
        }
    }
    Flow { objectName: "flowLeft"; y: ring.height - ring.leftLen; width: ring.strip; height: ring.leftLen }
    Flow { objectName: "flowTop"; width: ring.topLen; height: ring.strip }
    Flow { objectName: "flowRight"; x: ring.width - ring.strip; width: ring.strip; height: ring.rightLen }
    Flow { objectName: "flowBottom"; x: ring.width - ring.bottomLen; y: ring.height - ring.strip
           width: ring.bottomLen; height: ring.strip }
}
