// Root file system (erase and alongside) and swap (every mode).
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

ColumnLayout {
    id: options
    readonly property bool manual: installer.choices.layout === "manual"
    Layout.fillWidth: true
    spacing: 6

    Heading { text: "File system"; visible: !options.manual }
    Repeater {
        model: options.manual ? [] : window.options.rootFilesystems
        delegate: Choice {
            required property var modelData
            exclusive: true
            label: modelData.name
            text: modelData.text
            checked: installer.choices.filesystem === modelData.id
            onPicked: installer.choices.filesystem = modelData.id
        }
    }

    Heading { text: "Swap" }
    Repeater {
        // in manual mode a swap partition is added in the table above
        model: window.options.swaps.filter(s => !(options.manual && s.id === "partition"))
        delegate: Choice {
            required property var modelData
            exclusive: true
            label: modelData.name
            text: modelData.text
            checked: installer.choices.swap === modelData.id
            onPicked: installer.choices.swap = modelData.id
        }
    }
    RowLayout {
        visible: installer.choices.swap === "file"
                 || (installer.choices.swap === "partition" && !options.manual)
        Label { text: "Swap size (GiB)" }
        GiB {
            from: 1
            to: 256
            amount: installer.choices.swap_size_gib
            onEdited: gib => installer.choices.swap_size_gib = gib
        }
        PlainLabel {
            text: "This computer has " + Math.ceil((window.facts.memory ?? 0) / 1024)
                  + " GiB of memory."
            opacity: 0.75
        }
    }
    CheckBox {
        id: advanced
        visible: installer.choices.swap !== "none"
        text: "Advanced swap settings"
        checked: !installer.choices.zram || installer.choices.zram_size_gib > 0
                 || installer.choices.zram_algorithm !== "zstd" || installer.choices.swappiness > 0
    }
    GridLayout {
        id: tuning
        readonly property bool disk: installer.choices.swap === "partition"
                                     || installer.choices.swap === "file"
        readonly property bool compressed: !disk || installer.choices.zram
        visible: advanced.visible && advanced.checked
        columns: 2
        columnSpacing: 12

        Label { text: "Compressed memory (zram)"; visible: tuning.disk }
        CheckBox {
            visible: tuning.disk
            text: "Use it first, disk swap only when it is full"
            checked: installer.choices.zram
            onClicked: {
                installer.choices.zram = checked
                checked = Qt.binding(() => installer.choices.zram)
            }
        }
        Label { text: "zram size (GiB, 0 = half of memory)"; visible: tuning.compressed }
        GiB {
            visible: tuning.compressed
            from: 0
            to: 256
            amount: installer.choices.zram_size_gib
            onEdited: gib => installer.choices.zram_size_gib = gib
        }
        Label { text: "zram compression"; visible: tuning.compressed }
        Pick {
            visible: tuning.compressed
            rows: [{ id: "zstd", name: "zstd (smaller, default)" }, { id: "lz4", name: "lz4 (faster)" }]
            chosen: installer.choices.zram_algorithm
            onPicked: id => installer.choices.zram_algorithm = id
        }
        Label { text: "Swappiness (0 = system default)" }
        GiB {
            from: 0
            to: 200
            amount: installer.choices.swappiness
            onEdited: value => installer.choices.swappiness = value
        }
    }
    CheckBox {
        visible: installer.choices.swap === "partition" || installer.choices.swap === "file"
                 || (options.manual
                     && installer.newPartitions.concat(installer.allPartitions)
                            .some(p => p.mount === "swap"))
        text: "Allow hibernation (suspend to disk)"
        checked: installer.choices.hibernate
        onClicked: {
            installer.choices.hibernate = checked
            checked = Qt.binding(() => installer.choices.hibernate)
        }
    }
}
