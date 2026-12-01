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
            onToggled: installer.choices.filesystem = modelData.id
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
            onToggled: installer.choices.swap = modelData.id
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
