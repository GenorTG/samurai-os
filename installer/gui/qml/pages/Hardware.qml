import QtQuick
import QtQuick.Layouts
import "../components"

PageBody {
    Heading { text: "Detected graphics" }
    Card {
        padding: Theme.s3
        spacing: Theme.s2
        Repeater {
            model: window.facts.gpus
            delegate: ColumnLayout {
                required property var modelData
                Layout.fillWidth: true
                spacing: 0
                PlainLabel { Layout.fillWidth: true; text: modelData.device; font.bold: true }
                PlainLabel {
                    Layout.fillWidth: true
                    text: modelData.vendor + "  ·  PCI " + modelData.address
                    color: Theme.muted
                    font.pointSize: Theme.fsCaption + 0.5
                }
            }
        }
        PlainLabel {
            visible: window.facts.gpus.length === 0
            text: "No graphics controller was identified."
            color: Theme.muted
        }
        PlainLabel {
            Layout.fillWidth: true
            text: "Open drivers for AMD, Intel and virtual machines are always installed."
            color: Theme.muted
            font.pointSize: Theme.fsCaption + 0.5
        }
    }
    Heading { text: "NVIDIA driver" }
    Repeater {
        model: window.options.nvidia
        delegate: Choice {
            required property var modelData
            exclusive: true
            label: modelData.name
            text: modelData.text
            badge: modelData.id === "auto" ? "Recommended" : ""
            checked: installer.choices.nvidia === modelData.id
            onPicked: installer.choices.nvidia = modelData.id
        }
    }
    Heading { visible: installer.choices.nvidia !== "no"; text: "CUDA" }
    Choice {
        visible: installer.choices.nvidia !== "no"
        label: "CUDA toolkit"
        text: window.facts.gpus.some(g => g.cuda)
              ? "cuda, cudnn and nvtop: about 4 GB more to download."
              : "Needs an NVIDIA Turing (RTX 20) or newer card. None was found, so nothing is added."
        checked: installer.choices.cuda
        onPicked: on => installer.choices.cuda = on
    }
    Item { Layout.preferredHeight: Theme.s4 }
}
