// A card in the Washi look: surface fill, hairline border, 2px ink rule on top, no shadow.
import QtQuick
import QtQuick.Layouts

Rectangle {
    id: card

    default property alias content: body.data
    property string heading

    Layout.fillWidth: true
    implicitHeight: body.implicitHeight + Washi.s4 * 2 + Washi.ruleWidth
    radius: Washi.radius
    color: Washi.surface
    border.width: Washi.hairline
    border.color: Washi.line

    Rectangle {
        width: parent.width
        height: Washi.ruleWidth
        color: Washi.rule
    }

    ColumnLayout {
        id: body
        anchors.fill: parent
        anchors.margins: Washi.s4
        anchors.topMargin: Washi.s4 + Washi.ruleWidth
        spacing: Washi.s2

        WHeading {
            level: 3
            text: card.heading
            textFormat: Text.PlainText
            visible: card.heading !== ""
            Layout.fillWidth: true
        }
    }
}
