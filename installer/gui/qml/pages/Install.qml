import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "../components"

ColumnLayout {
    id: page
    property string message: ""
    readonly property bool failed: installer.state === "failed"
    // the log is for when something goes wrong; while all is well it stays out of the way
    property bool showLog: failed
    onFailedChanged: if (failed) showLog = true
    spacing: Theme.s3

    Card {
        Layout.maximumWidth: Theme.contentWidth
        Layout.alignment: Qt.AlignHCenter
        Layout.rightMargin: Theme.s3
        spacing: Theme.s2
        padding: Theme.s5
        PlainLabel {
            Layout.fillWidth: true
            text: page.failed ? "The installation stopped" : installer.stage + "…"
            font.pointSize: Theme.fsSection + 3
            font.bold: true
        }
        RowLayout {
            Layout.fillWidth: true
            spacing: Theme.s3
            ProgressBar {
                Layout.fillWidth: true
                from: 0
                to: 100
                value: installer.percent
            }
            Label {
                text: installer.percent + " %"
                font.bold: true
                font.pointSize: Theme.fsSection
            }
        }
        PlainLabel {
            Layout.fillWidth: true
            visible: !page.failed && installer.detail !== ""
            text: installer.detail
            elide: Text.ElideRight
            maximumLineCount: 1
            font.family: "monospace"
            font.pointSize: Theme.fsCaption + 0.5
        }
        PlainLabel {
            Layout.fillWidth: true
            visible: !page.failed && installer.counters !== ""
            text: installer.counters
            color: Theme.accent
            font.bold: true
        }
        RowLayout {
            Layout.fillWidth: true
            visible: !page.failed && installer.idleSeconds >= 20
            spacing: Theme.s2
            BusyIndicator { implicitWidth: 22; implicitHeight: 22; running: parent.visible }
            PlainLabel {
                Layout.fillWidth: true
                text: "Still working: no new output for " + installer.idleSeconds + " s. Large downloads and "
                      + "package hooks can be quiet for a while; this is normal unless it lasts several minutes."
                color: Theme.warning
            }
        }
        PlainLabel {
            Layout.fillWidth: true
            visible: !page.failed
            text: "This takes a while. Keep the computer powered on and plugged in; you can leave it alone."
            color: Theme.muted
        }
    }
    Notice {
        Layout.maximumWidth: Theme.contentWidth
        Layout.alignment: Qt.AlignHCenter
        Layout.rightMargin: Theme.s3
        visible: installer.waitingForNetwork
        kind: "warning"
        title: "Waiting for the network"
        text: "The download paused because the connection was lost. Check the cable or reconnect Wi-Fi: the installation continues by itself."
    }
    Notice {
        Layout.maximumWidth: Theme.contentWidth
        Layout.alignment: Qt.AlignHCenter
        Layout.rightMargin: Theme.s3
        visible: installer.pauseReason !== ""
        kind: "warning"
        title: "The download stopped"
        text: installer.pauseReason + "\nCheck the network, then retry: the installation continues where it is, without erasing the disk again."
    }
    RowLayout {
        Layout.fillWidth: true
        Layout.maximumWidth: Theme.contentWidth
        Layout.alignment: Qt.AlignHCenter
        Layout.rightMargin: Theme.s3
        visible: installer.pauseReason !== ""
        spacing: Theme.s3
        Button {
            text: "Retry download"
            icon.name: "view-refresh"
            highlighted: true
            onClicked: installer.retryDownload()
        }
        Button {
            text: "Stop the installation"
            icon.name: "process-stop"
            onClicked: installer.stopInstall()
        }
    }
    Notice {
        Layout.maximumWidth: Theme.contentWidth
        Layout.alignment: Qt.AlignHCenter
        Layout.rightMargin: Theme.s3
        visible: page.failed
        kind: "danger"
        title: "Installation failed"
        text: installer.failure + "\nThe live system was cleaned up. The log below says what happened."
    }
    RowLayout {
        Layout.fillWidth: true
        Layout.maximumWidth: Theme.contentWidth
        Layout.alignment: Qt.AlignHCenter
        Layout.rightMargin: Theme.s3
        spacing: Theme.s2
        Button {
            text: page.showLog ? "Hide details" : "Show details"
            icon.name: page.showLog ? "arrow-down" : "arrow-right"
            flat: true
            onClicked: page.showLog = !page.showLog
        }
        Item { Layout.fillWidth: true }
        PlainLabel { text: page.message; color: Theme.muted }
        Button { text: "Copy log"; icon.name: "edit-copy"; flat: true; onClicked: { log.copyAll(); page.message = "Log copied." } }
        Button { text: "Save log"; icon.name: "document-save"; flat: true; onClicked: page.message = installer.saveLog() }
    }
    LogView {
        id: log
        visible: page.showLog
        Layout.fillWidth: true
        Layout.fillHeight: true
        Layout.maximumWidth: Theme.contentWidth
        Layout.alignment: Qt.AlignHCenter
        Layout.rightMargin: Theme.s3
    }
    Item { Layout.fillHeight: !page.showLog }
    RowLayout {
        Layout.fillWidth: true
        Layout.maximumWidth: Theme.contentWidth
        Layout.alignment: Qt.AlignHCenter
        Layout.rightMargin: Theme.s3
        Layout.bottomMargin: Theme.s4
        visible: page.failed
        spacing: Theme.s3
        Button {
            text: "Open rescue shell"
            icon.name: "utilities-terminal"
            onClicked: installer.openTerminal()
        }
        Item { Layout.fillWidth: true }
        Button {
            text: "Back to the summary"
            icon.name: "go-previous"
            highlighted: true
            onClicked: window.go(window.summaryIndex)
        }
        Button {
            visible: page.failed
            text: "Try again"
            icon.name: "view-refresh"
            highlighted: true
            onClicked: installer.startInstall()
        }
    }
}
