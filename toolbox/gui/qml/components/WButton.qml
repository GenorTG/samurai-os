// Button in the Washi look. kind: "primary" (filled vermilion; one per view), "secondary" (outlined,
// default) or "quiet" (text only). States: default, hover, focus-visible, pressed, disabled, loading.
// The label is one line, centred, never wrapped; the button grows to fit it.
import QtQuick
import QtQuick.Controls as QQC2

QQC2.Button {
    id: control

    property string kind: "secondary"
    property bool loading: false
    readonly property bool primary: kind === "primary"
    readonly property color labelColor: !enabled ? Washi.faint
        : primary ? Washi.accentFg : kind === "quiet" ? Washi.ai : Washi.ink

    implicitWidth: Math.max(Washi.minTarget * 2, label.implicitWidth + Washi.s5)
    implicitHeight: Washi.minTarget + Washi.s1
    leftPadding: Washi.s3
    rightPadding: Washi.s3
    hoverEnabled: true
    focusPolicy: Qt.StrongFocus
    icon.name: ""   // the Washi look is text only
    Accessible.name: text

    background: Rectangle {
        radius: Washi.radius
        color: !control.enabled ? (control.primary ? Washi.raised : "transparent")
            : control.primary ? (control.down ? Washi.accentSoft : control.hovered ? Washi.accentSoft : Washi.accent)
            : control.down ? Washi.raised : control.hovered ? Qt.alpha(Washi.ink, 0.07) : "transparent"
        border.width: control.kind === "quiet" && !control.visualFocus ? 0
            : control.visualFocus ? Washi.focusWidth : Washi.hairline
        border.color: control.visualFocus ? Washi.ai
            : !control.enabled ? Washi.line
            : control.primary ? Washi.accent : Washi.lineStrong
    }
    contentItem: Item {
        implicitWidth: label.implicitWidth
        implicitHeight: label.implicitHeight
        Text {
            id: label
            anchors.centerIn: parent
            text: control.loading ? control.text + " …" : control.text
            textFormat: Text.PlainText
            wrapMode: Text.NoWrap
            elide: Text.ElideNone
            color: control.labelColor
            font.family: Washi.sansFamily
            font.pixelSize: Washi.textBody
            font.weight: Font.DemiBold
            font.letterSpacing: 0.3
        }
    }
}
