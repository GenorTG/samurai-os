/*
SPDX-FileCopyrightText: 2026 Samurai OS contributors
SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

The terminal pane: a tab per session, one live Terminal per tab.

Sessions come from the desktop, so the SSH manager can open a host here and the local
fish console lives in the same strip. Closing a tab kills its tmux session; switching
tabs only toggles which Terminal is active, so background sessions keep running.
*/
import QtQuick
import QtQuick.Controls
import QtQuick.Controls as Controls
import QtQuick.Layouts
import org.kde.kirigami as Kirigami
import org.kde.plasma.plasma5support as P5Support

ColumnLayout {
    id: root
    spacing: Kirigami.Units.smallSpacing

    DesktopPalette { id: pal }

    property var sessions: []          // [{id, label, command, kind}]
    property string activeId: ""
    property int fontPx: 12
    property var profiles: []

    readonly property string sandboxSh: Qt.resolvedUrl("../code/sandbox.sh").toString().replace(/^file:\/\//, "")

    P5Support.DataSource {
        id: profilesIo
        engine: "executable"
        onNewData: (source, data) => {
            disconnectSource(source)  // one-shot: a source left connected never runs the same command again
            const lines = (data["stdout"] || "").split("\n")
            const found = []
            for (let i = 0; i < lines.length; i++) {
                const f = lines[i].split("|")
                if (f.length < 5 || f[0] === "") continue
                found.push({ id: f[0], label: f[1], network: f[2] === "yes" })
            }
            root.profiles = found
        }
    }

    Component.onCompleted: profilesIo.connectSource("sh " + JSON.stringify(root.sandboxSh) + " list")

    function select(id) {
        root.activeId = id
    }

    // ---------------------------------------------------------------- tab strip
    RowLayout {
        Layout.fillWidth: true
        spacing: 4
        visible: root.sessions.length > 0

        ListView {
            id: tabs
            Layout.fillWidth: true
            Layout.preferredHeight: 28
            orientation: ListView.Horizontal
            spacing: 4
            clip: true
            model: root.sessions

            delegate: Rectangle {
                id: tab
                required property var modelData
                readonly property bool current: modelData.id === root.activeId

                width: tabRow.implicitWidth + 22
                height: 26
                radius: 7
                color: tab.current ? pal.surfaceHi
                     : tabMouse.containsMouse ? pal.surface : "transparent"
                border.width: 1
                border.color: tab.current ? pal.lineHot : "transparent"

                RowLayout {
                    id: tabRow
                    anchors.centerIn: parent
                    spacing: 6
                    Rectangle {
                        width: 6
                        height: 6
                        radius: 3
                        color: tab.modelData.kind === "ssh" ? pal.accent
                             : tab.modelData.kind === "media" ? pal.neutral : pal.positive
                    }
                    Controls.Label {
                        text: tab.modelData.label
                        color: tab.current ? pal.text : pal.dim
                        font.pixelSize: 11
                        font.bold: tab.current
                    }
                    Controls.Label {
                        visible: tab.current && root.sessions.length > 1
                        text: "\u2715"
                        color: tabMouse.containsMouse ? pal.text : pal.faint
                        font.pixelSize: 10
                        MouseArea {
                            anchors.fill: parent
                            anchors.margins: -4
                            onClicked: root.closeRequested(tab.modelData.id)
                        }
                    }
                }

                // under the close mark: declared last it sat on top and swallowed every
                // click on ✕ (QA 2026-12-06, tabs could not be closed)
                MouseArea {
                    id: tabMouse
                    z: -1
                    anchors.fill: parent
                    hoverEnabled: true
                    onClicked: root.select(tab.modelData.id)
                }
            }
        }

        Controls.ToolButton {
            Layout.preferredWidth: 26
            Layout.preferredHeight: 26
            text: "+"
            font.pixelSize: 14
            ToolTip.visible: hovered
            ToolTip.text: "New console: local, or in a sandbox"
            onClicked: newMenu.popup()
        }

        Controls.Menu {
            id: newMenu
            Controls.MenuItem {
                text: "Local console"
                icon.name: "utilities-terminal"
                onTriggered: root.newLocalRequested()
            }
            Controls.MenuSeparator { visible: root.profiles.length > 0 }
            Repeater {
                model: root.profiles
                delegate: Controls.MenuItem {
                    required property var modelData
                    text: "Sandbox: " + modelData.label
                    icon.name: modelData.network ? "security-high" : "security-medium"
                    onTriggered: root.openRequested("Agent sandbox",
                                                    JSON.stringify(root.sandboxSh) + " open " + modelData.id + " fish")
                }
            }
        }
    }

    signal closeRequested(string id)
    signal newLocalRequested()
    signal openRequested(string label, string command)

    // ------------------------------------------------------------------- bodies
    Item {
        Layout.fillWidth: true
        Layout.fillHeight: true

        Repeater {
            model: root.sessions
            delegate: Terminal {
                id: term
                required property var modelData
                readonly property bool current: modelData.id === root.activeId
                anchors.fill: parent
                visible: term.current
                active: term.current
                session: modelData.id
                command: modelData.command
                fontPx: root.fontPx
            }
        }

        Controls.Label {
            anchors.centerIn: parent
            visible: root.sessions.length === 0
            text: "No terminal session — press + for a local console"
            color: pal.dim
            font.pixelSize: 11
        }
    }
}
