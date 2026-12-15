// Checkbox: square box, ink tick, focus ring.
import QtQuick
import QtQuick.Controls as QQC2

QQC2.CheckBox {
    id: control

    hoverEnabled: true
    spacing: Washi.s2
    implicitHeight: Math.max(Washi.minTarget - Washi.s1, label.implicitHeight)
    padding: 0

    indicator: Rectangle {
        x: 0
        y: (control.height - height) / 2
        implicitWidth: 18
        implicitHeight: 18
        radius: Washi.radius
        color: control.checked && control.enabled ? Washi.ink : Washi.field
        border.width: control.visualFocus ? Washi.focusWidth : Washi.hairline
        border.color: control.visualFocus ? Washi.ai : control.hovered ? Washi.ink : Washi.lineStrong
        opacity: control.enabled ? 1 : 0.5
        Canvas {   // the tick
            visible: control.checkState === Qt.Checked
            anchors.fill: parent
            property color tone: Washi.bg
            onToneChanged: requestPaint()
            onVisibleChanged: requestPaint()
            onPaint: {
                const c = getContext("2d")
                c.reset()
                c.strokeStyle = tone
                c.lineWidth = 2
                c.beginPath()
                c.moveTo(width * 0.24, height * 0.52)
                c.lineTo(width * 0.43, height * 0.72)
                c.lineTo(width * 0.78, height * 0.30)
                c.stroke()
            }
        }
        Rectangle {   // partly checked
            visible: control.checkState === Qt.PartiallyChecked
            anchors.centerIn: parent
            width: 10
            height: 2
            color: Washi.ink
        }
    }
    contentItem: Text {
        id: label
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
