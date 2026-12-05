/* Shortcuts pane: pinned applications, launched the way Plasma launches them. */
import QtQuick
import QtQuick.Controls
import QtQuick.Controls as Controls
import QtQuick.Layouts
import org.kde.kirigami as Kirigami
import org.kde.plasma.plasma5support as P5Support

ColumnLayout {
    id: root
    spacing: Kirigami.Units.smallSpacing

    property var apps: [
        { name: "Konsole",  desktop: "org.kde.konsole.desktop",   icon: "konsole" },
        { name: "Dolphin",  desktop: "org.kde.dolphin.desktop",   icon: "system-file-manager" },
        { name: "Kate",     desktop: "org.kde.kate.desktop",      icon: "kate" },
        { name: "Firefox",  desktop: "firefox.desktop",           icon: "firefox" },
        { name: "Toolbox",  desktop: "samurai-toolbox.desktop",   icon: "applications-system" },
        { name: "Settings", desktop: "systemsettings.desktop",    icon: "preferences-system" }
    ]

    P5Support.DataSource {
        id: launcher
        engine: "executable"
        onNewData: (source, data) => { }
    }

    readonly property string actionsPath: Qt.resolvedUrl("../code/actions.sh").toString().replace(/^file:\/\//, "")

    function launch(desktopFile) {
        launcher.connectSource("sh -c " + JSON.stringify(
            "setsid sh " + root.actionsPath + " launch /usr/share/applications/" + desktopFile +
            " </dev/null >/dev/null 2>&1 &"))
    }

    GridLayout {
        Layout.fillWidth: true
        columns: 3
        columnSpacing: 10
        rowSpacing: 10
        Repeater {
            model: root.apps
            delegate: Rectangle {
                id: tile
                required property var modelData
                Layout.fillWidth: true
                Layout.preferredHeight: 68
                Layout.maximumHeight: 68
                radius: 12
                color: tileMouse.containsMouse ? "#1d2130" : "#12151d"
                border.width: 1
                border.color: tileMouse.containsMouse ? "#39405a" : "#1d2130"

                ColumnLayout {
                    anchors.centerIn: parent
                    spacing: 4
                    Kirigami.Icon {
                        Layout.alignment: Qt.AlignHCenter
                        implicitWidth: 26
                        implicitHeight: 26
                        source: tile.modelData.icon || "application-x-executable"
                    }
                    Controls.Label {
                        Layout.alignment: Qt.AlignHCenter
                        text: tile.modelData.name
                        color: "#c6ccdd"
                        font.pixelSize: 9
                        elide: Text.ElideRight
                        Layout.maximumWidth: 78
                    }
                }
                MouseArea {
                    id: tileMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    onClicked: root.launch(tile.modelData.desktop)
                }
            }
        }
    }

    Item { Layout.fillHeight: true }
}
