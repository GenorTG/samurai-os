/*
SPDX-FileCopyrightText: 2026 Samurai OS contributors
SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

Gaming: what is installed, what was played last, and how to launch it.

Steam libraries are read from Steam itself (code/gaming.sh), so games on a second
drive appear here too. The two switches choose gamemoderun and MangoHud for the
launch; neither is faked — if the tool is missing the switch is disabled.
*/
import QtQuick
import QtQuick.Controls
import QtQuick.Controls as Controls
import QtQuick.Layouts
import org.kde.kirigami as Kirigami
import org.kde.plasma.plasma5support as P5Support

ColumnLayout {
    id: root
    spacing: 8

    DesktopPalette { id: pal }

    property var games: []
    property bool gameMode: false
    property bool mangohud: false
    property string power: ""
    property bool haveGamemode: false
    property bool haveMangohud: false
    property bool steamRunning: false
    property string note: ""

    readonly property string gamingSh: Qt.resolvedUrl("../code/gaming.sh").toString().replace(/^file:\/\//, "")

    function refreshGames() {
        gamesIo.connectSource("sh " + JSON.stringify(root.gamingSh) + " games")
    }

    function launch(appid) {
        runner.connectSource("sh " + JSON.stringify(root.gamingSh) + " launch " + appid
                             + " " + (root.gameMode ? "1" : "0")
                             + " " + (root.mangohud ? "1" : "0"))
        root.note = "Starting…"
        startTimer.restart()
    }

    function boost(on) {
        runner.connectSource("sh " + JSON.stringify(root.gamingSh) + " boost " + (on ? "on" : "off"))
    }

    P5Support.DataSource {
        id: probe
        engine: "executable"
        interval: 10000
        connectedSources: ["sh " + JSON.stringify(root.gamingSh) + " status"]
        onNewData: (source, data) => {
            const lines = (data["stdout"] || "").split("\n")
            for (let i = 0; i < lines.length; i++) {
                const at = lines[i].indexOf("|")
                if (at < 1) continue
                const key = lines[i].slice(0, at)
                const value = lines[i].slice(at + 1).trim()
                if (key === "gamemode") root.haveGamemode = value === "yes"
                else if (key === "mangohud") root.haveMangohud = value === "yes"
                else if (key === "steam_running") root.steamRunning = value === "yes"
                else if (key === "power") root.power = value
            }
        }
    }

    P5Support.DataSource {
        id: gamesIo
        engine: "executable"
        onNewData: (source, data) => {
            const lines = (data["stdout"] || "").split("\n")
            const found = []
            for (let i = 0; i < lines.length; i++) {
                const f = lines[i].split("|")
                if (f.length < 3 || f[0] === "") continue
                found.push({ appid: f[0], name: f[1], size: Number(f[2]) || 0 })
            }
            root.games = found
        }
    }

    P5Support.DataSource {
        id: runner
        engine: "executable"
        onNewData: (source, data) => { }
    }

    Timer { id: startTimer; interval: 2500; onTriggered: root.note = "" }

    Component.onCompleted: root.refreshGames()

    // ------------------------------------------------------------ game mode row
    RowLayout {
        Layout.fillWidth: true
        spacing: 6

        Rectangle {
            implicitHeight: 24
            implicitWidth: modeLabel.implicitWidth + 18
            radius: 12
            color: pal.alpha(root.power === "performance" ? pal.neutral : pal.surfaceHi, 0.35)
            border.width: 1
            border.color: root.power === "performance" ? pal.neutral : pal.line

            Controls.Label {
                id: modeLabel
                anchors.centerIn: parent
                text: root.power === "" ? "power unknown"
                      : root.power === "performance" ? "Performance" : root.power
                color: pal.text
                font.pixelSize: 9
                font.weight: Font.DemiBold
            }

            MouseArea {
                id: powerMouse
                anchors.fill: parent
                hoverEnabled: true
                onClicked: root.boost(root.power !== "performance")
            }
            Controls.ToolTip.visible: powerMouse.containsMouse
            Controls.ToolTip.text: "Click to switch the power profile"
        }

        Item { Layout.fillWidth: true }

        Controls.Button {
            implicitHeight: 24
            font.pixelSize: 9
            text: "Big Picture"
            enabled: root.games.length > 0 || root.steamRunning
            onClicked: runner.connectSource("sh " + JSON.stringify(root.gamingSh) + " bigpicture")
        }
        Controls.ToolButton {
            implicitWidth: 24
            implicitHeight: 24
            icon.name: "view-refresh"
            icon.width: 12
            icon.height: 12
            onClicked: root.refreshGames()
        }
    }

    RowLayout {
        Layout.fillWidth: true
        spacing: 6

        Controls.CheckBox {
            text: "GameMode"
            font.pixelSize: 9
            enabled: root.haveGamemode
            checked: root.gameMode && root.haveGamemode
            onToggled: root.gameMode = checked
        }
        Controls.CheckBox {
            text: "MangoHud"
            font.pixelSize: 9
            enabled: root.haveMangohud
            checked: root.mangohud && root.haveMangohud
            onToggled: root.mangohud = checked
        }
        Item { Layout.fillWidth: true }
        Controls.Label {
            visible: !root.haveGamemode
            text: "gamemode not installed"
            color: pal.faint
            font.pixelSize: 8
        }
    }

    // ----------------------------------------------------------------- games
    Controls.ScrollView {
        Layout.fillWidth: true
        Layout.fillHeight: true
        clip: true
        visible: root.games.length > 0

        ListView {
            model: root.games
            clip: true
            spacing: 3
            boundsBehavior: Flickable.StopAtBounds

            delegate: Rectangle {
                id: row
                required property var modelData
                width: ListView.view.width
                height: 38
                radius: 8
                color: hover.containsMouse ? pal.surfaceHi : "transparent"

                RowLayout {
                    anchors.fill: parent
                    anchors.leftMargin: 8
                    anchors.rightMargin: 4
                    spacing: 8

                    Kirigami.Icon {
                        implicitWidth: 18
                        implicitHeight: 18
                        source: "applications-games"
                    }
                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: 0
                        Controls.Label {
                            Layout.fillWidth: true
                            text: row.modelData.name
                            color: pal.text
                            font.pixelSize: 11
                            elide: Text.ElideRight
                        }
                        Controls.Label {
                            text: row.modelData.size + " GiB"
                            color: pal.faint
                            font.pixelSize: 8
                        }
                    }
                    Controls.Button {
                        implicitHeight: 24
                        font.pixelSize: 9
                        text: "Play"
                        onClicked: root.launch(row.modelData.appid)
                    }
                }

                MouseArea {
                    id: hover
                    anchors.fill: parent
                    hoverEnabled: true
                    acceptedButtons: Qt.NoButton
                }
            }
        }
    }

    ColumnLayout {
        Layout.fillWidth: true
        Layout.fillHeight: true
        visible: root.games.length === 0
        spacing: 4
        Item { Layout.fillHeight: true }
        Controls.Label {
            Layout.alignment: Qt.AlignHCenter
            text: root.steamRunning ? "No games in your Steam library yet" : "No Steam library found"
            color: pal.dim
            font.pixelSize: 10
        }
        Controls.Button {
            Layout.alignment: Qt.AlignHCenter
            implicitHeight: 26
            font.pixelSize: 9
            text: "Open Steam"
            onClicked: runner.connectSource("sh " + JSON.stringify(root.gamingSh) + " steam")
        }
        Item { Layout.fillHeight: true }
    }

    Controls.Label {
        Layout.fillWidth: true
        visible: root.note !== ""
        text: root.note
        color: pal.positive
        font.pixelSize: 8
    }
}
