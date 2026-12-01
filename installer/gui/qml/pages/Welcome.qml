import QtQuick
import QtQuick.Controls
import QtQuick.Dialogs
import QtQuick.Layouts
import "../components"

PageBody {
    readonly property bool onlineEdition: window.facts.flavor !== "offline"

    // first thing on the page: which edition this is and whether it can install now
    NetworkCard {
        visible: onlineEdition && !installer.online
        howTo: true
        title: "Online edition: connect to the internet to continue"
        text: {
            installer.revision
            return installer.networkRequirement() + " The system is downloaded during the "
                   + "installation, so Next stays off until the internet is reachable."
        }
    }
    Notice {
        visible: onlineEdition && installer.online
        kind: "ok"
        title: "Online edition: internet connected"
        text: "The system is downloaded during the installation. Keep this connection until it ends."
    }
    Notice {
        visible: !onlineEdition
        kind: installer.online ? "ok" : "info"
        title: installer.online ? "Offline edition: network connected"
                                : "Offline edition: no network needed for the standard system"
        text: installer.online ? ""
              : "The default KDE system installs without network. Extra apps wait for the first boot."
    }
    PlainLabel {
        Layout.fillWidth: true
        text: "This guide asks a few questions, shows you exactly what will happen, and only then "
              + "touches your disk. The recommended answers are already filled in."
    }
    Heading { text: "This computer" }
    Notice {
        kind: window.facts.uefi ? "ok" : "danger"
        title: window.facts.uefi ? "UEFI firmware" : "Legacy BIOS boot: not supported"
        text: window.facts.uefi ? "" : "Switch the firmware to UEFI mode and boot this medium again."
    }
    Notice {
        kind: window.facts.memory >= 7500 ? "ok" : window.facts.memory >= 3500 ? "warning" : "danger"
        title: "Memory: " + (window.facts.memory / 1024).toFixed(1) + " GiB"
        text: window.facts.memory >= 7500 ? ""
              : "4 GiB is the minimum; 8 GiB is recommended for KDE with gaming."
    }
    Notice {
        kind: "info"
        title: "Before you continue"
        text: "Plug a laptop into AC power. The chosen disk is erased completely (installing beside "
              + "another system is not supported yet): back up anything you want to keep. "
              + "At least 40 GiB of disk space is recommended."
    }

    Heading { text: "Reuse an earlier setup" }
    RowLayout {
        spacing: 10
        Button {
            text: "Load a saved profile…"
            icon.name: "document-open"
            onClicked: dialog.open()
        }
        PlainLabel { Layout.fillWidth: true; text: window.welcomeMessage }
    }
    FileDialog {
        id: dialog
        title: "Load install profile"
        nameFilters: ["Install profiles (*.toml)"]
        onAccepted: window.welcomeMessage = installer.loadProfile(decodeURIComponent(selectedFile.toString()))
    }
}
