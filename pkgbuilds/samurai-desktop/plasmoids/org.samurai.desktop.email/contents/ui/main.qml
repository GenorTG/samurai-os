/*
SPDX-FileCopyrightText: 2026 Samurai OS contributors
SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
*/
import QtQuick
import org.kde.plasma.plasmoid
import QtQuick.Layouts
import org.kde.kirigami as Kirigami
import org.kde.plasma.components 3.0 as PlasmaComponents
import org.kde.plasma.plasma5support as P5Support

// Email tile: opens the real Thunderbird at the inbox. There is no real
// inbox embedding for Thunderbird — this tile does not fake one.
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

    P5Support.DataSource {
        id: runner
        engine: "executable"
        onNewData: (source, data) => disconnectSource(source)
    }

    Kirigami.Icon {
        Layout.alignment: Qt.AlignHCenter
        source: "thunderbird"
        fallback: "mail-message"
        isMask: false
    }

    PlasmaComponents.Label {
        Layout.alignment: Qt.AlignHCenter
        text: qsTr("Open Thunderbird")
    }

    PlasmaComponents.Button {
        Layout.alignment: Qt.AlignHCenter
        icon.name: "mail-message"
        text: qsTr("Inbox")
        onClicked: runner.connectSource("kstart thunderbird -mail")
    }
}
}