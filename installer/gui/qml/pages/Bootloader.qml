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
    Heading { text: "Boot screen" }
    Choice {
        label: "Graphical boot screen"
        text: "The Samurai boot screen instead of scrolling text; the disk passphrase is asked "
              + "there. Press Esc to see the messages. Only with a desktop."
        enabled: installer.choices.desktop !== "none"
        checked: installer.choices.boot_splash && installer.choices.desktop !== "none"
        onPicked: on => installer.choices.boot_splash = on
    }
    Notice {
        text: "Secure Boot stays off for the installation. It can be set up afterwards."
    }
    Item { Layout.preferredHeight: Theme.s4 }
}
