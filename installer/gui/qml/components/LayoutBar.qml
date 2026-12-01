// A disk drawn to scale, with one legend line per area. segments come from
// `samurai-disk preview`: {size, size_text, state, path, filesystem, mount, label, type}.
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

ColumnLayout {
    id: bar
    property string title: ""
    property var segments: []
    property bool states: true       // say what happens to each area ("After" only)
    readonly property real total: segments.reduce((sum, s) => sum + s.size, 0)
    readonly property var colours: ({ "kept": "#7f8c8d", "new": "#27ae60", "format": "#da4453",
                                      "shrunk": "#f67400", "grown": "#f67400",
                                      "free": "#3a3f44" })
    readonly property var words: ({ "kept": "kept", "new": "NEW", "format": "FORMATTED",
                                    "shrunk": "SHRUNK", "grown": "GROWN", "free": "free" })

    function line(s) {
        const name = s.path !== "" ? s.path : s.state === "new" ? "new partition" : "free space"
        return [name, s.size_text, s.filesystem, s.label ? "“" + s.label + "”" : "",
                s.mount ? "→ " + s.mount : "",
                s.state === "free" || !states ? "" : words[s.state]]
               .filter(part => part !== "" && part !== undefined).join("  ·  ")
    }

    Layout.fillWidth: true
    spacing: 3
    PlainLabel { text: bar.title; font.bold: true }
    Row {
        id: drawing
        Layout.fillWidth: true
        Layout.preferredHeight: 26
        spacing: 1
        // small partitions stay visible; the rest is shared out by size
        readonly property real shared: Math.max(0, width - bar.segments.length * 15)
        Repeater {
            model: bar.segments
            delegate: Rectangle {
                required property var modelData
                height: 26
                width: 14 + drawing.shared * modelData.size / Math.max(1, bar.total)
                color: bar.colours[modelData.state] ?? "#7f8c8d"
                radius: 3
            }
        }
    }
    Repeater {
        model: bar.segments
        delegate: RowLayout {
            required property var modelData
            Layout.fillWidth: true
            spacing: 8
            Rectangle {
                Layout.preferredWidth: 12
                Layout.preferredHeight: 12
                radius: 2
                color: bar.colours[modelData.state] ?? "#7f8c8d"
            }
            PlainLabel { Layout.fillWidth: true; text: bar.line(modelData) }
        }
    }
}
