// One line of a maintenance card: what it does, what it will touch, and the button that does it.
// The button is disabled while another task runs (the toolbox runs one task at a time).
import QtQuick
import QtQuick.Layouts
import org.samurai.backend

RowLayout {
    id: row

    property string title
    property string text
    property string buttonText: "Run…"
    property string kind: "secondary"
    signal clicked()

    Layout.fillWidth: true
    spacing: Washi.s4

    ColumnLayout {
        Layout.fillWidth: true
        spacing: 0
        Plain {
            text: row.title
            font.weight: Font.DemiBold
        }
        Plain {
            text: row.text
            visible: text !== ""
            opacity: 0.7
        }
    }
    WButton {
        text: row.buttonText
        kind: row.kind
        enabled: row.enabled && !Backend.busy
        Layout.alignment: Qt.AlignTop
        onClicked: row.clicked()
    }
}
