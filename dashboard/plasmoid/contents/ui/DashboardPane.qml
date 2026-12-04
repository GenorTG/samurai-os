/*
SPDX-FileCopyrightText: 2026 Samurai OS contributors
SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

One pane on the Samurai desktop: a titled card that hosts a pane type.

Arrange controls (move, close) only appear while the desktop is in edit mode, so the
normal desktop is content, not chrome. Enlarging is always available on hover.
*/
import QtQuick
import QtQuick.Controls
import QtQuick.Controls as Controls
import QtQuick.Layouts
import org.kde.kirigami as Kirigami

Rectangle {
    id: root

    property string paneType: ""
    property string title: ""
    property bool expanded: false
    property bool editMode: false
    property var settings: ({})

    // sessions are owned by the desktop and shared with every terminal pane
    property var sessions: []
    property string activeSessionId: ""

    signal sessionOpened(string label, string command, string kind)
    signal sessionClosed(string id)
    signal newLocalSessionRequested()

    signal settingsRequested()
    signal expandRequested()
    signal closeRequested()
    signal moveRequested(int direction)

    readonly property bool active: hoverArea.containsMouse || root.editMode

    radius: 10
    color: "#161821"
    border.width: 1
    border.color: root.expanded ? "#d9453c" : (root.active ? "#3d4560" : "#2f3446")

    Behavior on border.color { ColorAnimation { duration: 120 } }

    HoverHandler { id: hoverArea }

    ColumnLayout {
        anchors.fill: parent
        anchors.margins: Kirigami.Units.smallSpacing + 2
        spacing: Kirigami.Units.smallSpacing

        // ------------------------------------------------------------- header
        RowLayout {
            Layout.fillWidth: true
            spacing: 2
            Layout.preferredHeight: 24

            Rectangle {
                width: 3
                height: 15
                radius: 2
                color: root.expanded ? "#d9453c" : (root.active ? "#f0b429" : "#2f3446")
            }
            Controls.Label {
                text: root.title
                color: "#e9eaf0"
                font.bold: true
                font.pixelSize: 12
                font.letterSpacing: 0.4
                elide: Text.ElideRight
                Layout.fillWidth: true
                Layout.leftMargin: Kirigami.Units.smallSpacing
            }

            Controls.ToolButton {
                visible: root.editMode && !root.expanded
                implicitWidth: 24
                implicitHeight: 24
                text: "\u2190"
                font.pixelSize: 12
                ToolTip.visible: hovered
                ToolTip.text: "Move left"
                onClicked: root.moveRequested(-1)
            }
            Controls.ToolButton {
                visible: root.editMode && !root.expanded
                implicitWidth: 24
                implicitHeight: 24
                text: "\u2192"
                font.pixelSize: 12
                ToolTip.visible: hovered
                ToolTip.text: "Move right"
                onClicked: root.moveRequested(1)
            }
            Controls.ToolButton {
                visible: root.active || root.editMode
                implicitWidth: 24
                implicitHeight: 24
                icon.name: "configure"
                icon.width: 12
                icon.height: 12
                display: Controls.AbstractButton.IconOnly
                ToolTip.visible: hovered
                ToolTip.text: "This widget's settings"
                onClicked: root.settingsRequested()
            }
            Controls.ToolButton {
                visible: root.active || root.expanded
                implicitWidth: 24
                implicitHeight: 24
                text: root.expanded ? "\u2921" : "\u2922"
                font.pixelSize: 12
                ToolTip.visible: hovered
                ToolTip.text: root.expanded ? "Back to the grid" : "Enlarge"
                onClicked: root.expandRequested()
            }
            Controls.ToolButton {
                visible: root.editMode || root.active
                implicitWidth: 24
                implicitHeight: 24
                text: "\u2715"
                font.pixelSize: 12
                ToolTip.visible: hovered
                ToolTip.text: "Remove this pane"
                onClicked: root.closeRequested()
            }
        }

        // --------------------------------------------------------------- body
        Loader {
            id: body
            Layout.fillWidth: true
            Layout.fillHeight: true
            sourceComponent: {
                switch (root.paneType) {
                case "console":   return consolePane
                case "monitor":   return monitorPane
                case "logs":      return logsPane
                case "ssh":       return sshPane
                case "shortcuts": return shortcutsPane
                case "media":     return mediaPane
                case "clock":     return clockPane
                default:          return null
                }
            }
        }
    }

    Component {
        id: consolePane
        TerminalPane {
            sessions: root.sessions
            activeId: root.activeSessionId
            fontPx: root.settings.fontPx !== undefined ? root.settings.fontPx : 12
            onCloseRequested: (id) => root.sessionClosed(id)
            onNewLocalRequested: root.newLocalSessionRequested()
        }
    }
    Component { id: monitorPane;   MonitorPane { interval: root.settings.interval !== undefined ? root.settings.interval : 2000 } }
    Component { id: logsPane;      LogsPane {
        showAll: root.settings.showAll === true
        windowMinutes: root.settings.windowMinutes !== undefined ? root.settings.windowMinutes : 10
    } }
    Component {
        id: sshPane
        SshPane {
            onConnectRequested: (command, label) => root.sessionOpened(label, command, "ssh")
        }
    }
    Component { id: shortcutsPane; ShortcutsPane { } }
    Component { id: mediaPane;     MediaPane { } }
    Component { id: clockPane;     ClockPane { clock24: root.settings.clock24 !== false } }
}
