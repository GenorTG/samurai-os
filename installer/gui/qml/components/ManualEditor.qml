// Manual partitioning: one row per existing partition, plus the partitions to create.
// Nothing is written here; the planner below says what the choices do.
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

ColumnLayout {
    id: editor
    readonly property bool encryption: installer.choices.encryption
    readonly property var mounts: window.options.mounts.map(
        m => ({ id: m, name: m === "" ? "no mount point" : m }))
    function filesystems(list) { return list.map(f => ({ id: f, name: f })) }
    readonly property var fixedAtMount: ["/", "swap", "/boot", ""]

    Layout.fillWidth: true
    spacing: 8

    PlainLabel {
        Layout.fillWidth: true
        text: "Samurai OS needs a formatted “/” partition and a FAT32 EFI partition at “/boot” "
              + "(at least 1 GiB). Partitions left on “Do not touch” keep their contents."
    }

    Repeater {
        model: installer.allPartitions
        delegate: Frame {
            id: row
            required property var modelData
            Layout.fillWidth: true
            readonly property string action: modelData.action
            ColumnLayout {
                anchors.fill: parent
                PlainLabel {
                    Layout.fillWidth: true
                    text: row.modelData.text + (row.modelData.onTarget ? "" : "   (another disk)")
                    font.bold: row.action !== ""
                }
                Flow {
                    Layout.fillWidth: true
                    spacing: 8
                    Pick {
                        // other disks: their partitions are used or formatted, never
                        // deleted or resized
                        rows: window.options.actions.filter(
                            a => row.modelData.onTarget || (a.id !== "delete" && a.id !== "resize"))
                        chosen: row.action
                        onPicked: id => installer.setPartitionAction(row.modelData.partuuid, id)
                    }
                    Pick {
                        visible: row.action === "keep" || row.action === "format"
                                 || row.action === "resize"
                        rows: editor.mounts
                        chosen: row.modelData.mount
                        onPicked: id => installer.setPartitionField(row.modelData.partuuid, "mount", id)
                    }
                    Pick {
                        visible: row.action === "format"
                        rows: editor.filesystems(window.options.filesystems.filter(f => f !== "unformatted"))
                        chosen: row.modelData.filesystem
                        onPicked: id => installer.setPartitionField(row.modelData.partuuid, "filesystem", id)
                    }
                    Label { visible: row.action === "resize"; text: "New size (GiB)"; height: 30
                            verticalAlignment: Text.AlignVCenter }
                    GiB {
                        visible: row.action === "resize"
                        from: 1
                        amount: row.modelData.sizeGib
                        onEdited: value => installer.setPartitionField(row.modelData.partuuid, "size_gib", value)
                    }
                    CheckBox {
                        visible: row.action === "format" && editor.encryption
                                 && editor.fixedAtMount.indexOf(row.modelData.mount) < 0
                        text: "Encrypt"
                        checked: row.modelData.encrypt
                        onClicked: installer.setPartitionField(row.modelData.partuuid, "encrypt", checked)
                    }
                }
            }
        }
    }

    Heading { text: "New partitions on " + installer.choices.disk }
    PlainLabel {
        Layout.fillWidth: true
        visible: installer.newPartitions.length === 0
        text: "None yet. They go into free space, including space freed by deleting or shrinking."
        opacity: 0.75
    }
    Repeater {
        model: installer.newPartitions
        delegate: Flow {
            id: fresh
            required property var modelData
            Layout.fillWidth: true
            spacing: 8
            GiB {
                amount: fresh.modelData.sizeGib
                onEdited: value => installer.setNewField(fresh.modelData.index, "size_gib", value)
            }
            Label { text: fresh.modelData.sizeGib === 0 ? "GiB (the rest)" : "GiB"; height: 30
                    verticalAlignment: Text.AlignVCenter }
            Pick {
                rows: editor.filesystems(window.options.filesystems)
                chosen: fresh.modelData.filesystem
                onPicked: id => installer.setNewField(fresh.modelData.index, "filesystem", id)
            }
            Pick {
                rows: editor.mounts
                chosen: fresh.modelData.mount
                onPicked: id => installer.setNewField(fresh.modelData.index, "mount", id)
            }
            CheckBox {
                visible: editor.encryption && editor.fixedAtMount.indexOf(fresh.modelData.mount) < 0
                text: "Encrypt"
                checked: fresh.modelData.encrypt
                onClicked: installer.setNewField(fresh.modelData.index, "encrypt", checked)
            }
            Button {
                text: "Remove"
                icon.name: "list-remove"
                onClicked: installer.removeEntry(fresh.modelData.index)
            }
        }
    }
    Flow {
        Layout.fillWidth: true
        spacing: 8
        Button {
            text: "Add boot partition (2 GiB)"
            icon.name: "list-add"
            onClicked: installer.addPartition(2, "fat32", "/boot")
        }
        Button {
            text: "Add system partition (rest)"
            icon.name: "list-add"
            onClicked: installer.addPartition(0, installer.choices.filesystem, "/")
        }
        Button {
            text: "Add swap partition (8 GiB)"
            icon.name: "list-add"
            onClicked: installer.addPartition(8, "swap", "swap")
        }
        Button {
            text: "Add other partition"
            icon.name: "list-add"
            onClicked: installer.addPartition(10, "ext4", "")
        }
        Button { text: "Undo all changes"; icon.name: "edit-reset"; onClicked: installer.resetPartitions() }
    }
}
