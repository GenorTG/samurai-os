// One selectable option as a whole-row target: radio (exclusive) or check box, with its
// explanation underneath. The row is a real button, so Tab focuses it and Space toggles it.
// `badge` marks the recommended option. A click only reports (`picked`); the choice decides.
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

AbstractButton {
    id: row
    property string label: ""
    property string badge: ""
    property bool exclusive: false
    signal picked(bool on)

    Layout.fillWidth: true
    implicitHeight: content.implicitHeight + 2 * Theme.s3
    focusPolicy: Qt.StrongFocus
    hoverEnabled: true
    onClicked: row.picked(row.exclusive ? true : !row.checked)

    background: Rectangle {
        radius: Theme.radius
        color: row.checked ? Theme.alpha(Theme.accent, 0.12)
               : row.hovered && row.enabled ? Theme.surfaceHover : Theme.surface
        border.width: row.visualFocus ? 2 : 1
        border.color: row.visualFocus || row.checked ? Theme.accent : Theme.border
        opacity: row.enabled ? 1 : 0.5
    }
    contentItem: RowLayout {
        id: content
        spacing: Theme.s3
        opacity: row.enabled ? 1 : 0.5
        Rectangle {
            Layout.alignment: Qt.AlignTop
            Layout.leftMargin: Theme.s3
            Layout.topMargin: 1
            implicitWidth: 20
            implicitHeight: 20
            radius: row.exclusive ? 10 : 5
            color: row.checked ? Theme.accent : "transparent"
            border.width: 2
            border.color: row.checked ? Theme.accent : Theme.faint
            Rectangle {
                visible: row.exclusive && row.checked
                anchors.centerIn: parent
                width: 8
                height: 8
                radius: 4
                color: Theme.window
            }
            Label {
                visible: !row.exclusive && row.checked
                anchors.centerIn: parent
                text: "✓"
                font.bold: true
                font.pointSize: Theme.fsCaption
                color: Theme.window
            }
        }
        ColumnLayout {
            Layout.fillWidth: true
            Layout.rightMargin: Theme.s3
            spacing: 2
            RowLayout {
                spacing: Theme.s2
                PlainLabel {
                    Layout.fillWidth: true
                    text: row.label
                    font.bold: true
                    font.pointSize: Theme.fsBody
                }
                Rectangle {
                    visible: row.badge !== ""
                    implicitWidth: badgeText.implicitWidth + 14
                    implicitHeight: badgeText.implicitHeight + 4
                    radius: height / 2
                    color: Theme.alpha(Theme.accent, 0.22)
                    Label {
                        id: badgeText
                        anchors.centerIn: parent
                        text: row.badge
                        font.pointSize: Theme.fsCaption
                        color: Theme.text
                    }
                }
            }
            PlainLabel {
                Layout.fillWidth: true
                visible: row.text !== ""
                text: row.text
                color: Theme.muted
                font.pointSize: Theme.fsBody - 0.5
            }
        }
    }
}
