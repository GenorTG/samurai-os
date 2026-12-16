// Shown before every change: what happens, and the exact commands that will run.
import QtQuick
import QtQuick.Controls as QQC2
import QtQuick.Layouts
import org.samurai.backend

QQC2.Dialog {
    id: dialog

    property string message
    property string details
    property var steps: []
    property string confirmText: "Continue"
    property bool destructive: false
    property var action: null

    // {title, message, details, steps, confirmText, destructive, action}; no action: close only
    function ask(options) {
        title = options.title
        message = options.message || ""
        details = options.details || ""
        steps = options.steps || []
        confirmText = options.confirmText || "Continue"
        destructive = options.destructive || false
        action = options.action || null
        open()
    }

    parent: QQC2.Overlay.overlay
    anchors.centerIn: parent
    width: Math.min(parent.width - Washi.s7, 640)
    modal: true
    padding: Washi.s5
    topPadding: Washi.s4

    onAccepted: {
        const run = action
        action = null
        if (run) {
            run()
        }
    }

    QQC2.Overlay.modal: Rectangle {
        color: Washi.scrim
    }

    background: Rectangle {
        radius: Washi.radius
        color: Washi.surface
        border.width: Washi.hairline
        border.color: Washi.lineStrong
        Rectangle {
            width: parent.width
            height: Washi.ruleWidth
            color: dialog.destructive ? Washi.danger : Washi.rule
        }
    }

    header: Item {
        implicitHeight: titleLabel.implicitHeight + Washi.s5 + Washi.s2
        WHeading {
            id: titleLabel
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: parent.top
            anchors.margins: Washi.s5
            anchors.topMargin: Washi.s5
            level: 2
            text: dialog.title
            textFormat: Text.PlainText
        }
    }

    contentItem: ColumnLayout {
        spacing: Washi.s4

        Plain {
            text: dialog.message
            visible: text !== ""
        }

        QQC2.ScrollView {
            id: detailScroll
            Layout.fillWidth: true
            Layout.preferredHeight: Math.min(detailText.implicitHeight + Washi.s3, 240)
            visible: dialog.details !== ""

            QQC2.TextArea {
                id: detailText
                text: dialog.details
                textFormat: TextEdit.PlainText
                readOnly: true
                wrapMode: TextEdit.Wrap
                color: Washi.ink
                font.family: Washi.monoFamily
                font.pixelSize: Washi.textSmall
                background: Rectangle {
                    color: Washi.field
                    radius: Washi.radius
                    border.width: Washi.hairline
                    border.color: Washi.line
                }
            }
        }

        ColumnLayout {
            visible: dialog.steps.length > 0
            spacing: Washi.s1

            Plain {
                text: dialog.steps.some(s => !!s.verb)
                    ? "This runs (you may be asked for your password):" : "This runs:"
                color: Washi.muted
            }

            Repeater {
                model: dialog.steps

                Plain {
                    required property var modelData
                    text: Backend.describe(modelData)
                    font.family: Washi.monoFamily
                    font.pixelSize: Washi.textSmall
                    wrapMode: Text.WrapAnywhere
                }
            }
        }
    }

    footer: Item {
        implicitHeight: buttons.implicitHeight + Washi.s5 * 2
        QQC2.DialogButtonBox {
            id: buttons
            anchors.right: parent.right
            anchors.bottom: parent.bottom
            anchors.margins: Washi.s5
            spacing: Washi.s2
            padding: 0
            background: null
            alignment: Qt.AlignRight
            // Qt wires accepted/rejected to the dialog only when the footer IS the button box;
            // it sits inside an Item here, so connect them by hand.
            onAccepted: dialog.accept()
            onRejected: dialog.reject()

            WButton {
                text: dialog.action ? "Cancel" : "Close"
                kind: dialog.action ? "secondary" : "primary"
                QQC2.DialogButtonBox.buttonRole: QQC2.DialogButtonBox.RejectRole
            }
            WButton {
                text: dialog.confirmText
                kind: "primary"
                visible: dialog.action !== null
                QQC2.DialogButtonBox.buttonRole: QQC2.DialogButtonBox.AcceptRole
            }
        }
    }
}
