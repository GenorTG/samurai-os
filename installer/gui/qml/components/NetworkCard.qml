// "This needs internet and there is none": what is wrong, how to connect, and the two
// buttons that fix it. Used on the Welcome page and, while offline, above every page.
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

Notice {
    id: card
    property bool howTo: false     // the longer connection help (Welcome page)

    kind: "danger"

    PlainLabel {
        Layout.fillWidth: true
        visible: card.howTo
        text: "Cable: plug it in, it connects by itself. Wi-Fi: open the network settings and pick "
              + "your network. This live desktop types with the US keyboard layout, so use "
              + "“Show password” while entering the Wi-Fi password. No internet for this computer? "
              + "Download the offline edition and write that to the USB drive instead."
    }
    RowLayout {
        spacing: 10
        Button {
            text: "Open network settings"
            icon.name: "network-wireless"
            highlighted: true
            onClicked: installer.openNetworkSettings()
        }
        Button {
            text: installer.checkingNetwork ? "Checking…" : "Check again"
            icon.name: "view-refresh"
            enabled: !installer.checkingNetwork
            onClicked: installer.checkNetwork()
        }
    }
}
