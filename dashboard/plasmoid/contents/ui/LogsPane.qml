/* Logs pane: recent journal warnings, and a toggle for the whole journal. */
import QtQuick
import QtQuick.Controls
import QtQuick.Controls as Controls
import QtQuick.Layouts
import org.kde.kirigami as Kirigami
import org.kde.plasma.plasma5support as P5Support

ColumnLayout {
    id: root
    spacing: Kirigami.Units.smallSpacing

    property bool showAll: false
    property int windowMinutes: 10
    property string text: "reading the journal…"

    P5Support.DataSource {
        id: journal
        engine: "executable"
        interval: 10000
        connectedSources: ["sh -c " + JSON.stringify(
            (root.showAll
                ? "journalctl -n 120 --no-pager -o short-iso"
                : "journalctl -p warning -n 60 --no-pager -o short-iso")
            + " --since \"-" + root.windowMinutes + " min\" 2>/dev/null")]
        onNewData: (source, data) => {
            // Plasmoid deprecation chatter and the lock screen's own debug lines are noise
            // on a desktop pane: they repeat every few seconds and hide real warnings.
            const noise = /Qt\.btoa\(|PlasmaQuick::Dialog|QML Connections: Detected function|PamAuthenticators|kscreenlocker|kde-fingerprint|ksplash|KSplash|QProcess: Destroyed|kdeconnect|wl-clipboard|org\.kde\.Klipper|variable-width font|Both point size and pixel size/
            const lines = (data["stdout"] || "").split("\n").filter((line) => line.trim() !== "" && !noise.test(line))
            root.text = lines.length === 0 ? (root.showAll ? "the journal is empty" : "no warnings") : lines.join("\n")
        }
    }

    RowLayout {
        Layout.fillWidth: true
        spacing: Kirigami.Units.smallSpacing
        Controls.Label {
            text: root.showAll ? "Everything" : "Warnings and up"
            color: "#98a0b8"
            font.pixelSize: 10
        }
        Item { Layout.fillWidth: true }
        Controls.Button {
            text: root.showAll ? "Warnings" : "All"
            font.pixelSize: 10
            implicitHeight: 24
            onClicked: root.showAll = !root.showAll
        }
    }

    Controls.ScrollView {
        Layout.fillWidth: true
        Layout.fillHeight: true
        clip: true
        Controls.TextArea {
            text: root.text
            readOnly: true
            wrapMode: TextArea.Wrap
            color: "#cfd3e0"
            font.family: "monospace"
            font.pixelSize: 10
            background: Rectangle { color: "#0e1016"; radius: 6 }
        }
    }
}
