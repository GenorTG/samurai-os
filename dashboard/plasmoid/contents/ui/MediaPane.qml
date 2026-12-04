/*
Media pane: whatever is playing over MPRIS, with transport controls.

Reads `code/media.sh status` on a timer and shells back into the same script for
play/pause, next and previous. Artwork is shown when the player publishes a local file
or a file:// URL; remote artwork is skipped rather than prefetched.
*/
import QtQuick
import QtQuick.Controls
import QtQuick.Controls as Controls
import QtQuick.Layouts
import org.kde.kirigami as Kirigami
import org.kde.plasma.plasma5support as P5Support

ColumnLayout {
    id: root
    spacing: Kirigami.Units.smallSpacing

    property string player: ""
    property string title: ""
    property string artist: ""
    property string album: ""
    property string art: ""
    property string state: "Stopped"
    readonly property bool playing: state === "Playing"
    readonly property bool hasSession: player !== "" && state !== "Stopped"

    readonly property string scriptPath: Qt.resolvedUrl("../code/media.sh").toString().replace(/^file:\/\//, "")

    P5Support.DataSource {
        id: poll
        engine: "executable"
        interval: 3000
        connectedSources: ["sh " + JSON.stringify(root.scriptPath) + " status"]
        onNewData: (source, data) => {
            const lines = (data["stdout"] || "").trim().split("\n")
            let seen = {}
            for (let n = 0; n < lines.length; n++) {
                const line = lines[n]
                const sp = line.indexOf(" ")
                if (sp < 0)
                    continue
                const key = line.slice(0, sp)
                const val = line.slice(sp + 1)
                seen[key] = true
                switch (key) {
                case "player": root.player = val; break
                case "title":  root.title = val; break
                case "artist": root.artist = val; break
                case "album":  root.album = val; break
                case "art":    root.art = val; break
                case "state":  root.state = val; break
                }
            }
            if (!seen["state"]) { root.state = "Stopped"; root.player = "" }
        }
    }

    P5Support.DataSource {
        id: ctl
        engine: "executable"
        onNewData: (source, data) => { }
    }

    function send(action) {
        ctl.connectSource("sh " + JSON.stringify(root.scriptPath) + " " + action)
        poll.connectSource("sh " + JSON.stringify(root.scriptPath) + " status")
    }

    Item {
        Layout.fillWidth: true
        Layout.fillHeight: true

        RowLayout {
            anchors.fill: parent
            spacing: Kirigami.Units.largeSpacing
            visible: root.hasSession

            Rectangle {
                Layout.preferredWidth: 96
                Layout.preferredHeight: 96
                radius: 8
                color: "#0e1016"
                border.width: 1
                border.color: "#242836"
                clip: true

                Image {
                    id: cover
                    anchors.fill: parent
                    anchors.margins: 1
                    fillMode: Image.PreserveAspectCrop
                    asynchronous: true
                    visible: status === Image.Ready
                    source: {
                        if (root.art === "")
                            return ""
                        if (root.art.indexOf("file://") === 0)
                            return root.art
                        if (root.art.indexOf("/") === 0)
                            return "file://" + root.art
                        return ""
                    }
                }
                Controls.Label {
                    anchors.centerIn: parent
                    visible: cover.status !== Image.Ready
                    text: "\u266A"
                    color: "#5b6279"
                    font.pixelSize: 34
                }
            }

            ColumnLayout {
                Layout.fillWidth: true
                Layout.fillHeight: true
                spacing: 2

                Controls.Label {
                    Layout.fillWidth: true
                    text: root.title !== "" ? root.title : "Nothing playing"
                    color: "#e9eaf0"
                    font.pixelSize: 13
                    font.bold: true
                    elide: Text.ElideRight
                }
                Controls.Label {
                    Layout.fillWidth: true
                    text: root.artist
                    color: "#b9bfd0"
                    font.pixelSize: 11
                    elide: Text.ElideRight
                    visible: text !== ""
                }
                Controls.Label {
                    Layout.fillWidth: true
                    text: root.album
                    color: "#9aa2ba"
                    font.pixelSize: 10
                    elide: Text.ElideRight
                    visible: text !== ""
                }
                Item { Layout.fillHeight: true }

                RowLayout {
                    spacing: Kirigami.Units.smallSpacing
                    Controls.ToolButton {
                        implicitWidth: 30
                        implicitHeight: 30
                        text: "\u23EE"
                        font.pixelSize: 13
                        ToolTip.visible: hovered
                        ToolTip.text: "Previous"
                        onClicked: root.send("prev")
                    }
                    Controls.ToolButton {
                        implicitWidth: 36
                        implicitHeight: 36
                        text: root.playing ? "\u23F8" : "\u25B6"
                        font.pixelSize: 15
                        ToolTip.visible: hovered
                        ToolTip.text: root.playing ? "Pause" : "Play"
                        onClicked: root.send("playpause")
                    }
                    Controls.ToolButton {
                        implicitWidth: 30
                        implicitHeight: 30
                        text: "\u23ED"
                        font.pixelSize: 13
                        ToolTip.visible: hovered
                        ToolTip.text: "Next"
                        onClicked: root.send("next")
                    }
                    Item { Layout.fillWidth: true }
                    Controls.Label {
                        text: root.player
                        color: "#7d859c"
                        font.pixelSize: 9
                        elide: Text.ElideRight
                    }
                }
            }
        }

        ColumnLayout {
            anchors.centerIn: parent
            spacing: 10
            visible: !root.hasSession

            Rectangle {
                Layout.alignment: Qt.AlignHCenter
                width: 66
                height: 66
                radius: 33
                color: "#111419"
                border.width: 1
                border.color: "#242838"
                Controls.Label {
                    anchors.centerIn: parent
                    text: "\u266A"
                    color: "#3f4658"
                    font.pixelSize: 26
                }
            }
            Controls.Label {
                Layout.alignment: Qt.AlignHCenter
                text: "Nothing playing"
                color: "#eef0f6"
                font.pixelSize: 13
                font.weight: Font.DemiBold
            }
            Controls.Label {
                Layout.alignment: Qt.AlignHCenter
                text: "Start something in any player and it appears here"
                color: "#7d8496"
                font.pixelSize: 10
            }
        }
    }
}
