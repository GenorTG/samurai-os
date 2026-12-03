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
        text: "A few questions, then a summary of exactly what will happen. Nothing touches your "
              + "disk until you confirm at the end, and the recommended answers are already filled in."
        font.pointSize: Theme.fsBody + 0.5
    }

    Heading { text: "This computer" }
    Card {
        padding: Theme.s2
        spacing: 0
        Repeater {
            model: [
                { kind: window.facts.uefi ? "ok" : "danger",
                  title: window.facts.uefi ? "UEFI firmware" : "Legacy BIOS boot is not supported",
                  text: window.facts.uefi ? "" : "Switch the firmware to UEFI mode and boot this medium again." },
                { kind: window.facts.memory >= 7500 ? "ok" : window.facts.memory >= 3500 ? "warning" : "danger",
                  title: "Memory: " + (window.facts.memory / 1024).toFixed(1) + " GiB",
                  text: window.facts.memory >= 7500 ? ""
                        : "4 GiB is the minimum; 8 GiB is recommended for KDE with gaming." }
            ]
            delegate: RowLayout {
                required property var modelData
                Layout.fillWidth: true
                Layout.margins: Theme.s2
                spacing: Theme.s3
                Rectangle {
                    Layout.alignment: Qt.AlignVCenter
                    implicitWidth: 22
                    implicitHeight: 22
                    radius: 11
                    color: Theme.kindColor(modelData.kind)
                    Label {
                        anchors.centerIn: parent
                        text: modelData.kind === "ok" ? "✓" : "!"
                        font.bold: true
                        font.pointSize: Theme.fsCaption
                        color: "#1b1e20"
                    }
                }
                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: 0
                    PlainLabel { Layout.fillWidth: true; text: modelData.title; font.bold: true }
                    PlainLabel {
                        Layout.fillWidth: true
                        visible: modelData.text !== ""
                        text: modelData.text
                        color: Theme.muted
                    }
                }
            }
        }
    }

    Notice {
        kind: "warning"
        title: "Back up before you continue"
        text: "The default layout erases the whole disk you pick. Installing beside another system or "
              + "partitioning by hand is on the Disk page. Back up anything you want to keep, and plug a "
              + "laptop into AC power."
    }

    Heading { text: "Reuse an earlier setup" }
    RowLayout {
        spacing: Theme.s3
        Button {
            text: "Load a saved profile…"
            icon.name: "document-open"
            onClicked: dialog.open()
        }
        PlainLabel { Layout.fillWidth: true; text: window.welcomeMessage; color: Theme.muted }
    }
    FileDialog {
        id: dialog
        title: "Load install profile"
        nameFilters: ["Install profiles (*.toml)"]
        onAccepted: window.welcomeMessage = installer.loadProfile(decodeURIComponent(selectedFile.toString()))
    }
    Item { Layout.preferredHeight: Theme.s4 }
}
