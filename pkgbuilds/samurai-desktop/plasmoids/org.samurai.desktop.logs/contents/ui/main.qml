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

// Logs tile: journalctl -f and the pacman history, each opened as a real
// Konsole session (no fake scrolling text).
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

    PlasmaComponents.Button {
        Layout.fillWidth: true
        icon.name: "document-open-recent"
        text: qsTr("journal (live)")
        onClicked: runner.connectSource("konsole -e journalctl -f")
    }

    PlasmaComponents.Button {
        Layout.fillWidth: true
        icon.name: "package-installed-updated"
        text: qsTr("pacman history")
        onClicked: runner.connectSource("konsole -e less /var/log/pacman.log")
    }
}
}