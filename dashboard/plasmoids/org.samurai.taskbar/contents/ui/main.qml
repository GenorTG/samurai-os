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
import org.kde.plasma.extras as PlasmaExtras
import org.kde.plasma.plasma5support as P5Support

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
    readonly property string actionsPath: Qt.resolvedUrl("../code/actions.sh").toString().replace(/^file:\/\//, "")

    P5Support.DataSource {
        id: runner
        engine: "executable"
        onNewData: (source, data) => disconnectSource(source)
    }
    function actDetached(args) {
        runner.connectSource("sh -c " + JSON.stringify(
            "setsid sh " + root.actionsPath + " " + args + " </dev/null >/dev/null 2>&1 &"))
    }

    // The start menu: what a user reaches for first on any desktop -- apps, files, a
    // terminal, settings, and the way out (sleep, log out, restart, shut down).
    PlasmaExtras.Menu {
        id: startMenu
        placement: PlasmaExtras.Menu.TopPosedLeftAlignedPopup
        PlasmaExtras.MenuItem { text: "Search apps and files…"; icon: "search";          onClicked: root.actDetached("launcher") }
        PlasmaExtras.MenuItem { text: "Files";            icon: "system-file-manager";      onClicked: root.actDetached("files") }
        PlasmaExtras.MenuItem { text: "Terminal";         icon: "utilities-terminal";       onClicked: root.actDetached("konsole") }
        PlasmaExtras.MenuItem { text: "Samurai Toolbox";  icon: "applications-system";      onClicked: root.actDetached("toolbox") }
        PlasmaExtras.MenuItem { text: "System settings";  icon: "preferences-system";       onClicked: root.actDetached("systemsettings") }
        PlasmaExtras.MenuItem { separator: true }
        PlasmaExtras.MenuItem { text: "Lock screen";      icon: "system-lock-screen";       onClicked: root.actDetached("lock") }
        PlasmaExtras.MenuItem { text: "Sleep";            icon: "system-suspend";           onClicked: root.actDetached("suspend") }
        PlasmaExtras.MenuItem { text: "Log out…";         icon: "system-log-out";           onClicked: root.actDetached("logout") }
        PlasmaExtras.MenuItem { text: "Restart…";         icon: "system-reboot";            onClicked: root.actDetached("reboot") }
        PlasmaExtras.MenuItem { text: "Shut down…";       icon: "system-shutdown";          onClicked: root.actDetached("shutdown") }
    }

    TaskManager.TasksModel {
        id: tasks
        filterByVirtualDesktop: false
        filterByScreen: false
        filterByActivity: false
        // one button per window: grouped, two Firefox windows became one button whose
        // click went to the group index and did nothing
        groupMode: TaskManager.TasksModel.GroupDisabled
        sortMode: TaskManager.TasksModel.SortLastActivated
        filterNotMinimized: false
    }

    fullRepresentation: Item {
        id: bar

        RowLayout {
            anchors.fill: parent
            anchors.leftMargin: Kirigami.Units.smallSpacing
            anchors.rightMargin: Kirigami.Units.smallSpacing
            spacing: Kirigami.Units.smallSpacing

            // ---- start: the Samurai mark opens the start menu
            Rectangle {
                id: startButton
                Layout.preferredWidth: 40
                Layout.preferredHeight: 34
                Layout.alignment: Qt.AlignVCenter
                radius: 8
                color: startMouse.containsMouse ? root.cSurfaceHi : pal.surface
                border.width: 1
                border.color: startMouse.containsMouse ? root.cAccent : pal.line

                // the Samurai mark: a hexagon with an S; on hover the S fills from the middle
                // outwards with the accent orange, like water filling a river bed
                Canvas {
                    id: mark
                    anchors.centerIn: parent
                    width: 30
                    height: 30
                    property real fill: startMouse.containsMouse ? 1 : 0
                    Behavior on fill { NumberAnimation { duration: 600; easing.type: Easing.OutCubic } }
                    onFillChanged: requestPaint()
                    function sPath(c) {
                        const r = 5.4
                        c.beginPath()
                        c.arc(15, 15 - r, r, -35 * Math.PI / 180, -270 * Math.PI / 180, true)
                        c.arc(15, 15 + r, r, -90 * Math.PI / 180, 145 * Math.PI / 180, false)
                    }
                    onPaint: {
                        const c = getContext("2d")
                        c.reset()
                        c.lineCap = "round"
                        c.lineJoin = "round"
                        c.beginPath()
                        for (let k = 0; k < 6; k++) {
                            const a = (60 * k - 90) * Math.PI / 180
                            const x = 15 + 13 * Math.cos(a), y = 15 + 13 * Math.sin(a)
                            if (k === 0) c.moveTo(x, y); else c.lineTo(x, y)
                        }
                        c.closePath()
                        c.strokeStyle = root.cAccent
                        c.lineWidth = 1.8
                        c.stroke()
                        c.lineWidth = 3
                        c.strokeStyle = pal.text
                        sPath(c)
                        c.stroke()
                        if (fill > 0.001) {
                            const h = fill * 26
                            c.save()
                            c.beginPath()
                            c.rect(0, 15 - h / 2, 30, h)
                            c.clip()
                            c.strokeStyle = root.cAccent
                            sPath(c)
                            c.stroke()
                            c.restore()
                        }
                    }
                    Component.onCompleted: requestPaint()
                }
                MouseArea {
                    id: startMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    Controls.ToolTip.visible: startMouse.containsMouse
                    Controls.ToolTip.text: "Start: apps, settings, power"
                    // It used to say "Show the desktop" and activate the first window.
                    onClicked: { startMenu.visualParent = startButton; startMenu.openRelative() }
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
                    height: 34
                    anchors.verticalCenter: parent ? parent.verticalCenter : undefined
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

            // ---- back to the desktop: same toggle as Meta+D, labelled and with an icon
            Rectangle {
                Layout.preferredWidth: sdRow.implicitWidth + 22
                Layout.preferredHeight: 34
                Layout.alignment: Qt.AlignVCenter
                radius: 8
                color: showDesktopMouse.pressed ? pal.alpha(pal.accent, 0.40)
                     : showDesktopMouse.containsMouse ? pal.alpha(pal.accent, 0.28) : pal.alpha(pal.accent, 0.14)
                border.width: 1
                border.color: root.cAccent
                RowLayout {
                    id: sdRow
                    anchors.centerIn: parent
                    spacing: 7
                    Kirigami.Icon {
                        implicitWidth: 16
                        implicitHeight: 16
                        source: "user-desktop"
                        isMask: true
                        color: root.cText
                    }
                    Controls.Label {
                        text: "Desktop"
                        color: root.cText
                        font.pixelSize: 12
                        font.bold: true
                    }
                }
                MouseArea {
                    id: showDesktopMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    Controls.ToolTip.visible: showDesktopMouse.containsMouse
                    Controls.ToolTip.text: "Back to the desktop (Meta+D)"
                    onClicked: root.actDetached("showdesktop")
                }
            }
        }
    }
}
