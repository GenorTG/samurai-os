/*
SPDX-FileCopyrightText: 2026 Samurai OS contributors
SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
*/
import QtQuick
import QtQuick.Layouts
import org.kde.kirigami as Kirigami
import org.kde.plasma.plasmoid
import org.kde.plasma.components 3.0 as PlasmaComponents
import org.kde.plasma.plasma5support as P5Support

// Pinned shortcuts tile: IDEs and AI CLIs (desktop-file ids from the config)
// plus docker/podman running/stopped counts from `samurai-tile-status`.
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

    readonly property var appIds: {
        try {
            return JSON.parse(Plasmoid.configuration.apps)
        } catch (e) {
            console.warn("launchers tile: bad apps config", e)
            return []
        }
    }

    // "apps" engine: name/icon lookup + launch for each pinned desktop id
    P5Support.DataSource {
        id: appsEngine
        engine: "apps"
    }

    P5Support.DataSource {
        id: statusEngine
        engine: "executable"
        interval: 15000
        onNewData: (source, data) => {
            disconnectSource(source)
            if (source.startsWith("samurai-tile-status")) {
                try {
                    const parsed = JSON.parse(data["exit code"] === 0
                                              ? data.stdout : "{}")
                    containers.text = qsTr("docker %1↑ %2↓ · podman %3↑ %4↓")
                        .arg(parsed.docker_running ?? 0)
                        .arg(parsed.docker_stopped ?? 0)
                        .arg(parsed.podman_running ?? 0)
                        .arg(parsed.podman_stopped ?? 0)
                } catch (e) {
                    containers.text = ""
                }
            }
        }
    }

    Component.onCompleted: {
        for (const id of root.appIds) {
            appsEngine.connectSource("app:" + id)
        }
        statusEngine.connectSource("samurai-tile-status --json")
    }

    GridLayout {
        Layout.fillWidth: true
        columns: 3
        columnSpacing: Kirigami.Units.smallSpacing
        rowSpacing: Kirigami.Units.smallSpacing

        Repeater {
            model: root.appIds
            delegate: PlasmaComponents.Button {
                Layout.fillWidth: true
                text: {
                    const data = appsEngine.data["app:" + modelData]
                    return data && data.name ? data.name : modelData
                }
                icon.name: {
                    const data = appsEngine.data["app:" + modelData]
                    return data && data.icon ? data.icon : "application-x-executable"
                }
                onClicked: {
                    appsEngine.serviceForSource("app:" + modelData).start()
                }
            }
        }
    }

    PlasmaComponents.Label {
        id: containers
        Layout.fillWidth: true
        elide: Text.ElideRight
        // dynamic text stays plain
    }
}
}