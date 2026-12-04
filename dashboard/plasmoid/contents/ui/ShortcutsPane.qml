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
        { name: "Konsole",  desktop: "org.kde.konsole.desktop",   icon: "utilities-terminal" },
        { name: "Dolphin",  desktop: "org.kde.dolphin.desktop",   icon: "system-file-manager" },
        { name: "Kate",     desktop: "org.kde.kate.desktop",      icon: "accessories-text-editor" },
        { name: "Firefox",  desktop: "firefox.desktop",           icon: "firefox" },
        { name: "Toolbox",  desktop: "samurai-toolbox.desktop",   icon: "applications-system" },
        { name: "Settings", desktop: "systemsettings.desktop",    icon: "preferences-system" }
    ]

    P5Support.DataSource {
        id: launcher
        engine: "executable"
        onNewData: (source, data) => { }
    }

    function launch(desktopFile) {
        launcher.connectSource("sh -c " + JSON.stringify(
            "setsid kioclient6 exec /usr/share/applications/" + desktopFile + " >/dev/null 2>&1 &"))
    }

    GridLayout {
        Layout.fillWidth: true
        Layout.fillHeight: true
        columns: 3
        columnSpacing: Kirigami.Units.smallSpacing
        rowSpacing: Kirigami.Units.smallSpacing
        Repeater {
            model: root.apps
            delegate: Controls.ItemDelegate {
                id: tile
                required property var modelData
                Layout.fillWidth: true
                Layout.preferredHeight: 46
                text: tile.modelData.name
                icon.name: tile.modelData.icon
                icon.width: 22
                icon.height: 22
                font.pixelSize: 11
                onClicked: root.launch(tile.modelData.desktop)
                background: Rectangle {
                    radius: 8
                    color: tile.hovered ? "#1d2030" : "#12141b"
                    border.width: 1
                    border.color: tile.hovered ? "#333850" : "#20242f"
                }
            }
        }
    }
}
