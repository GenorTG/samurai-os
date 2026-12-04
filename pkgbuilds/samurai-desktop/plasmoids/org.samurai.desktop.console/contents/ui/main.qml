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
import org.kde.plasma.plasma5support as P5Support
import org.samurai.desktop.terminal 1.0

// Local console tile: a real embedded terminal (Konsole's KPart) with tabs.
// Without konsolepart it opens a Konsole window instead — it never fakes
// a terminal.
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

    readonly property string defaultShell: Plasmoid.configuration.shell

    ListModel {
        id: tabs
    }

    P5Support.DataSource {
        id: runner
        engine: "executable"
        onNewData: (source, data) => disconnectSource(source)
    }

    function launch(command) {
        runner.connectSource(command)
    }

    // partAvailable is an instance property: probe it on a hidden item,
    // never as a static call (TypeError in the offscreen render, 2026-12-04)
    SamuraiTerminal {
        id: terminalProbe
        visible: false
    }

    Component.onCompleted: {
        tabs.append({label: qsTr("local")})
        if (!terminalProbe.partAvailable) {
            note.visible = true
        }
    }

    RowLayout {
        Layout.fillWidth: true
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
            icon.name: "list-add"
            onClicked: tabs.append({label: qsTr("local") + " " + (tabs.count + 1)})
        }
    }

    StackLayout {
        id: stack
        Layout.fillWidth: true
        Layout.fillHeight: true
        currentIndex: tabBar.currentIndex

        Repeater {
            model: tabs
            delegate: Item {
                required property int index

                SamuraiTerminal {
                    anchors.fill: parent
                    command: index === 0 ? root.defaultShell : ""
                    onExited: {
                        if (tabs.count > 1) {
                            tabs.remove(index)
                        }
                    }
                    Component.onCompleted: start()
                }
            }
        }
    }

    PlasmaComponents.Label {
        id: note
        visible: false
        Layout.fillWidth: true
        wrapMode: Text.WordWrap
        text: qsTr("Konsole's terminal part is not installed — this tile opens real Konsole windows instead.")
    }

    PlasmaComponents.Button {
        visible: note.visible
        icon.name: "utilities-terminal"
        text: qsTr("Open Konsole")
        onClicked: root.launch("konsole")
    }
}
}