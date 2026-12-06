/*
SPDX-FileCopyrightText: 2026 Samurai OS contributors
SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

The Samurai taskbar: the windows that are open, drawn in the desktop's own style.

It is a Plasma panel applet on purpose. The desktop surface sits *behind* normal windows,
so a taskbar drawn there would be covered by whatever you maximise; a panel is a layer
above them, which is what a taskbar has to be. Everything visible is ours: no Plasma task
manager widget, no Plasma theme background.

Left click focuses a window (or minimises it when it is already focused), middle click
closes it, right click offers the window's own actions.
*/
import QtQuick
import QtQuick.Layouts
import QtQuick.Controls as Controls
import org.kde.plasma.plasmoid
import org.kde.kirigami as Kirigami

import org.kde.taskmanager as TaskManager

PlasmoidItem {
    id: root

    DesktopPalette { id: pal }

    Layout.fillWidth: true
    Layout.preferredWidth: 0
    Layout.minimumWidth: 0

    preferredRepresentation: fullRepresentation

    readonly property color cSurfaceHi: pal.surfaceHi
    readonly property color cLine: pal.line
    readonly property color cText: pal.text
    readonly property color cDim: pal.dim
    readonly property color cAccent: pal.accent

    // This Plasma's TasksModel has per-attribute filters rather than a single `filter`
    // flag, so ask for every window on every desktop and screen and let the panel decide
    // what fits.
    TaskManager.TasksModel {
        id: tasks
        filterByVirtualDesktop: false
        filterByScreen: false
        filterByActivity: false
    }

    fullRepresentation: Item {
        id: bar

        RowLayout {
            anchors.fill: parent
            anchors.leftMargin: Kirigami.Units.smallSpacing
            anchors.rightMargin: Kirigami.Units.smallSpacing
            spacing: Kirigami.Units.smallSpacing

            // ---- show the desktop: the Samurai mark on the left of the taskbar
            Rectangle {
                Layout.preferredWidth: 40
                Layout.fillHeight: true
                Layout.topMargin: 4
                Layout.bottomMargin: 4
                radius: 8
                color: showDesktopMouse.containsMouse ? root.cSurfaceHi : "transparent"
                border.width: 1
                border.color: showDesktopMouse.containsMouse ? root.cLine : "transparent"

                Controls.Label {
                    anchors.centerIn: parent
                    text: "S"
                    color: pal.textOnAccent
                    font.pixelSize: 14
                    font.bold: true
                }
                Rectangle {
                    anchors.fill: parent
                    radius: 8
                    color: root.cAccent
                    opacity: 0.9
                    z: -1
                }
                MouseArea {
                    id: showDesktopMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    Controls.ToolTip.visible: showDesktopMouse.containsMouse
                    Controls.ToolTip.text: "Show the desktop"
                    onClicked: tasks.requestActivate(tasks.index(0, 0))
                }
            }

            // ---- the open windows
            ListView {
                id: list
                Layout.fillWidth: true
                Layout.fillHeight: true
                orientation: ListView.Horizontal
                spacing: 4
                clip: true
                model: tasks

                delegate: Rectangle {
                    id: button

                    readonly property bool hot: hover.containsMouse
                    readonly property bool activeWindow: model.IsActive === true
                    readonly property bool minimized: model.IsMinimized === true

                    width: Math.min(220, Math.max(130, label.implicitWidth + 46))
                    height: list.height - 8
                    y: 4
                    radius: 8
                    color: button.activeWindow ? pal.alpha(pal.accent, 0.20)
                         : button.hot ? root.cSurfaceHi : pal.surface
                    border.width: 1
                    border.color: button.activeWindow ? root.cAccent : (button.hot ? root.cLine : pal.line)

                    RowLayout {
                        anchors.fill: parent
                        anchors.leftMargin: 8
                        anchors.rightMargin: 8
                        spacing: 6
                        Kirigami.Icon {
                            implicitWidth: 16
                            implicitHeight: 16
                            source: model.decoration || "application-x-executable"
                            opacity: button.minimized && !button.activeWindow ? 0.55 : 1
                        }
                        Controls.Label {
                            id: label
                            Layout.fillWidth: true
                            text: model.display
                            color: button.activeWindow ? root.cText : root.cDim
                            font.pixelSize: 11
                            font.bold: button.activeWindow
                            elide: Text.ElideRight
                        }
                        Controls.Label {
                            visible: button.hot
                            text: "\u2715"
                            color: root.cDim
                            font.pixelSize: 9
                            MouseArea {
                                anchors.fill: parent
                                anchors.margins: -5
                                onClicked: tasks.requestClose(tasks.index(index, 0))
                            }
                        }
                    }

                    Rectangle {
                        // focus underline, the only decoration an active window gets
                        anchors.horizontalCenter: parent.horizontalCenter
                        anchors.bottom: parent.bottom
                        anchors.bottomMargin: 2
                        width: button.activeWindow ? parent.width - 20 : 0
                        height: 2
                        radius: 1
                        color: root.cAccent
                        visible: width > 0
                    }

                    MouseArea {
                        id: hover
                        anchors.fill: parent
                        hoverEnabled: true
                        acceptedButtons: Qt.LeftButton | Qt.MiddleButton
                        // TasksModel takes QModelIndex, not a row number: passing the
                        // row silently did nothing, which is why clicking a window button
                        // never minimised or closed anything.
                        onClicked: (mouse) => {
                            if (mouse.button === Qt.MiddleButton) {
                                tasks.requestClose(tasks.index(index, 0))
                            } else if (button.activeWindow && !button.minimized) {
                                tasks.requestToggleMinimized(tasks.index(index, 0))
                            } else {
                                tasks.requestActivate(tasks.index(index, 0))
                            }
                        }
                    }
                }
            }

            Controls.Label {
                visible: list.count === 0
                Layout.fillWidth: true
                text: "no windows open"
                color: pal.faint
                font.pixelSize: 10
                horizontalAlignment: Text.AlignHCenter
            }
        }
    }
}
