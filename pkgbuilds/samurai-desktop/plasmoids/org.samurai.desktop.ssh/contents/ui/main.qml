/*
SPDX-FileCopyrightText: 2026 Samurai OS contributors
SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
*/
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import org.kde.kirigami as Kirigami
import org.kde.plasma.plasmoid
import org.kde.plasma.components 3.0 as PlasmaComponents
import org.kde.plasma.extras as PlasmaExtras
import org.kde.plasma.plasma5support as P5Support
import org.samurai.desktop.terminal 1.0

// SSH manager tile: a grid of host tiles read from the user's ~/.ssh/config
// (alias, hostname, user, port only — no passwords or private keys are ever
// stored or shown). Clicking a host opens a terminal tab connected to it;
// switching hosts is switching tabs. Without konsolepart a Konsole window
// opens instead — never a fake terminal.
PlasmoidItem {
    id: root

    // a dashboard tile has to ask for room: without an implicit size the
    // containment floats it at applet-icon size (2026-12-04)
    implicitWidth: 640
    implicitHeight: 480
    preferredRepresentation: fullRepresentation

    fullRepresentation: ColumnLayout {
        anchors.fill: parent
    id: root
    spacing: Kirigami.Units.smallSpacing

    readonly property var hostList: {
        try {
            return JSON.parse(Plasmoid.configuration.hosts)
        } catch (e) {
            console.warn("ssh tile: bad hosts config", e)
            return []
        }
    }

    ListModel {
        id: tabs
    }

    P5Support.DataSource {
        id: runner
        engine: "executable"
        onNewData: (source, data) => disconnectSource(source)
    }

    // partAvailable is an instance property: read it from a hidden probe
    SamuraiTerminal {
        id: terminalProbe
        visible: false
    }

    function openHost(host) {
        // the agent holds the key; `ssh` handles everything itself
        if (terminalProbe.partAvailable) {
            tabs.append({label: host.alias, command: "ssh " + host.alias})
        } else {
            runner.connectSource("konsole -e ssh " + host.alias)
        }
    }

    Component.onCompleted: {
        if (root.hostList.length === 0) {
            empty.visible = true
        }
    }

    // host grid (hidden once a session tab is open, brought back by "hosts")
    PlasmaExtras.PlaceholderMessage {
        id: empty
        Layout.fillWidth: true
        visible: false
        text: qsTr("No hosts found in ~/.ssh/config")
    }

    RowLayout {
        Layout.fillWidth: true
        visible: tabs.count > 0
        spacing: Kirigami.Units.smallSpacing

        TabBar {
            id: tabBar
            Layout.fillWidth: true
            Repeater {
                model: tabs
                delegate: TabButton {
                    required property var model
                    required property int index
                    text: model.label
                }
            }
        }
        PlasmaComponents.ToolButton {
            icon.name: "view-grid-symbolic"
            onClicked: tabs.clear()
        }
    }

    StackLayout {
        Layout.fillWidth: true
        Layout.fillHeight: true
        currentIndex: tabBar.currentIndex
        visible: tabs.count > 0

        Repeater {
            model: tabs
            delegate: Item {
                required property int index

                SamuraiTerminal {
                    anchors.fill: parent
                    command: tabs.get(index).command
                    onExited: tabs.remove(index)
                    Component.onCompleted: start()
                }
            }
        }
    }

    // the grid lives below the tabs; scrollable, fills the rest
    Flow {
        Layout.fillWidth: true
        Layout.fillHeight: true
        spacing: Kirigami.Units.smallSpacing

        Repeater {
            model: root.hostList
            delegate: PlasmaComponents.Button {
                required property var modelData
                icon.name: "network-server"
                text: modelData.alias
                onClicked: root.openHost(modelData)
            }
        }
    }
}
}