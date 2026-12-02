import QtQuick
import QtQuick.Layouts
import "../components"

PageBody {
    Repeater {
        model: window.options.bootloaders
        delegate: Choice {
            required property var modelData
            exclusive: true
            label: modelData.name
            text: modelData.text
            badge: modelData.id === "limine" ? "Default" : ""
            checked: installer.choices.bootloader === modelData.id
            onPicked: installer.choices.bootloader = modelData.id
        }
    }
    Notice {
        text: "Secure Boot stays off for the installation. It can be set up afterwards."
    }
    Item { Layout.preferredHeight: Theme.s4 }
}
