// The console under every action: the running task's command, output and result.
import QtQuick
import QtQuick.Controls as QQC2
import QtQuick.Layouts
import org.samurai.backend

QQC2.Pane {
    id: panel

    property bool expanded: false
    readonly property var stateText: ({
        running: "Running", ok: "Finished", failed: "Failed",
        cancelled: "Cancelled", denied: "Not authorised", idle: ""
    })

    readonly property bool active: Backend.state !== "idle"

    padding: Washi.s2

    background: Rectangle {
        color: Washi.bg
        Rectangle {
            width: parent.width
            height: Washi.hairline
            color: Washi.line
        }
    }

    contentItem: ColumnLayout {
        spacing: Washi.s2

        RowLayout {
            spacing: Washi.s2

            WBusy {
                visible: Backend.busy
                Layout.preferredWidth: 48
            }
            Rectangle {   // result mark: colour plus the word beside it
                visible: !Backend.busy
                Layout.preferredWidth: Washi.s2
                Layout.preferredHeight: Washi.s2
                color: Backend.state === "ok" ? Washi.good
                    : Backend.state === "failed" || Backend.state === "denied" ? Washi.danger : Washi.faint
            }
            Plain {
                text: Backend.title + " · " + panel.stateText[Backend.state]
                font.weight: Font.DemiBold
                wrapMode: Text.NoWrap
                elide: Text.ElideRight
            }
            WButton {
                text: "Copy command"
                kind: "quiet"
                onClicked: Backend.copy(Backend.command)
            }
            WButton {
                text: "Copy log"
                kind: "quiet"
                onClicked: Backend.copy(Backend.log.text())
            }
            WButton {
                text: "Cancel"
                visible: Backend.busy && !Backend.privileged
                onClicked: Backend.cancel()
            }
            WButton {
                text: panel.expanded ? "Hide log" : "Show log"
                kind: "quiet"
                onClicked: panel.expanded = !panel.expanded
            }
        }

        WFrame {
            visible: panel.expanded
            fill: Washi.field
            padding: Washi.s2
            Layout.fillWidth: true
            Layout.preferredHeight: 200

            ListView {
                id: lines
                anchors.fill: parent
                clip: true
                model: Backend.log
                boundsBehavior: Flickable.StopAtBounds
                QQC2.ScrollBar.vertical: QQC2.ScrollBar {}
                onCountChanged: Qt.callLater(lines.positionViewAtEnd)
                onVisibleChanged: Qt.callLater(lines.positionViewAtEnd)

                delegate: WLabel {
                    required property string line
                    width: lines.width - Washi.s4
                    text: line
                    textFormat: Text.PlainText
                    wrapMode: Text.WrapAnywhere
                    font.family: Washi.monoFamily
                    font.pixelSize: Washi.textSmall
                }
            }
        }
    }
}
