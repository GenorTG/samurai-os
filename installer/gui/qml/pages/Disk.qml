import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "../components"

PageBody {
    id: page
    readonly property var chosen: {
        const wanted = installer.choices.disk
        return installer.disks.find(d => d.path === wanted) ?? null
    }

    function activate() {
        for (let i = 0; i < cards.count; i++) {
            const card = cards.itemAt(i)
            if (card && card.modelData.blocked === "") {
                card.forceActiveFocus(Qt.TabFocusReason)
                return
            }
        }
    }

    RowLayout {
        Layout.fillWidth: true
        PlainLabel {
            Layout.fillWidth: true
            text: "Pick the disk to erase and install on."
            font.pointSize: Theme.fsBody + 0.5
        }
        Button { text: "Rescan"; icon.name: "view-refresh"; flat: true; onClicked: installer.refreshDisks() }
    }

    Repeater {
        id: cards
        model: installer.disks
        delegate: AbstractButton {
            id: card
            required property var modelData
            readonly property bool selected: installer.choices.disk === modelData.path
            Layout.fillWidth: true
            implicitHeight: body.implicitHeight + 2 * Theme.s3
            enabled: modelData.blocked === ""
            hoverEnabled: true
            focusPolicy: Qt.StrongFocus
            onClicked: installer.choices.disk = modelData.path
            background: Rectangle {
                radius: Theme.radius
                color: card.selected ? Theme.alpha(Theme.danger, 0.12)
                       : card.hovered && card.enabled ? Theme.surfaceHover : Theme.surface
                border.width: card.visualFocus || card.selected ? 2 : 1
                border.color: card.selected ? Theme.danger : card.visualFocus ? Theme.accent : Theme.border
                opacity: card.enabled ? 1 : 0.55
            }
            contentItem: RowLayout {
                id: body
                spacing: Theme.s3
                opacity: card.enabled ? 1 : 0.55
                Rectangle {
                    Layout.alignment: Qt.AlignTop
                    Layout.leftMargin: Theme.s3
                    Layout.topMargin: 2
                    implicitWidth: 20
                    implicitHeight: 20
                    radius: 10
                    color: "transparent"
                    border.width: 2
                    border.color: card.selected ? Theme.danger : Theme.faint
                    Rectangle {
                        visible: card.selected
                        anchors.centerIn: parent
                        width: 10
                        height: 10
                        radius: 5
                        color: Theme.danger
                    }
                }
                ColumnLayout {
                    Layout.fillWidth: true
                    Layout.rightMargin: Theme.s3
                    spacing: 2
                    RowLayout {
                        spacing: Theme.s3
                        PlainLabel {
                            text: card.modelData.size
                            font.bold: true
                            font.pointSize: Theme.fsSection + 1
                        }
                        PlainLabel {
                            Layout.fillWidth: true
                            text: card.modelData.model + (card.modelData.removable ? "  ·  removable" : "")
                            elide: Text.ElideRight
                            maximumLineCount: 1
                        }
                        PlainLabel {
                            text: card.modelData.path
                            color: Theme.muted
                            font.family: "monospace"
                            font.pointSize: Theme.fsCaption
                        }
                    }
                    PlainLabel {
                        Layout.fillWidth: true
                        text: card.modelData.partitions.length > 0
                              ? "On it now:\n" + card.modelData.partitions.join("\n")
                              : "No partitions or file systems found."
                        color: Theme.muted
                        font.pointSize: Theme.fsCaption + 0.5
                    }
                    PlainLabel {
                        Layout.fillWidth: true
                        visible: text !== ""
                        text: card.modelData.blocked !== "" ? card.modelData.blocked
                              : card.modelData.small ? "Smaller than the recommended 40 GiB." : ""
                        color: Theme.warning
                        font.pointSize: Theme.fsCaption + 0.5
                    }
                }
            }
        }
    }
    Notice {
        visible: installer.disks.length === 0
        kind: "danger"
        title: "No disks found"
        text: "Attach a disk, then press Rescan."
    }
    Notice {
        visible: page.chosen !== null
        kind: "danger"
        title: page.chosen ? "Everything on " + page.chosen.path + " (" + page.chosen.size + ", "
                             + page.chosen.model + ") will be permanently erased." : ""
        text: "New layout: a 2 GiB boot (EFI) partition and one "
              + (installer.choices.encryption ? "encrypted " : "")
              + "btrfs partition with separate subvolumes for snapshots. "
              + "Nothing is written until you confirm on the Summary page."
    }

    Heading { text: "Encryption" }
    Choice {
        label: "Encrypt the system (LUKS2)"
        badge: "Recommended"
        text: "Protects your files if the computer is lost or stolen. You type the passphrase at every start."
        checked: installer.choices.encryption
        onPicked: on => installer.choices.encryption = on
    }
    Card {
        visible: installer.choices.encryption
        spacing: Theme.s2
        PlainLabel { text: "Passphrase"; font.bold: true }
        TextField {
            id: pass
            Layout.fillWidth: true
            echoMode: reveal.checked ? TextInput.Normal : TextInput.Password
            inputMethodHints: Qt.ImhSensitiveData | Qt.ImhNoPredictiveText
            placeholderText: "At least 8 characters"
            onTextChanged: installer.setPassphrase(text, repeat.text)
        }
        PlainLabel { text: "Repeat it"; font.bold: true }
        TextField {
            id: repeat
            Layout.fillWidth: true
            echoMode: pass.echoMode
            inputMethodHints: pass.inputMethodHints
            onTextChanged: installer.setPassphrase(pass.text, text)
        }
        CheckBox { id: reveal; text: "Show passphrase" }
        PlainLabel {
            Layout.fillWidth: true
            color: Theme.muted
            font.pointSize: Theme.fsCaption + 0.5
            text: "It is typed with the “" + installer.choices.keyboard + "” keyboard layout. "
                  + "If you lose it, your data cannot be recovered."
        }
    }
    Notice {
        visible: !installer.choices.encryption
        kind: "warning"
        text: "Without encryption anyone with physical access to the disk can read your files."
    }
    Item { Layout.preferredHeight: Theme.s4 }
}
