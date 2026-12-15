// A message in the page: says what happened (and, for errors, what to do) in words. kind:
// "info" | "warning" | "error". Colour is never the only signal: the kind is written first.
import QtQuick
import QtQuick.Layouts

Rectangle {
    id: notice

    property string text
    property string kind: "info"
    readonly property color tone: kind === "error" ? Washi.danger : kind === "warning" ? Washi.warn : Washi.ai
    readonly property string word: kind === "error" ? "Error" : kind === "warning" ? "Note" : "Info"

    Layout.fillWidth: true
    implicitHeight: row.implicitHeight + Washi.s3 * 2
    radius: Washi.radius
    color: Qt.alpha(tone, 0.10)
    border.width: Washi.hairline
    border.color: Qt.alpha(tone, 0.6)

    Rectangle {
        width: 3
        height: parent.height
        color: notice.tone
    }
    RowLayout {
        id: row
        anchors.fill: parent
        anchors.margins: Washi.s3
        anchors.leftMargin: Washi.s4
        spacing: Washi.s2
        WLabel {
            text: notice.word.toUpperCase()
            color: notice.tone
            font.pixelSize: Washi.textCaption
            font.weight: Font.Bold
            font.letterSpacing: Washi.labelSpacing
            Layout.alignment: Qt.AlignTop
        }
        WLabel {
            text: notice.text
            textFormat: Text.StyledText
            wrapMode: Text.Wrap
            Layout.fillWidth: true
        }
    }
}
