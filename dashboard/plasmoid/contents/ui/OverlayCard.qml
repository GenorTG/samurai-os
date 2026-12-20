/*
SPDX-FileCopyrightText: 2026 Samurai OS contributors
SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

A modal card drawn inside the desktop surface instead of a window of its own.

QtQuick Controls dialogs open a separate window, and this item lives in the desktop
window -- the full-screen, always-bottom layer that KWin never raises. A dialog parented
to it is placed behind the desktop, so nothing appears and the action looks broken.

Drawing the card in the same scene sidesteps window stacking completely: it is always
visible, it dims the workspace behind it, and Escape or a click outside closes it.
*/
import QtQuick
import QtQuick.Controls as Controls
import QtQuick.Layouts

Item {
    id: root

    DesktopPalette { id: pal }

    property bool shown: false
    property string title: ""
    property string subtitle: ""
    property real cardHeight: pal.gw(440)
    default property alias cardContent: body.data

    signal closed()

    anchors.fill: parent
    visible: shown
    z: 1000
    focus: shown

    function open() {
        root.shown = true
        root.forceActiveFocus()
    }

    function close() {
        if (!root.shown)
            return
        root.shown = false
        root.closed()
    }

    Keys.onEscapePressed: root.close()

    // dimmed workspace, and a click outside the card closes
    Rectangle {
        anchors.fill: parent
        color: pal.bg
        opacity: 0.62
        MouseArea {
            anchors.fill: parent
            onClicked: root.close()
        }
    }

    Rectangle {
        id: card
        anchors.centerIn: parent
        width: Math.min(pal.gw(460), root.width - 40)
        height: Math.min(root.cardHeight, root.height - 60)
        radius: pal.r(12)
        color: pal.surface
        border.width: pal.borderWidth
        border.color: pal.edge

        ColumnLayout {
            anchors.fill: parent
            anchors.margins: 1
            spacing: 0

            Rectangle {
                Layout.fillWidth: true
                implicitHeight: pal.gw(44)
                color: pal.surfaceHi
                radius: pal.r(12)

                // square off the bottom so the header reads as part of the card
                Rectangle {
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.bottom: parent.bottom
                    height: pal.gw(14)
                    color: parent.color
                }

                Column {
                    anchors.left: parent.left
                    anchors.leftMargin: 16
                    anchors.right: parent.right
                    anchors.rightMargin: pal.gw(44)
                    anchors.verticalCenter: parent.verticalCenter

                    Controls.Label {
                        width: parent.width
                        elide: Text.ElideRight
                        text: root.title
                        color: pal.text
                        font.pixelSize: pal.fw(13)
                        font.bold: true
                    }
                    Controls.Label {
                        width: parent.width
                        elide: Text.ElideRight
                        visible: root.subtitle !== ""
                        text: root.subtitle
                        color: pal.dim
                        font.pixelSize: pal.fw(10)
                    }
                }

                Controls.ToolButton {
                    anchors.right: parent.right
                    anchors.rightMargin: 8
                    anchors.verticalCenter: parent.verticalCenter
                    width: pal.gw(28)
                    height: pal.gw(28)
                    text: "\u2715"
                    font.pixelSize: pal.fw(12)
                    onClicked: root.close()
                }
            }

            Item {
                id: body
                Layout.fillWidth: true
                Layout.fillHeight: true
                Layout.margins: 12
            }
        }
    }
}
