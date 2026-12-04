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
    property string text: "reading the journal…"

    P5Support.DataSource {
        id: journal
        engine: "executable"
        interval: 10000
        connectedSources: ["sh -c " + JSON.stringify(root.showAll
            ? "journalctl -n 120 --no-pager -o short-iso 2>/dev/null | tail -120"
            : "journalctl -p warning -n 60 --no-pager -o short-iso 2>/dev/null | tail -60")]
        onNewData: (source, data) => {
            const out = (data["stdout"] || "").trim()
            root.text = out === "" ? (root.showAll ? "the journal is empty" : "no warnings") : out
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
