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
    // the profile as UPower reports it, the moment anything changes it
    LiveSwitch { id: powerState; what: "power"; onValueChanged: root.power = value }
    property var stats: ({})
    // ---- controllers, from samurai-desktopd (sysfs; no polling scripts)
    readonly property var ctrl: daemon.snapshot && daemon.snapshot.controllers ? daemon.snapshot.controllers : null
    property string testing: ""          // eventN under test
    property var testState: null
    P5Support.DataSource {
        id: padIo
        engine: "executable"
        onNewData: (source, data) => disconnectSource(source)
    }
    function padRun(args) {
        padIo.connectSource("sh -c " + JSON.stringify("PATH=\"$PATH:$HOME/.local/bin\" exec " + args))
    }
    function startTest(pad) {
        root.testing = pad.event
        root.testState = null
        root.padRun("samurai-desktopd ctl padtest " + pad.event)
        testTimer.start()
    }
    Timer {
        id: testTimer
        interval: 100
        repeat: true
        onTriggered: {
            const xhr = new XMLHttpRequest()
            xhr.onreadystatechange = function () {
                if (xhr.readyState !== XMLHttpRequest.DONE) return
                try {
                    const t = JSON.parse(xhr.responseText)
                    if (t.event !== root.testing) return
                    root.testState = t
                    if (t.done || t.error) { testTimer.stop(); if (t.done) root.testing = "" }
                } catch (e) { }
            }
            xhr.open("GET", "file://" + daemon.runtimeDir + "/samurai-desktop/pad_test.json")
            xhr.send()
        }
    }
    property string note: ""
    property bool loaded: false

    readonly property var hero: games.length > 0 ? games[0] : null
    readonly property string sh: Qt.resolvedUrl("../code/gaming.sh").toString().replace(/^file:\/\//, "")

    // ---- per-game launch wrappers, read from and written to Steam's LaunchOptions
    property var opts: ({})          // appid -> { gamemode, mangohud, gamescope }
    property string optsNote: ""
    P5Support.DataSource {
        id: optsIo
        engine: "executable"
        onNewData: (source, data) => {
            disconnectSource(source)
            const m = source.match(/ opts (get|set) (\d+)/)
            const out = (data["stdout"] || "").trim()
            if (m && out !== "") {
                const o = {}
                out.split(/\s+/).forEach((kv) => { const p = kv.split("="); o[p[0]] = p[0] === "proton" ? p[1] : p[1] === "1" })
                const next = Object.assign({}, root.opts); next[m[2]] = o; root.opts = next
            }
            const code = data["exit code"]
            root.optsNote = code === 4 ? "Close Steam to change launch options (Steam rewrites them on exit)"
                          : code && code !== 0 ? ((data["stderr"] || "").trim() || "could not change launch options") : ""
            if (root.optsNote !== "") noteTimer.restart()
        }
    }
    function loadOpts(g) {
        if (g && g.source === "steam" && root.opts[g.id] === undefined)
            optsIo.connectSource("sh " + JSON.stringify(root.sh) + " opts get " + g.id)
    }
    function setOpt(g, key, on) {
        optsIo.connectSource("sh " + JSON.stringify(root.sh) + " opts set " + g.id + " " + key + "=" + (on ? 1 : 0))
    }
    onHeroChanged: root.loadOpts(root.hero)

    // right-click a cover: play, or its launch wrappers (Steam games)
    property var menuGame: null
    readonly property var menuOpts: root.menuGame && root.opts[root.menuGame.id] ? root.opts[root.menuGame.id] : ({})
    SmartMenu {
        id: gameMenu
        Controls.MenuItem { text: root.menuGame ? "Play " + root.menuGame.name : "Play"; onTriggered: root.play(root.menuGame) }
        Controls.MenuItem {
            visible: root.menuGame && root.menuGame.source === "steam"
            height: visible ? implicitHeight : 0
            enabled: false
            text: "Proton: " + (root.menuOpts.proton === undefined ? "…"
                  : root.menuOpts.proton === "default" ? "Steam default" : root.menuOpts.proton.replace(/_/g, " "))
        }
        Controls.MenuSeparator { visible: root.menuGame && root.menuGame.source === "steam" }
        Controls.MenuItem {
            visible: root.menuGame && root.menuGame.source === "steam" && root.tools.gamemoderun === "yes"
            height: visible ? implicitHeight : 0
            text: "GameMode"; checkable: true; checked: root.menuOpts.gamemode === true
            onTriggered: root.setOpt(root.menuGame, "gamemode", checked)
        }
        Controls.MenuItem {
            visible: root.menuGame && root.menuGame.source === "steam" && root.tools.mangohud === "yes"
            height: visible ? implicitHeight : 0
            text: "MangoHud (FPS overlay)"; checkable: true; checked: root.menuOpts.mangohud === true
            onTriggered: root.setOpt(root.menuGame, "mangohud", checked)
        }
        Controls.MenuItem {
            visible: root.menuGame && root.menuGame.source === "steam" && root.tools.gamescope === "yes"
            height: visible ? implicitHeight : 0
            text: "Gamescope"; checkable: true; checked: root.menuOpts.gamescope === true
            onTriggered: root.setOpt(root.menuGame, "gamescope", checked)
        }
    }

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
    Timer { id: noteTimer; interval: 5000; onTriggered: { root.note = ""; root.optsNote = "" } }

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
            root.power = powerState.value || kv.power || ""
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
                root.power = powerState.value || g.power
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
        radius: pal.r(8)
        clip: true
        color: pal.surfaceHi
        border.width: 1
        border.color: coverMouse.containsMouse ? pal.accent : pal.line
        Image {
            id: art
            anchors.fill: parent
            anchors.margins: 1
            source: !cv.game || !cv.game.cover ? "" : cv.game.cover.startsWith("https://") ? cv.game.cover : "file://" + cv.game.cover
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
            font.pixelSize: pal.fw(cv.big ? 11 : 9)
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
                width: pal.gw(38); height: pal.gw(38); radius: height / 2
                color: pal.accent
                Controls.Label {
                    anchors.centerIn: parent
                    anchors.horizontalCenterOffset: 2
                    text: "▶"
                    color: pal.textOnAccent
                    font.pixelSize: pal.fw(15)
                }
            }
        }
        MouseArea {
            id: coverMouse
            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            acceptedButtons: Qt.LeftButton | Qt.RightButton
            onClicked: (mouse) => {
                if (!cv.game) return
                if (mouse.button === Qt.RightButton) {
                    root.loadOpts(cv.game)
                    root.menuGame = cv.game
                    gameMenu.popup()
                } else {
                    root.play(cv.game)
                }
            }
        }
        Tip { shown: coverMouse.containsMouse && !cv.big; text: cv.game ? cv.game.name + " — " + root.ago(cv.game.played) : "" }
    }

    component Toggle: Rectangle {
        id: tg
        property string title
        property string detail
        property bool on: false
        property bool available: true
        signal toggled()
        implicitHeight: pal.gw(33)
        radius: pal.r(8)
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
                Controls.Label { text: tg.title; color: pal.text; font.pixelSize: pal.fw(11); font.bold: true }
                Controls.Label {
                    Layout.fillWidth: true
                    text: tg.detail; color: pal.dim; font.pixelSize: pal.fw(9); elide: Text.ElideRight
                }
            }
            Rectangle {     // the switch
                implicitWidth: pal.gw(34); implicitHeight: pal.gw(18); radius: height / 2
                color: tg.on ? pal.accent : pal.alpha(pal.text, 0.18)
                Rectangle {
                    width: pal.gw(14); height: pal.gw(14); radius: height / 2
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
        implicitHeight: pal.gw(24)
        implicitWidth: plRow.implicitWidth + pal.gw(18)
        radius: pal.r(7)
        color: plMouse.pressed ? pal.alpha(pal.accent, 0.3) : plMouse.containsMouse ? pal.surfaceHi : "transparent"
        border.width: 1
        border.color: plMouse.containsMouse ? pal.accent : pal.line
        RowLayout {
            id: plRow
            anchors.centerIn: parent
            spacing: 5
            Kirigami.Icon { implicitWidth: pal.gw(14); implicitHeight: pal.gw(14); source: pl.iconName; visible: pl.iconName !== "" }
            Controls.Label { text: pl.text; color: pal.text; font.pixelSize: pal.fw(11) }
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
            Layout.preferredWidth: Math.min(root.width * 0.34, heroCoverH * 2 / 3 + 200)
            Layout.minimumWidth: pal.gw(200)
            // the cover keeps 2:3 and never grows past 330 px: at full screen it took its
            // width from the full height and spread over the library (QA 2026-12-06)
            readonly property real heroCoverH: Math.min(height, 330)

            RowLayout {
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.top: parent.top
                height: parent.heroCoverH
                spacing: 10
                visible: root.hero !== null

                Cover {
                    Layout.fillHeight: true
                    Layout.preferredWidth: height * 2 / 3
                    Layout.maximumWidth: height * 2 / 3
                    game: root.hero
                    big: true
                }
                ColumnLayout {
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    spacing: 3
                    Controls.Label { text: "CONTINUE PLAYING"; color: pal.faint; font.pixelSize: pal.fw(8); font.letterSpacing: 1 }
                    Controls.Label {
                        Layout.fillWidth: true
                        text: root.hero ? root.hero.name : ""
                        color: pal.text; font.pixelSize: pal.fw(16); font.bold: true
                        wrapMode: Text.WordWrap; maximumLineCount: 2; elide: Text.ElideRight
                    }
                    Controls.Label {
                        text: root.hero ? root.ago(root.hero.played) + (root.hero.size > 0 ? "  ·  " + root.hero.size.toFixed(1) + " GB" : "") : ""
                        color: pal.dim; font.pixelSize: pal.fw(10)
                    }
                    Item { Layout.fillHeight: true }
                    Rectangle {
                        Layout.fillWidth: true
                        implicitHeight: pal.gw(38)
                        radius: pal.r(9)
                        color: playMouse.pressed ? Qt.darker(pal.accent, 1.2) : playMouse.containsMouse ? Qt.lighter(pal.accent, 1.12) : pal.accent
                        Controls.Label {
                            anchors.centerIn: parent
                            text: "▶  Play"
                            color: pal.textOnAccent
                            font.pixelSize: pal.fw(14)
                            font.bold: true
                        }
                        MouseArea { id: playMouse; anchors.fill: parent; hoverEnabled: true; onClicked: root.play(root.hero) }
                    }
                    // launch wrappers for this game, remembered by Steam itself
                    Flow {
                        Layout.fillWidth: true
                        spacing: 4
                        visible: root.hero !== null && root.hero.source === "steam"
                        Repeater {
                            model: [ { k: "gamemode", t: "GameMode", a: root.tools.gamemoderun === "yes" },
                                     { k: "mangohud", t: "MangoHud", a: root.tools.mangohud === "yes" },
                                     { k: "gamescope", t: "Gamescope", a: root.tools.gamescope === "yes" } ]
                            delegate: Rectangle {
                                required property var modelData
                                readonly property bool on: root.hero && root.opts[root.hero.id] ? root.opts[root.hero.id][modelData.k] === true : false
                                visible: modelData.a
                                implicitHeight: pal.gw(22)
                                implicitWidth: chipLabel.implicitWidth + pal.gw(16)
                                radius: pal.r(6)
                                color: on ? pal.alpha(pal.accent, 0.2) : (chipMouse.containsMouse ? pal.surfaceHi : "transparent")
                                border.width: 1
                                border.color: on ? pal.accent : pal.line
                                Controls.Label {
                                    id: chipLabel
                                    anchors.centerIn: parent
                                    text: (parent.on ? "✓ " : "") + modelData.t
                                    color: pal.text; font.pixelSize: pal.fw(9)
                                }
                                MouseArea {
                                    id: chipMouse
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    onClicked: root.setOpt(root.hero, modelData.k, !parent.on)
                                }
                            }
                        }
                    }
                    Controls.Label {
                        visible: root.note !== "" || root.optsNote !== ""
                        Layout.fillWidth: true
                        wrapMode: Text.WordWrap
                        text: root.optsNote !== "" ? root.optsNote : root.note
                        color: pal.accent; font.pixelSize: pal.fw(10)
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
                    color: pal.text; font.pixelSize: pal.fw(15); font.bold: true
                    horizontalAlignment: Text.AlignHCenter
                }
                Controls.Label {
                    Layout.fillWidth: true
                    text: "Games installed with Steam (any library drive) or Heroic (Epic, GOG) show up here, newest played first."
                    color: pal.dim; font.pixelSize: pal.fw(10); wrapMode: Text.WordWrap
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
                Controls.Label { text: "LIBRARY"; color: pal.faint; font.pixelSize: pal.fw(8); font.letterSpacing: 1 }
                Controls.Label {
                    text: root.games.length > 0 ? root.games.length + (root.games.length === 12 ? "+ games" : " games") : ""
                    color: pal.faint; font.pixelSize: pal.fw(8)
                }
                Item { Layout.fillWidth: true }
            }
            // wraps into rows and scrolls down; covers never taller than 260 px
            GridView {
                id: shelf
                Layout.fillWidth: true
                Layout.fillHeight: true
                clip: true
                model: root.games.slice(1)
                boundsBehavior: Flickable.StopAtBounds
                readonly property real coverH: Math.max(110, Math.min(height - 10, 260))
                // only a grid that overflows takes the wheel; otherwise the desktop scrolls
                interactive: contentHeight > height + 1
                cellHeight: coverH + 8
                cellWidth: coverH * 2 / 3 + 8
                Controls.ScrollBar.vertical: SlimScrollBar { policy: Controls.ScrollBar.AsNeeded }
                delegate: Cover {
                    required property var modelData
                    height: shelf.coverH
                    width: shelf.coverH * 2 / 3
                    game: modelData
                }
                Controls.Label {
                    anchors.centerIn: parent
                    visible: shelf.count === 0
                    width: parent.width - 20
                    text: root.games.length === 1 ? "One game installed — it is on the left." : "Installed games appear here."
                    color: pal.faint; font.pixelSize: pal.fw(10)
                    horizontalAlignment: Text.AlignHCenter
                    wrapMode: Text.WordWrap
                }
            }
        }

        Rectangle { Layout.fillHeight: true; implicitWidth: 1; color: pal.line }

        // ---- setup and live state
        ColumnLayout {
            Layout.fillHeight: true
            Layout.preferredWidth: pal.gw(300)
            Layout.maximumWidth: pal.gw(320)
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
                        implicitHeight: pal.gw(27)
                        radius: pal.r(7)
                        color: pal.alpha(pal.text, 0.04)
                        border.width: 1
                        border.color: pal.line
                        Column {
                            anchors.centerIn: parent
                            Controls.Label { anchors.horizontalCenter: parent.horizontalCenter; text: modelData.k; color: pal.faint; font.pixelSize: pal.fw(7) }
                            Controls.Label {
                                anchors.horizontalCenter: parent.horizontalCenter
                                text: modelData.v + (modelData.t ? " " + modelData.t : "")
                                color: pal.text; font.pixelSize: pal.fw(11); font.bold: true
                            }
                        }
                    }
                }
            }
            // launchers right under the live figures: pinned to the bottom they were cut
            // off whenever the cell was short (QA 2026-12-06)
            GridLayout {
                Layout.topMargin: 4
                Layout.fillWidth: true
                columns: 2
                rowSpacing: 3
                columnSpacing: 4
                Pill { Layout.fillWidth: true; text: "Steam"; iconName: "steam"; shown: root.tools.steam === "yes"; onClicked: root.run("steam", true) }
                Pill { Layout.fillWidth: true; text: "Big Picture"; iconName: "input-gaming"; shown: root.tools.steam === "yes"; onClicked: root.run("bigpicture", true) }
                Pill { Layout.fillWidth: true; text: "Heroic"; iconName: "com.heroicgameslauncher.hgl"; shown: root.tools.heroic === "yes"; onClicked: root.run("heroic") }
                Pill { Layout.fillWidth: true; text: "Proton"; iconName: "system-software-update"; shown: root.tools["protonup-qt"] === "yes"; onClicked: root.run("protonup") }
                Pill { Layout.fillWidth: true; text: "Friends"; iconName: "im-user"; shown: root.tools.steam === "yes"; onClicked: root.run("friends") }
                Pill { Layout.fillWidth: true; Layout.columnSpan: root.tools["protonup-qt"] === "yes" ? 1 : 2; text: "Downloads"; iconName: "download"; shown: root.tools.steam === "yes"; onClicked: root.run("downloads") }
            }
            // ---- controllers
            ColumnLayout {
                Layout.fillWidth: true
                Layout.topMargin: 6
                spacing: 3
                visible: root.ctrl !== null
                RowLayout {
                    Layout.fillWidth: true
                    Controls.Label { text: "CONTROLLERS"; color: pal.faint; font.pixelSize: pal.fw(8); font.letterSpacing: 1 }
                    Item { Layout.fillWidth: true }
                    Pill {
                        text: "Pair"
                        iconName: "preferences-system-bluetooth"
                        shown: root.ctrl !== null && root.ctrl.bluetooth
                        onClicked: root.padRun("systemd-run --user --scope --collect --quiet bluedevil-wizard")
                    }
                }
                Controls.Label {
                    visible: root.ctrl !== null && root.ctrl.pads.length === 0
                    Layout.fillWidth: true
                    text: "No controller connected. Plug one in, or pair it over Bluetooth."
                    color: pal.dim; font.pixelSize: pal.fw(9); wrapMode: Text.WordWrap
                }
                Repeater {
                    model: root.ctrl ? root.ctrl.pads : []
                    delegate: Rectangle {
                        required property var modelData
                        Layout.fillWidth: true
                        implicitHeight: padCol.implicitHeight + pal.gw(10)
                        radius: pal.r(7)
                        color: pal.alpha(pal.text, 0.04)
                        border.width: 1
                        border.color: root.testing === modelData.event ? pal.accent : pal.line
                        ColumnLayout {
                            id: padCol
                            anchors.left: parent.left; anchors.right: parent.right
                            anchors.verticalCenter: parent.verticalCenter
                            anchors.leftMargin: 8; anchors.rightMargin: 8
                            spacing: 2
                            RowLayout {
                                Layout.fillWidth: true
                                Kirigami.Icon { source: "input-gaming"; implicitWidth: pal.gw(16); implicitHeight: pal.gw(16) }
                                ColumnLayout {
                                    Layout.fillWidth: true
                                    spacing: 0
                                    Controls.Label { Layout.fillWidth: true; text: modelData.name; color: pal.text; font.pixelSize: pal.fw(10); font.bold: true; elide: Text.ElideRight }
                                    Controls.Label {
                                        text: ({ usb: "USB", bluetooth: "Bluetooth", wireless: "Xbox Wireless Adapter", other: "connected" })[modelData.connection]
                                              + (modelData.battery !== null ? "  ·  " + modelData.battery + "%" + (modelData.charging ? " charging" : "") : "")
                                        color: pal.dim; font.pixelSize: pal.fw(9)
                                    }
                                }
                                Pill { text: root.testing === modelData.event ? "Testing…" : "Test"; onClicked: root.startTest(modelData) }
                            }
                            // live input: pressed buttons and stick/trigger values
                            Controls.Label {
                                visible: root.testing === modelData.event && root.testState !== null
                                Layout.fillWidth: true
                                wrapMode: Text.WordWrap
                                font.family: "monospace"; font.pixelSize: pal.fw(9); color: pal.text
                                text: {
                                    const t = root.testState
                                    if (!t) return ""
                                    if (t.error) return t.error
                                    const names = { 304: "A", 305: "B", 307: "X", 308: "Y", 310: "LB", 311: "RB", 314: "Back", 315: "Start", 316: "Guide", 317: "LS", 318: "RS" }
                                    const b = (t.buttons || []).map(c => names[c] || ("btn" + c)).join(" ")
                                    const ax = Object.keys(t.axes || {}).map(k => ({ 0: "LX", 1: "LY", 2: "LT", 3: "RX", 4: "RY", 5: "RT", 16: "DX", 17: "DY" })[k] + " " + t.axes[k]).join("  ")
                                    return "buttons: " + (b || "—") + "\n" + ax + "\n" + t.left + " s left"
                                }
                            }
                        }
                    }
                }
                // the adapter is plugged in but its driver is not installed: one click
                Pill {
                    Layout.fillWidth: true
                    shown: root.ctrl !== null && root.ctrl.dongle && !root.ctrl.xone
                    text: "Xbox Wireless Adapter found: install its driver"
                    iconName: "run-install"
                    onClicked: root.padRun("konsole -e samurai apps install xbox-wireless")
                }
                Pill {
                    Layout.fillWidth: true
                    shown: root.ctrl !== null && root.ctrl.bluetooth && !root.ctrl.xpadneo
                           && root.ctrl.pads.some(p => p.kind === "xbox" && p.connection === "bluetooth")
                    text: "Xbox pad over Bluetooth: install xpadneo (rumble, battery)"
                    iconName: "run-install"
                    onClicked: root.padRun("konsole -e samurai apps install xbox-bluetooth")
                }
            }
            Item { Layout.fillHeight: true; Layout.minimumHeight: 0 }
        }
    }
}
