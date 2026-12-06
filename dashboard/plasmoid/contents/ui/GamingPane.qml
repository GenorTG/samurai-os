/*
SPDX-FileCopyrightText: 2026 Samurai OS contributors
SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

Gaming: get from the desktop into a game in one click, with the machine set up for it.

  left    Continue playing -- the last game played, its cover, one Play button
  middle  the library as covers (Steam on every library drive, Heroic's Epic/GOG
          installs), recent first; click a cover to play
  right   Game mode (performance profile + GameMode + no sleep or screen lock, one
          switch), the FPS overlay, live GPU/CPU load and temperature, and the launchers

Everything comes from code/gaming.sh; nothing here is a placeholder. Controls draw their
own colours: inside the containment the Qt palette is black (see DesktopPalette).
*/
import QtQuick
import QtQuick.Controls as Controls
import QtQuick.Layouts
import org.kde.kirigami as Kirigami
import org.kde.plasma.plasma5support as P5Support

Item {
    id: root
    clip: true

    DesktopPalette { id: pal }

    property var games: []
    property var tools: ({})
    property bool modeOn: false
    property bool overlayOn: false
    property bool overlayLive: false
    property bool steamRunning: false
    property string power: ""
    property var stats: ({})
    property string note: ""
    property bool loaded: false

    readonly property var hero: games.length > 0 ? games[0] : null
    readonly property string sh: Qt.resolvedUrl("../code/gaming.sh").toString().replace(/^file:\/\//, "")

    function run(args, after) {
        runner.connectSource("sh " + JSON.stringify(root.sh) + " " + args)
        if (after) settle.restart()
    }
    function play(g) {
        root.run("play " + g.source + " " + g.id)
        root.note = "Starting " + g.name + "…"
        noteTimer.restart()
    }
    function ago(epoch) {
        if (!epoch || epoch <= 0) return "never played"
        const d = Math.floor((Date.now() / 1000 - epoch) / 86400)
        return d <= 0 ? "played today" : d === 1 ? "played yesterday" : "played " + d + " days ago"
    }
    function parseKv(text) {
        const out = {}
        const lines = (text || "").split("\n")
        for (let i = 0; i < lines.length; i++) {
            const at = lines[i].indexOf("|")
            if (at > 0) out[lines[i].slice(0, at)] = lines[i].slice(at + 1).trim()
        }
        return out
    }

    P5Support.DataSource {
        id: runner
        engine: "executable"
        onNewData: (source, data) => disconnectSource(source)
    }
    Timer { id: settle; interval: 900; onTriggered: { if (!daemon.live) statusIo.connectSource(statusIo.cmd) } }
    Timer { id: noteTimer; interval: 4000; onTriggered: root.note = "" }

    P5Support.DataSource {
        id: statusIo
        readonly property string cmd: "sh " + JSON.stringify(root.sh) + " status"
        engine: "executable"
        interval: 5000
        connectedSources: daemon.settled && !daemon.live ? [cmd] : []
        onNewData: (source, data) => {
            const kv = root.parseKv(data["stdout"])
            root.tools = kv
            root.modeOn = kv.mode === "on"
            root.overlayOn = kv.overlay === "on"
            root.overlayLive = kv.overlay_live === "yes"
            root.steamRunning = kv.steam_running === "yes"
            root.power = kv.power || ""
        }
    }
    // live GPU/CPU figures come from samurai-desktopd when it runs (no nvidia-smi fork
    // per widget, and a sleeping dGPU is reported as asleep instead of being woken)
    DesktopState {
        id: daemon
        interval: 1500
        onSnapshotChanged: {
            const m = daemon.metrics
            if (!m || !daemon.live)
                return
            const st = {}
            if (m.gpu && m.gpu.state !== "none") {
                st.gpu = m.gpu.name
                if (m.gpu.state === "suspended") st.gpu_util = "off"
                if (m.gpu.util !== null) st.gpu_util = m.gpu.util
                if (m.gpu.temp !== null) st.gpu_temp = m.gpu.temp
                if (m.gpu.vram_used !== null) st.vram_used = m.gpu.vram_used
                if (m.gpu.vram_total !== null) st.vram_total = m.gpu.vram_total
            }
            if (m.cpu_temp !== null) st.cpu_temp = m.cpu_temp
            root.stats = st
            const g = daemon.snapshot.gaming
            if (g && g.tools) {
                const kv = { mode: g.mode ? "on" : "off", overlay: g.overlay ? "on" : "off",
                             overlay_live: g.overlay_live ? "yes" : "no",
                             steam_running: g.steam_running ? "yes" : "no", power: g.power }
                for (const t in g.tools)
                    kv[t] = g.tools[t] ? "yes" : "no"
                root.tools = kv
                root.modeOn = g.mode
                root.overlayOn = g.overlay
                root.overlayLive = g.overlay_live
                root.steamRunning = g.steam_running
                root.power = g.power
            }
        }
    }

    P5Support.DataSource {
        id: statsIo
        engine: "executable"
        interval: 3000
        connectedSources: daemon.settled && !daemon.live ? ["sh " + JSON.stringify(root.sh) + " stats"] : []
        onNewData: (source, data) => root.stats = root.parseKv(data["stdout"])
    }
    P5Support.DataSource {
        id: gamesIo
        engine: "executable"
        interval: 60000
        connectedSources: ["sh " + JSON.stringify(root.sh) + " games"]
        onNewData: (source, data) => {
            const found = []
            const lines = (data["stdout"] || "").split("\n")
            for (let i = 0; i < lines.length; i++) {
                const f = lines[i].split("|")
                if (f.length < 6 || f[1] === "") continue
                found.push({ source: f[0], id: f[1], name: f[2], size: Number(f[3]) || 0,
                             played: Number(f[4]) || 0, cover: f[5] })
            }
            root.games = found
            root.loaded = true
        }
    }

    // ------------------------------------------------------------ building blocks
    component Cover: Rectangle {
        id: cv
        property var game
        property bool big: false
        radius: 8
        clip: true
        color: pal.surfaceHi
        border.width: 1
        border.color: coverMouse.containsMouse ? pal.accent : pal.line
        Image {
            id: art
            anchors.fill: parent
            anchors.margins: 1
            source: cv.game && cv.game.cover ? "file://" + cv.game.cover : ""
            fillMode: Image.PreserveAspectCrop
            asynchronous: true
            visible: status === Image.Ready
        }
        Controls.Label {
            // no art cached yet: the title is the cover
            visible: art.status !== Image.Ready
            anchors.fill: parent
            anchors.margins: 8
            text: cv.game ? cv.game.name : ""
            color: pal.text
            font.pixelSize: cv.big ? 14 : 11
            font.bold: true
            wrapMode: Text.WordWrap
            horizontalAlignment: Text.AlignHCenter
            verticalAlignment: Text.AlignVCenter
        }
        Rectangle {
            anchors.fill: parent
            radius: parent.radius
            color: Qt.rgba(0, 0, 0, coverMouse.containsMouse ? 0.45 : 0)
            Rectangle {
                anchors.centerIn: parent
                visible: coverMouse.containsMouse
                width: 38; height: 38; radius: 19
                color: pal.accent
                Controls.Label {
                    anchors.centerIn: parent
                    anchors.horizontalCenterOffset: 2
                    text: "▶"
                    color: pal.textOnAccent
                    font.pixelSize: 15
                }
            }
        }
        MouseArea {
            id: coverMouse
            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onClicked: if (cv.game) root.play(cv.game)
        }
        Controls.ToolTip.visible: coverMouse.containsMouse && !cv.big
        Controls.ToolTip.text: cv.game ? cv.game.name + " — " + root.ago(cv.game.played) : ""
    }

    component Toggle: Rectangle {
        id: tg
        property string title
        property string detail
        property bool on: false
        property bool available: true
        signal toggled()
        implicitHeight: 33
        radius: 8
        color: tg.on ? pal.alpha(pal.accent, 0.18) : (tgMouse.containsMouse ? pal.surfaceHi : "transparent")
        border.width: 1
        border.color: tg.on ? pal.accent : pal.line
        opacity: tg.available ? 1 : 0.45
        RowLayout {
            anchors.fill: parent
            anchors.leftMargin: 10
            anchors.rightMargin: 10
            spacing: 8
            ColumnLayout {
                Layout.fillWidth: true
                spacing: 0
                Controls.Label { text: tg.title; color: pal.text; font.pixelSize: 11; font.bold: true }
                Controls.Label {
                    Layout.fillWidth: true
                    text: tg.detail; color: pal.dim; font.pixelSize: 9; elide: Text.ElideRight
                }
            }
            Rectangle {     // the switch
                implicitWidth: 34; implicitHeight: 18; radius: 9
                color: tg.on ? pal.accent : pal.alpha(pal.text, 0.18)
                Rectangle {
                    width: 14; height: 14; radius: 7
                    y: 2; x: tg.on ? parent.width - width - 2 : 2
                    color: tg.on ? pal.textOnAccent : pal.text
                    Behavior on x { NumberAnimation { duration: 120 } }
                }
            }
        }
        MouseArea {
            id: tgMouse
            anchors.fill: parent
            hoverEnabled: true
            enabled: tg.available
            onClicked: tg.toggled()
        }
    }

    component Pill: Rectangle {
        id: pl
        property string text
        property string iconName
        property bool shown: true
        signal clicked()
        visible: shown
        implicitHeight: 24
        implicitWidth: plRow.implicitWidth + 18
        radius: 7
        color: plMouse.pressed ? pal.alpha(pal.accent, 0.3) : plMouse.containsMouse ? pal.surfaceHi : "transparent"
        border.width: 1
        border.color: plMouse.containsMouse ? pal.accent : pal.line
        RowLayout {
            id: plRow
            anchors.centerIn: parent
            spacing: 5
            Kirigami.Icon { implicitWidth: 14; implicitHeight: 14; source: pl.iconName; visible: pl.iconName !== "" }
            Controls.Label { text: pl.text; color: pal.text; font.pixelSize: 11 }
        }
        MouseArea { id: plMouse; anchors.fill: parent; hoverEnabled: true; onClicked: pl.clicked() }
    }

    // ------------------------------------------------------------------- layout
    RowLayout {
        anchors.fill: parent
        spacing: 12

        // ---- continue playing
        Item {
            Layout.fillHeight: true
            Layout.preferredWidth: Math.min(root.width * 0.34, 340)
            Layout.minimumWidth: 200

            RowLayout {
                anchors.fill: parent
                spacing: 10
                visible: root.hero !== null

                Cover {
                    Layout.fillHeight: true
                    Layout.preferredWidth: height * 2 / 3
                    game: root.hero
                    big: true
                }
                ColumnLayout {
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    spacing: 3
                    Controls.Label { text: "CONTINUE PLAYING"; color: pal.faint; font.pixelSize: 8; font.letterSpacing: 1 }
                    Controls.Label {
                        Layout.fillWidth: true
                        text: root.hero ? root.hero.name : ""
                        color: pal.text; font.pixelSize: 16; font.bold: true
                        wrapMode: Text.WordWrap; maximumLineCount: 2; elide: Text.ElideRight
                    }
                    Controls.Label {
                        text: root.hero ? root.ago(root.hero.played) + (root.hero.size > 0 ? "  ·  " + root.hero.size.toFixed(1) + " GB" : "") : ""
                        color: pal.dim; font.pixelSize: 10
                    }
                    Item { Layout.fillHeight: true }
                    Rectangle {
                        Layout.fillWidth: true
                        implicitHeight: 38
                        radius: 9
                        color: playMouse.pressed ? Qt.darker(pal.accent, 1.2) : playMouse.containsMouse ? Qt.lighter(pal.accent, 1.12) : pal.accent
                        Controls.Label {
                            anchors.centerIn: parent
                            text: "▶  Play"
                            color: pal.textOnAccent
                            font.pixelSize: 14
                            font.bold: true
                        }
                        MouseArea { id: playMouse; anchors.fill: parent; hoverEnabled: true; onClicked: root.play(root.hero) }
                    }
                    Controls.Label {
                        visible: root.note !== ""
                        text: root.note; color: pal.accent; font.pixelSize: 10
                    }
                }
            }

            // empty library: say so, and offer the way to fill it
            ColumnLayout {
                anchors.centerIn: parent
                width: parent.width - 20
                visible: root.hero === null
                spacing: 8
                Controls.Label {
                    Layout.fillWidth: true
                    text: root.loaded ? "No games installed yet" : "Reading your libraries…"
                    color: pal.text; font.pixelSize: 15; font.bold: true
                    horizontalAlignment: Text.AlignHCenter
                }
                Controls.Label {
                    Layout.fillWidth: true
                    text: "Games installed with Steam (any library drive) or Heroic (Epic, GOG) show up here, newest played first."
                    color: pal.dim; font.pixelSize: 10; wrapMode: Text.WordWrap
                    horizontalAlignment: Text.AlignHCenter
                }
                RowLayout {
                    Layout.alignment: Qt.AlignHCenter
                    spacing: 8
                    Pill { text: "Steam store"; iconName: "steam"; shown: root.tools.steam === "yes"; onClicked: root.run("store") }
                    Pill { text: "Heroic"; iconName: "com.heroicgameslauncher.hgl"; shown: root.tools.heroic === "yes"; onClicked: root.run("heroic") }
                }
            }
        }

        Rectangle { Layout.fillHeight: true; implicitWidth: 1; color: pal.line }

        // ---- library
        ColumnLayout {
            Layout.fillWidth: true
            Layout.fillHeight: true
            spacing: 4
            RowLayout {
                Layout.fillWidth: true
                Controls.Label { text: "LIBRARY"; color: pal.faint; font.pixelSize: 8; font.letterSpacing: 1 }
                Controls.Label {
                    text: root.games.length > 0 ? root.games.length + (root.games.length === 12 ? "+ games" : " games") : ""
                    color: pal.faint; font.pixelSize: 8
                }
                Item { Layout.fillWidth: true }
            }
            ListView {
                id: shelf
                Layout.fillWidth: true
                Layout.fillHeight: true
                orientation: ListView.Horizontal
                spacing: 8
                clip: true
                model: root.games.slice(1)
                boundsBehavior: Flickable.StopAtBounds
                Controls.ScrollBar.horizontal: Controls.ScrollBar { policy: Controls.ScrollBar.AsNeeded }
                delegate: Cover {
                    required property var modelData
                    height: shelf.height - 10
                    width: height * 2 / 3
                    game: modelData
                }
                Controls.Label {
                    anchors.centerIn: parent
                    visible: shelf.count === 0
                    width: parent.width - 20
                    text: root.games.length === 1 ? "One game installed — it is on the left." : "Installed games appear here."
                    color: pal.faint; font.pixelSize: 10
                    horizontalAlignment: Text.AlignHCenter
                    wrapMode: Text.WordWrap
                }
                WheelHandler {
                    onWheel: (event) => shelf.flick(event.angleDelta.y * 8, 0)
                }
            }
        }

        Rectangle { Layout.fillHeight: true; implicitWidth: 1; color: pal.line }

        // ---- setup and live state
        ColumnLayout {
            Layout.fillHeight: true
            Layout.preferredWidth: 300
            Layout.maximumWidth: 320
            spacing: 3

            Toggle {
                Layout.fillWidth: true
                title: "Game mode"
                detail: root.modeOn
                        ? (root.power === "performance" ? "Performance · GameMode · no sleep" : "GameMode on · no sleep · profile: " + root.power)
                        : "Performance profile, GameMode, no sleep or lock"
                on: root.modeOn
                onToggled: root.run("mode " + (root.modeOn ? "off" : "on"), true)
            }
            Toggle {
                Layout.fillWidth: true
                title: "FPS overlay"
                available: root.tools.mangohud === "yes"
                detail: root.tools.mangohud !== "yes" ? "MangoHud is not installed"
                      : !root.overlayOn ? "MangoHud in games started from Steam"
                      : !root.steamRunning || root.overlayLive ? "On for Steam games"
                      : "Restart Steam to apply"
                on: root.overlayOn
                onToggled: root.run("overlay " + (root.overlayOn ? "off" : "on"), true)
            }
            Pill {
                Layout.fillWidth: true
                shown: root.overlayOn && root.steamRunning && !root.overlayLive
                text: "Restart Steam now"
                iconName: "view-refresh"
                onClicked: root.run("restart-steam", true)
            }

            // live load: what a player glances at before and after a session
            RowLayout {
                Layout.fillWidth: true
                spacing: 6
                Repeater {
                    model: [
                        { k: root.stats.gpu ? root.stats.gpu.replace("NVIDIA GeForce ", "") : "GPU", v: root.stats.gpu_util !== undefined ? root.stats.gpu_util + (root.stats.gpu_util === "off" ? "" : "%") : "—",
                          t: root.stats.gpu_temp !== undefined ? root.stats.gpu_temp + "°" : "" },
                        { k: "VRAM", v: root.stats.vram_used !== undefined ? (root.stats.vram_used / 1024).toFixed(1) + "G" : "—",
                          t: root.stats.vram_total !== undefined ? "/" + Math.round(root.stats.vram_total / 1024) + "G" : "" },
                        { k: "CPU", v: root.stats.cpu_temp !== undefined ? root.stats.cpu_temp + "°" : "—", t: "" }
                    ]
                    delegate: Rectangle {
                        required property var modelData
                        Layout.fillWidth: true
                        implicitHeight: 27
                        radius: 7
                        color: pal.alpha(pal.text, 0.04)
                        border.width: 1
                        border.color: pal.line
                        Column {
                            anchors.centerIn: parent
                            Controls.Label { anchors.horizontalCenter: parent.horizontalCenter; text: modelData.k; color: pal.faint; font.pixelSize: 7 }
                            Controls.Label {
                                anchors.horizontalCenter: parent.horizontalCenter
                                text: modelData.v + (modelData.t ? " " + modelData.t : "")
                                color: pal.text; font.pixelSize: 11; font.bold: true
                            }
                        }
                    }
                }
            }
            Item { Layout.fillHeight: true; Layout.minimumHeight: 0 }
            GridLayout {
                Layout.fillWidth: true
                columns: 2
                rowSpacing: 3
                columnSpacing: 4
                Pill { Layout.fillWidth: true; text: "Steam"; iconName: "steam"; shown: root.tools.steam === "yes"; onClicked: root.run("steam", true) }
                Pill { Layout.fillWidth: true; text: "Big Picture"; iconName: "input-gaming"; shown: root.tools.steam === "yes"; onClicked: root.run("bigpicture", true) }
                Pill { Layout.fillWidth: true; text: "Heroic"; iconName: "com.heroicgameslauncher.hgl"; shown: root.tools.heroic === "yes"; onClicked: root.run("heroic") }
                Pill { Layout.fillWidth: true; text: "Proton"; iconName: "system-software-update"; shown: root.tools["protonup-qt"] === "yes"; onClicked: root.run("protonup") }
            }
        }
    }
}
