// A bordered panel (no shadow); `ruled` adds the 2px ink rule on top like a card.
import QtQuick
import QtQuick.Controls as QQC2

QQC2.Frame {
    id: frame

    property bool ruled: false
    property color fill: Washi.surface

    padding: Washi.s3
    background: Rectangle {
        radius: Washi.radius
        color: frame.fill
        border.width: Washi.hairline
        border.color: Washi.line
        Rectangle {
            visible: frame.ruled
            x: 0
            y: 0
            width: parent.width
            height: Washi.ruleWidth
            color: Washi.rule
        }
    }
}
