// A message with a status glyph and a coloured edge. kind: "info" | "warning" | "danger" | "ok".
// Colour is never the only signal: each kind also has its own glyph and a title where it matters.
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

Rectangle {
    id: notice
    property string kind: "info"
    property string title: ""
    property string text: ""
    default property alias extra: textColumn.data   // anything put inside goes under the text
    readonly property color accent: Theme.kindColor(kind)

    Layout.fillWidth: true
    implicitHeight: body.implicitHeight + 2 * Theme.s3
    radius: Theme.radius
    color: Theme.alpha(accent, kind === "info" ? 0.09 : 0.12)
    border.color: Theme.alpha(accent, kind === "danger" ? 0.9 : 0.35)
    border.width: 1

    // assigned explicitly: a plain child here would go to the default property
    data: [RowLayout {
        id: body
        anchors.fill: parent
        anchors.margins: Theme.s3
        spacing: Theme.s3
        Rectangle {
            Layout.alignment: Qt.AlignVCenter
            Layout.preferredWidth: 22
            Layout.preferredHeight: 22
            radius: 11
            color: notice.accent
            Label {
                anchors.centerIn: parent
                text: notice.kind === "ok" ? "✓" : notice.kind === "info" ? "i" : "!"
                font.bold: true
                font.pointSize: Theme.fsCaption
                color: "#1b1e20"
            }
        }
        ColumnLayout {
            id: textColumn
            Layout.fillWidth: true
            spacing: 2
            PlainLabel {
                Layout.fillWidth: true
                visible: notice.title !== ""
                text: notice.title
                font.bold: true
            }
            PlainLabel {
                Layout.fillWidth: true
                visible: notice.text !== ""
                text: notice.text
                color: notice.title !== "" ? Theme.muted : Theme.text
            }
        }
    }]
}
