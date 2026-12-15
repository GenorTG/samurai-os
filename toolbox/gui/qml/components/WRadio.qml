// Radio button: square-cornered ring, ink dot, focus ring.
import QtQuick
import QtQuick.Controls as QQC2

QQC2.RadioButton {
    id: control

    hoverEnabled: true
    spacing: Washi.s2
    padding: 0

    indicator: Rectangle {
        y: (control.height - height) / 2
        implicitWidth: 18
        implicitHeight: 18
        radius: width / 2
        color: Washi.field
        border.width: control.visualFocus ? Washi.focusWidth : Washi.hairline
        border.color: control.visualFocus ? Washi.ai : control.hovered ? Washi.ink : Washi.lineStrong
        opacity: control.enabled ? 1 : 0.5
        Rectangle {
            anchors.centerIn: parent
            width: 8
            height: 8
            radius: 4
            color: Washi.ink
            visible: control.checked
        }
    }
    contentItem: Text {
        leftPadding: control.indicator.width + control.spacing
        text: control.text
        textFormat: Text.PlainText
        wrapMode: Text.Wrap
        verticalAlignment: Text.AlignVCenter
        color: control.enabled ? Washi.ink : Washi.faint
        font.family: Washi.sansFamily
        font.pixelSize: Washi.textBody
    }
}
