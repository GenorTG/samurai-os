// Install alongside: which free space, how much of it, whether to shrink a partition
// for it, and the boot partition.
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

ColumnLayout {
    id: options
    readonly property var disk: installer.disk
    readonly property var parts: disk.partitions ?? []
    readonly property var regions: (disk.layout ?? []).filter(s => s.state === "free"
                                                              && s.size >= 1073741824)
    readonly property var resizable: parts.filter(p => p.fstype === "ntfs" || p.fstype === "ext4")
    function gib(bytes) { return Math.floor(bytes / 1073741824) }

    Layout.fillWidth: true
    spacing: 6

    GridLayout {
        columns: 2
        columnSpacing: 12
        Label { text: "Make room by shrinking" }
        Pick {
            rows: [{ id: "", name: "Nothing: use the free space" }]
                  .concat(options.resizable.map(p => ({ id: p.partuuid, name: p.description })))
            chosen: installer.choices.shrink
            onPicked: id => {
                const part = options.parts.find(p => p.partuuid === id)
                installer.choices.shrink_to_gib = part ? Math.max(1, Math.ceil(options.gib(part.size) / 2)) : 0
                installer.choices.start_mib = 0
                installer.choices.shrink = id
            }
        }
        Label { text: "Its new size (GiB)"; visible: installer.choices.shrink !== "" }
        GiB {
            visible: installer.choices.shrink !== ""
            from: 1
            amount: installer.choices.shrink_to_gib
            onEdited: value => installer.choices.shrink_to_gib = value
        }
        Label { text: "Free space to use"; visible: installer.choices.shrink === "" }
        Pick {
            visible: installer.choices.shrink === ""
            rows: [{ id: "0", name: "The largest free area" }].concat(options.regions.map(r => ({
                id: String(Math.floor(r.start / 1048576)),
                name: r.size_text + " free, starting at " + options.gib(r.start) + " GiB" })))
            chosen: String(installer.choices.start_mib)
            onPicked: id => installer.choices.start_mib = parseInt(id)
        }
        Label { text: "Size for Samurai OS (GiB)" }
        RowLayout {
            GiB {
                amount: installer.choices.size_gib
                onEdited: value => installer.choices.size_gib = value
            }
            PlainLabel { text: "0 = all of that space"; opacity: 0.75 }
        }
        Label { text: "Boot partition" }
        Pick {
            rows: [{ id: "new", name: "Create a new 2 GiB one (recommended)" }].concat(
                options.parts.filter(p => p.esp && p.size >= 1073741824)
                       .map(p => ({ id: p.partuuid, name: "Share " + p.description })))
            chosen: installer.choices.esp
            onPicked: id => installer.choices.esp = id
        }
    }
    PlainLabel {
        Layout.fillWidth: true
        visible: options.parts.some(p => p.esp && p.size < 1073741824)
        text: "The existing boot partition is under 1 GiB (Windows makes 100 MiB), too small "
              + "to share: it is left as it is and a new one is created."
        opacity: 0.75
    }
}
