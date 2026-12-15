import QtQuick

Rectangle {
    id: badge

    property string text
    // positive | warning | negative | info | neutral
    property string kind: "neutral"
    readonly property color tone: kind === "positive" ? Washi.good
        : kind === "warning" ? Washi.warn
        : kind === "negative" ? Washi.danger
        : kind === "info" ? Washi.ai
        : Washi.muted

    implicitWidth: label.implicitWidth + Washi.s3 * 2
    implicitHeight: label.implicitHeight + Washi.s1 * 2
    radius: Washi.radius
    color: Qt.alpha(tone, 0.14)
    border.width: Washi.hairline
    border.color: Qt.alpha(tone, 0.7)

    WLabel {
        id: label
        anchors.centerIn: parent
        text: badge.text
        textFormat: Text.PlainText
        color: badge.tone
        font.pixelSize: Washi.textCaption
        font.weight: Font.DemiBold
        font.letterSpacing: 0.6
    }
}
