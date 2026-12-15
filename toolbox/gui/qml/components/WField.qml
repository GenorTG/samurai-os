// Text field: field fill, hairline border, 2px ai-coloured focus ring.
import QtQuick
import QtQuick.Controls as QQC2

QQC2.TextField {
    id: control

    color: enabled ? Washi.ink : Washi.faint
    placeholderTextColor: Washi.faint
    selectionColor: Washi.indigo
    selectedTextColor: Washi.indigoInk
    font.family: Washi.sansFamily
    font.pixelSize: Washi.textBody
    leftPadding: Washi.s3
    rightPadding: Washi.s3
    implicitHeight: Washi.minTarget + Washi.s1
    hoverEnabled: true

    background: Rectangle {
        radius: Washi.radius
        color: Washi.field
        border.width: control.activeFocus ? Washi.focusWidth : Washi.hairline
        border.color: control.activeFocus ? Washi.ai : control.hovered ? Washi.ink : Washi.lineStrong
        opacity: control.enabled ? 1 : 0.6
    }
}
