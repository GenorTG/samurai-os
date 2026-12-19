/*
SPDX-FileCopyrightText: 2026 Samurai OS contributors
SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

A small bordered button for the console pane's header row. Every control there uses it so the
row reads as one line: same height, same border, same hover fill, text centred and elided.
*/
import QtQuick
import QtQuick.Controls as Controls
import QtQuick.Layouts

Controls.AbstractButton {
    id: btn

    property color textColor: pal.text
    property int pixelSize: pal.fw(10)

    DesktopPalette { id: pal }

    implicitHeight: pal.gw(28)
    implicitWidth: Math.max(pal.gw(28), label.implicitWidth + pal.gw(20))
    // never squeezed below its natural size: in a narrow widget the row shrinks its tab strip first
    Layout.minimumWidth: implicitWidth
    hoverEnabled: true
    opacity: enabled ? 1 : 0.45

    background: Rectangle {
        radius: pal.r(6)
        color: btn.down ? pal.surfaceHi : btn.hovered ? pal.surface : "transparent"
        border.width: 1
        border.color: btn.hovered ? pal.lineHot : pal.line
    }
    contentItem: Item {
        Text {
            id: label
            anchors.centerIn: parent
            width: Math.min(implicitWidth, parent.width - 16)
            text: btn.text
            color: btn.textColor
            font.pixelSize: btn.pixelSize
            elide: Text.ElideMiddle
            horizontalAlignment: Text.AlignHCenter
            verticalAlignment: Text.AlignVCenter
        }
    }
}
