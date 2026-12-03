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
        PlainLabel { Layout.fillWidth: true; text: "Pick the disk to install on." }
        Button { text: "Rescan"; icon.name: "view-refresh"; onClicked: installer.refreshDisks() }
    }

    Repeater {
        id: cards
        model: installer.disks
        // the same row as every other choice, so the radio sits in the middle of the whole card
        delegate: Choice {
            required property var modelData
            readonly property string warning: modelData.blocked !== "" ? modelData.blocked
                : modelData.small ? "Smaller than the recommended 40 GiB." : ""
            exclusive: true
            enabled: modelData.blocked === ""
            checked: installer.choices.disk === modelData.path
            label: modelData.path + "   —   " + modelData.size + "   —   " + modelData.model
                   + (modelData.removable ? "  (removable)" : "")
            text: (modelData.partitions.length > 0
                   ? "On it now:\n" + modelData.partitions.join("\n")
                   : "No partitions or file systems found.")
                  + (warning !== "" ? "\n⚠ " + warning : "")
            onPicked: if (!checked) installer.selectDisk(modelData.path)
        }
    }
    Notice {
        visible: installer.disks.length === 0
        kind: "danger"
        title: "No disks found"
        text: "Attach a disk, then press Rescan."
    }

    Heading { text: "Encryption" }
    CheckBox {
        text: "Encrypt the system (LUKS2, recommended)"
        checked: installer.choices.encryption
        onClicked: {
            installer.choices.encryption = checked
            checked = Qt.binding(() => installer.choices.encryption)
        }
    }
    GridLayout {
        columns: 2
        columnSpacing: 12
        visible: installer.choices.encryption
        Label { text: "Passphrase" }
        TextField {
            id: pass
            Layout.preferredWidth: 360
            echoMode: reveal.checked ? TextInput.Normal : TextInput.Password
            inputMethodHints: Qt.ImhSensitiveData | Qt.ImhNoPredictiveText
            placeholderText: "At least 8 characters"
            onTextChanged: installer.setPassphrase(text, repeat.text)
        }
        Label { text: "Again" }
        TextField {
            id: repeat
            Layout.preferredWidth: 360
            echoMode: pass.echoMode
            inputMethodHints: pass.inputMethodHints
            onTextChanged: installer.setPassphrase(pass.text, text)
        }
        Item { width: 1 }
        CheckBox { id: reveal; text: "Show passphrase" }
    }
    Notice {
        visible: installer.choices.encryption
        kind: "warning"
        text: "You type this passphrase at every start, with the “" + installer.choices.keyboard
              + "” keyboard layout. If you lose it, your data cannot be recovered."
    }
    Notice {
        visible: !installer.choices.encryption
        kind: "warning"
        text: "Without encryption anyone with physical access to the disk can read your files."
    }

    Heading { text: "How to install"; visible: page.chosen !== null }
    Repeater {
        model: page.chosen !== null ? window.options.diskModes : []
        delegate: Choice {
            required property var modelData
            exclusive: true
            label: modelData.name
            text: modelData.text
            checked: installer.choices.layout === modelData.id
            onPicked: installer.choices.layout = modelData.id
        }
    }
    Loader {
        Layout.fillWidth: true
        active: page.chosen !== null && installer.choices.layout === "alongside"
        visible: active
        sourceComponent: AlongsideOptions {}
    }
    Loader {
        Layout.fillWidth: true
        active: page.chosen !== null && installer.choices.layout === "manual"
        visible: active
        sourceComponent: ManualEditor {}
    }
    Loader {
        Layout.fillWidth: true
        active: page.chosen !== null
        visible: active
        sourceComponent: GuidedOptions {}
    }

    LayoutBar {
        visible: page.chosen !== null
        title: "Now"
        states: false
        segments: installer.plan.before ?? installer.disk.layout ?? []
    }
    LayoutBar {
        visible: page.chosen !== null && (installer.plan.layout ?? []).length > 0
        title: "After the install"
        segments: installer.plan.layout ?? []
    }
    DiskPlan {
        visible: page.chosen !== null
        plan: installer.plan
    }
    PlainLabel {
        Layout.fillWidth: true
        visible: page.chosen !== null
        text: "Nothing is written until you confirm on the Summary page."
        font.bold: true
    }
    Item { Layout.preferredHeight: 8 }
}
