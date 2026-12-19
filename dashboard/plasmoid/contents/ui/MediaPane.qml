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

    DesktopPalette { id: pal }

    property string player: ""
    property string title: ""
    property string artist: ""
    property string album: ""
    property string art: ""
    property string playState: "Stopped"
    property int pos: 0
    property int len: 0
    readonly property bool playing: root.playState === "Playing"
    readonly property bool hasSession: root.player !== "" && root.playState !== "Stopped"

    readonly property string scriptPath: Qt.resolvedUrl("../code/media.sh").toString().replace(/^file:\/\//, "")

    P5Support.DataSource {
        id: poll
        engine: "executable"
        interval: 3000
        // only without samurai-desktopd (up to eight playerctl calls per refresh)
        connectedSources: root.visible && daemon.settled && !daemon.live ? ["sh " + JSON.stringify(root.scriptPath) + " status"] : []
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
                case "state":  root.playState = val; break
                case "pos":    root.pos = parseInt(val) || 0; break
                case "len":    root.len = parseInt(val) || 0; break
                }
            }
            if (!seen["state"]) { root.playState = "Stopped"; root.player = ""; root.pos = 0; root.len = 0 }
        }
    }

    DesktopState {
        id: daemon
        awake: root.visible
        interval: 1000
        onSnapshotChanged: {
            const m = daemon.snapshot ? daemon.snapshot.media : null
            if (!m || !daemon.live)
                return
            root.player = m.player
            root.title = m.title
            root.artist = m.artist
            root.album = m.album
            root.art = m.art
            root.playState = m.state || "Stopped"
            root.pos = m.pos || 0
            root.len = m.len || 0
        }
    }

    P5Support.DataSource {
        id: ctl
        engine: "executable"
        onNewData: (source, data) => disconnectSource(source)  // one-shot: a source left connected never runs the same command again
    }

    function fmt(seconds) {
        const s = Math.max(0, seconds)
        const m = Math.floor(s / 60)
        return m + ":" + String(s % 60).padStart(2, "0")
    }

    function send(action) {
        ctl.connectSource("sh " + JSON.stringify(root.scriptPath) + " " + action)
        if (!daemon.live)
            poll.connectSource("sh " + JSON.stringify(root.scriptPath) + " status")
    }

    Item {
        id: stage
        Layout.fillWidth: true
        Layout.fillHeight: true
        // one composition that scales with the room: at full screen the cover stayed 96 px
        // at the left with the controls pinned to the corners (QA 2026-12-06)
        readonly property real artSize: Math.max(72, Math.min(320, Math.min(height - 8, width * 0.35)))
        readonly property real k: artSize / 96

        RowLayout {
            anchors.centerIn: parent
            width: Math.min(parent.width, stage.artSize * 3.4)
            height: stage.artSize
            spacing: Kirigami.Units.largeSpacing * Math.max(1, stage.k)
            visible: root.hasSession

            Rectangle {
                Layout.preferredWidth: stage.artSize
                Layout.preferredHeight: stage.artSize
                radius: pal.r(8)
                color: pal.sunken
                border.width: 1
                border.color: pal.line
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
                    color: pal.faint
                    font.pixelSize: pal.fw(34) * stage.k
                }
            }

            ColumnLayout {
                Layout.fillWidth: true
                Layout.fillHeight: true
                spacing: 2

                Controls.Label {
                    Layout.fillWidth: true
                    text: root.title !== "" ? root.title
                          : root.hasSession ? root.player
                          : "Nothing playing"
                    color: pal.text
                    font.pixelSize: Math.round(pal.fw(11) * Math.max(1, stage.k * 0.8))
                    font.bold: true
                    elide: Text.ElideRight
                }
                Controls.Label {
                    Layout.fillWidth: true
                    text: root.artist
                    color: pal.dim
                    font.pixelSize: Math.round(pal.fw(10) * Math.max(1, stage.k * 0.75))
                    elide: Text.ElideRight
                    visible: text !== ""
                }
                Controls.Label {
                    Layout.fillWidth: true
                    text: root.album
                    color: pal.dim
                    font.pixelSize: pal.fw(10)
                    elide: Text.ElideRight
                    visible: text !== ""
                }
                Item { Layout.fillHeight: true }

                // position: a bare bar and two times. Seeking needs a click target that a
                // quarter-screen widget can offer, so the bar itself is the target.
                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: 2
                    visible: root.len > 0

                    Rectangle {
                        Layout.fillWidth: true
                        implicitHeight: 4
                        radius: 2
                        color: pal.line

                        Rectangle {
                            width: parent.width * Math.min(1, root.len > 0 ? root.pos / root.len : 0)
                            height: parent.height
                            radius: pal.r(2)
                            color: pal.accent
                        }

                        MouseArea {
                            anchors.fill: parent
                            anchors.topMargin: -6
                            anchors.bottomMargin: -6
                            onClicked: (mouse) => {
                                if (root.len <= 0)
                                    return
                                const seconds = Math.round(root.len * (mouse.x / width))
                                ctl.connectSource("sh " + JSON.stringify(root.scriptPath) + " seek " + seconds)
                            }
                        }
                    }
                    RowLayout {
                        Layout.fillWidth: true
                        Controls.Label {
                            text: root.fmt(root.pos)
                            color: pal.faint
                            font.pixelSize: pal.fw(9)
                        }
                        Item { Layout.fillWidth: true }
                        Controls.Label {
                            text: root.fmt(root.len)
                            color: pal.faint
                            font.pixelSize: pal.fw(9)
                        }
                    }
                }

                RowLayout {
                    spacing: Kirigami.Units.smallSpacing
                    Controls.ToolButton {
                        implicitWidth: pal.gw(30) * Math.max(1, stage.k * 0.6)
                        implicitHeight: implicitWidth
                        text: "\u23EE"
                        font.pixelSize: pal.fw(13) * Math.max(1, stage.k * 0.6)
                        Tip { shown: parent.hovered; text: "Previous" }
                        onClicked: root.send("prev")
                    }
                    Controls.ToolButton {
                        implicitWidth: pal.gw(36) * Math.max(1, stage.k * 0.6)
                        implicitHeight: implicitWidth
                        text: root.playing ? "\u23F8" : "\u25B6"
                        font.pixelSize: pal.fw(15) * Math.max(1, stage.k * 0.6)
                        Tip { shown: parent.hovered; text: root.playing ? "Pause" : "Play" }
                        onClicked: root.send("playpause")
                    }
                    Controls.ToolButton {
                        implicitWidth: pal.gw(30) * Math.max(1, stage.k * 0.6)
                        implicitHeight: implicitWidth
                        text: "\u23ED"
                        font.pixelSize: pal.fw(13) * Math.max(1, stage.k * 0.6)
                        Tip { shown: parent.hovered; text: "Next" }
                        onClicked: root.send("next")
                    }
                    Item { Layout.fillWidth: true }
                    Controls.Label {
                        text: root.player
                        color: pal.faint
                        font.pixelSize: pal.fw(9)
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
                width: pal.gw(66)
                height: pal.gw(66)
                radius: height / 2
                color: pal.sunken
                border.width: 1
                border.color: pal.line
                Controls.Label {
                    anchors.centerIn: parent
                    text: "\u266A"
                    color: pal.faint
                    font.pixelSize: pal.fw(26)
                }
            }
            Controls.Label {
                Layout.alignment: Qt.AlignHCenter
                text: "Nothing playing"
                color: pal.text
                font.pixelSize: pal.fw(13)
                font.weight: Font.DemiBold
            }
            Controls.Label {
                Layout.alignment: Qt.AlignHCenter
                text: "Start something in any player and it appears here"
                color: pal.dim
                font.pixelSize: pal.fw(10)
            }
        }
    }
}
