/*
SPDX-FileCopyrightText: 2026 Samurai OS contributors
SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

Chess pane. UI only: rules, Stockfish, bots, clocks, classification, review and the
saved game live in samurai-chess (chess/ in the repository).

Transport: a loopback WebSocket. samurai-chess writes $XDG_RUNTIME_DIR/samurai-chess/
endpoint.json {port, token} (0600); the pane reads it with XMLHttpRequest and connects;
every message carries the token. The backend pushes a full state after each change
(moves, bot replies, live eval every 250 ms), so a move is one WebSocket message and
nothing is spawned per move. The desktopd pattern (state file + `ctl` per action) would
cost a process per click and polling latency for the bot's reply and the eval bar.
When no server answers, the pane runs `systemctl --user start samurai-chess` once.
*/
import QtQuick
import QtQuick.Window
import QtQuick.Controls as Controls
import QtQuick.Layouts
import QtWebSockets
import org.kde.plasma.plasma5support as P5Support
import "../code/tag.js" as Tag

Item {
    id: root
    focus: true

    DesktopPalette { id: pal }
    ChessStyle { id: cs }

    property var st: null                 // last state from the backend
    property bool connected: false
    property string token: ""
    property string runtimeDir: ""
    property int startTries: 0
    property real recvAt: 0
    property real now: Date.now()
    property bool flipped: false
    property int cursor: -1               // viewed position (0..n); -1 = live
    property string premove: ""
    property bool sounds: true
    property bool showReview: false
    property string notice: ""
    property string dialog: ""            // "", "new", "pgn", "import"
    property string pgnText: ""
    property int prevPlies: -1
    property string prevResult: ""

    readonly property var plies: st ? st.plies : []
    readonly property int n: plies.length
    readonly property int pos: cursor < 0 ? n : Math.min(cursor, n)
    readonly property bool live: pos === n
    readonly property string viewFen: !st ? "8/8/8/8/8/8/8/8 w - - 0 1"
                                    : pos === 0 ? st.startFen : plies[pos - 1].fen
    readonly property bool vsBot: st && st.settings.mode === "bot"
    readonly property string mySide: !st ? "w" : (vsBot ? (st.settings.side === "black" ? "b" : "w") : st.turn)
    readonly property bool over: !!st && st.result !== "" && st.result !== "*"
    readonly property bool wide: width > height * 1.25

    // ------------------------------------------------------------- connection
    function send(obj) {
        if (!root.connected) return
        obj.token = root.token
        sock.sendTextMessage(JSON.stringify(obj))
    }

    WebSocket {
        id: sock
        active: false
        onStatusChanged: {
            if (sock.status === WebSocket.Open) {
                root.connected = true
                root.startTries = 0
                root.send({ cmd: "hello" })
            } else if (sock.status === WebSocket.Error || sock.status === WebSocket.Closed) {
                root.connected = false
                sock.active = false
                reconnect.start()
            }
        }
        onTextMessageReceived: (msg) => {
            let m
            try { m = JSON.parse(msg) } catch (e) { return }
            if (m.type === "state") root.applyState(m)
            else if (m.type === "pgn") { root.pgnText = m.pgn; pgnEdit.text = m.pgn; root.dialog = "pgn" }
            else if (m.type === "error") { root.notice = m.message; root.sound("illegal") }
        }
    }

    Timer { id: reconnect; interval: 700; onTriggered: root.findServer() }

    P5Support.DataSource {
        id: sh
        engine: "executable"
        onNewData: (source, data) => {
            disconnectSource(source)  // one-shot: a connected source never runs again
            if (source.indexOf("XDG_RUNTIME_DIR") >= 0) {
                root.runtimeDir = (data["stdout"] || "").trim()
                root.findServer()
            }
        }
    }

    function findServer() {
        if (root.runtimeDir === "" || root.connected) return
        const xhr = new XMLHttpRequest()
        xhr.onreadystatechange = function () {
            if (xhr.readyState !== XMLHttpRequest.DONE) return
            let ep = null
            try { ep = JSON.parse(xhr.responseText) } catch (e) { ep = null }
            // a stale endpoint (server gone) fails to connect and lands here again
            if (ep && ep.port && ep.token && root.startTries % 3 !== 2) {
                root.token = ep.token
                sock.url = "ws://127.0.0.1:" + ep.port
                sock.active = true
            } else {
                root.startServer()
            }
            root.startTries++
        }
        xhr.open("GET", "file://" + root.runtimeDir + "/samurai-chess/endpoint.json")
        xhr.send()
    }

    function startServer() {
        if (root.startTries > 12) { root.notice = "samurai-chess does not start"; return }
        sh.connectSource("systemctl --user start samurai-chess.service #" + Tag.next())
        reconnect.start()
    }

    Component.onCompleted: sh.connectSource("sh -c 'printf %s \"$XDG_RUNTIME_DIR\"' # XDG_RUNTIME_DIR")
    Component.onDestruction: sock.active = false

    // keep the connection alive and let the backend know the widget is open
    Timer { interval: 30000; repeat: true; running: root.connected; onTriggered: root.send({ cmd: "ping" }) }
    Timer { interval: 200; repeat: true; running: root.st && root.st.running; onTriggered: root.now = Date.now() }

    // ------------------------------------------------------------- state
    function applyState(m) {
        const grew = root.prevPlies >= 0 && m.plies.length === root.prevPlies + 1
        root.st = m
        root.recvAt = Date.now(); root.now = root.recvAt
        if (m.notice) root.notice = m.notice
        if (root.cursor >= 0 && root.cursor > m.plies.length) root.cursor = -1
        if (grew) {
            root.cursor = -1
            const p = m.plies[m.plies.length - 1]
            root.sound(p.check ? "check" : p.capture ? "capture" : "move")
        }
        const ended = (r) => r !== "" && r !== "*"
        if (ended(m.result) && !ended(root.prevResult) && root.prevPlies >= 0) {
            root.sound("end")
            root.showReview = true
        }
        root.prevPlies = m.plies.length
        root.prevResult = m.result
        // a queued premove fires as soon as it is our turn and it is legal
        if (root.premove !== "" && m.humanTurn) {
            const u = root.premove
            root.premove = ""
            const list = m.legal[u.slice(0, 2)] || []
            const hit = list.find((x) => x === u) || list.find((x) => x.slice(0, 4) === u.slice(0, 4) && u.length === 4 && x.length === 5 && x[4] === "q")
            if (hit) root.send({ cmd: "move", uci: hit })
        }
    }

    function sound(kind) { if (root.sounds && soundLoader.item) soundLoader.item.play(kind) }
    Loader { id: soundLoader; source: "ChessSounds.qml" }

    function clockOf(i) {
        if (!root.st) return 0
        let ms = root.st.clocks[i]
        if (root.st.running === (i === 0 ? "w" : "b")) ms -= (root.now - root.recvAt)
        return Math.max(0, ms)
    }
    function fmtClock(ms) {
        const s = Math.ceil(ms / 1000)
        if (ms < 10000) return (ms / 1000).toFixed(1)
        const h = Math.floor(s / 3600), mm = Math.floor(s % 3600 / 60), ss = s % 60
        return (h > 0 ? h + ":" + String(mm).padStart(2, "0") : mm) + ":" + String(ss).padStart(2, "0")
    }
    function evalText(e) {
        if (!e) return ""
        if (e.mate !== null && e.mate !== undefined) return (e.mate === 0 ? "#" : "M" + Math.abs(e.mate))
        return (e.cp > 0 ? "+" : "") + (e.cp / 100).toFixed(1)
    }
    // white's share of the bar, 0..1
    function evalShare(e) {
        if (!e) return 0.5
        if (e.mate !== null && e.mate !== undefined) return e.mate > 0 || (e.mate === 0 && root.st.turn === "b") ? 1 : 0
        return 1 / (1 + Math.exp(-0.004 * e.cp))
    }
    readonly property var viewEval: {
        if (!root.st) return null
        if (root.live) return root.st.eval
        const cp = root.st.graph[root.pos]
        return cp === null || cp === undefined ? null : { cp: cp, mate: null }
    }

    Keys.onLeftPressed: root.cursor = Math.max(0, root.pos - 1)
    Keys.onRightPressed: root.cursor = root.pos + 1 >= root.n ? -1 : root.pos + 1
    Keys.onUpPressed: root.cursor = 0
    Keys.onDownPressed: root.cursor = -1

    // ------------------------------------------------------------- pieces of UI
    component Btn: Rectangle {
        id: b
        property string label: ""
        property string tip: ""
        property bool on: false
        signal clicked()
        implicitWidth: Math.max(pal.gw(30), t.implicitWidth + pal.gw(14))
        implicitHeight: pal.gw(26)
        radius: pal.r(5)
        opacity: enabled ? 1 : 0.4
        color: b.on ? pal.accentSoft : (ma.containsMouse ? pal.surfaceHi : pal.surface)
        border.width: 1
        border.color: ma.containsMouse ? pal.lineHot : pal.line
        Text { id: t; anchors.centerIn: parent; text: b.label; color: pal.text; font.pixelSize: pal.fw(12) }
        MouseArea { id: ma; anchors.fill: parent; hoverEnabled: true; onClicked: b.clicked() }
        Tip { shown: ma.containsMouse && b.tip !== ""; text: b.tip }
    }

    component PlayerBar: RowLayout {
        id: pb
        property int side: 0           // 0 white, 1 black
        spacing: 6
        readonly property var caps: !root.st ? [] : (pb.side === 0 ? root.st.captured.byWhite : root.st.captured.byBlack)
        readonly property int diff: !root.st ? 0 : (pb.side === 0 ? root.st.material : -root.st.material)
        Rectangle { width: pal.gw(10); height: pal.gw(10); radius: pal.r(2); color: pb.side === 0 ? "#f4f4f4" : "#222"; border.color: pal.line }
        Text {
            text: root.st ? root.st.names[pb.side] : ""
            color: pal.text; font.pixelSize: pal.fw(12); font.bold: true
            elide: Text.ElideRight; Layout.maximumWidth: pal.gw(140)
        }
        Row {
            spacing: -4
            Repeater {
                model: pb.caps
                Image {
                    required property string modelData
                    width: pal.gw(16); height: pal.gw(16); sourceSize: Qt.size(32, 32)
                    source: Qt.resolvedUrl("../images/chess/cburnett/") + (pb.side === 0 ? "b" : "w") + modelData.toUpperCase() + ".svg"
                }
            }
        }
        Text { visible: pb.diff > 0; text: "+" + pb.diff; color: pal.dim; font.pixelSize: pal.fw(11) }
        Item { Layout.fillWidth: true }
        Text {
            visible: root.st && root.st.settings.base_min > 0
            text: root.fmtClock(root.clockOf(pb.side))
            readonly property bool ticking: root.st && root.st.running === (pb.side === 0 ? "w" : "b")
            color: ticking ? pal.textOnAccent : pal.text
            font.pixelSize: pal.fw(15); font.bold: true; font.family: "monospace"
            Rectangle {
                z: -1; anchors.fill: parent; anchors.margins: -4; radius: pal.r(4)
                color: parent.ticking ? (root.clockOf(pb.side) < 20000 ? pal.negative : pal.accent) : pal.sunken
            }
        }
    }

    // ------------------------------------------------------------- layout
    readonly property real panelW: root.wide ? Math.max(pal.gw(220), Math.min(pal.gw(340), root.width * 0.34)) : 0
    readonly property real barW: pal.gw(14)
    readonly property real boardSide: Math.max(80, Math.floor(Math.min(
        root.width - root.panelW - root.barW - (root.wide ? 18 : 6),
        root.height - (root.wide ? 0 : pal.gw(92)) - (root.wide ? 0 : 0)) / 8) * 8)

    Text {
        anchors.centerIn: parent
        visible: !root.st
        color: pal.dim; font.pixelSize: pal.fw(12)
        text: root.notice !== "" ? root.notice : "Starting chess…"
    }

    Row {
        id: main
        visible: !!root.st
        spacing: 6
        x: root.wide ? 0 : (root.width - width) / 2

        // eval bar
        Rectangle {
            id: bar
            width: root.barW; height: root.boardSide
            color: "#404040"; radius: pal.r(2); clip: true
            // the white half would melt into a light theme's paper without an outline
            Rectangle { anchors.fill: parent; z: 1; radius: parent.radius; color: "transparent"; border.width: pal.dark ? 0 : 1; border.color: pal.edge }
            readonly property real share: root.evalShare(root.viewEval)
            Rectangle {
                width: parent.width
                height: parent.height * bar.share
                y: root.flipped ? 0 : parent.height - height
                color: "#f0f0f0"
                Behavior on height { NumberAnimation { duration: 250 } }
            }
            Text {
                text: root.evalText(root.viewEval)
                rotation: 0
                font.pixelSize: pal.fw(8); font.bold: true
                anchors.horizontalCenter: parent.horizontalCenter
                readonly property bool whiteAhead: bar.share >= 0.5
                y: whiteAhead !== root.flipped ? parent.height - height - 2 : 2
                color: whiteAhead ? "#333" : "#eee"
            }
        }

        Column {
            spacing: 4
            PlayerBar { visible: !root.wide; side: root.flipped ? 0 : 1; width: root.boardSide }
            ChessBoard {
                id: board
                objectName: "chessBoard"
                width: root.boardSide; height: root.boardSide
                fen: root.viewFen
                flipped: root.flipped
                legal: root.live && root.st && root.st.humanTurn ? root.st.legal : ({})
                canPremove: root.live && root.vsBot && !root.over && root.st && !root.st.humanTurn
                myColor: root.mySide
                lastMove: root.pos > 0 ? root.plies[root.pos - 1].uci : ""
                badgeClass: root.pos > 0 && root.plies[root.pos - 1].class ? root.plies[root.pos - 1].class : ""
                checkSquare: root.live && root.st && root.st.check ? root.st.check : ""
                hintMove: root.live && root.st && root.st.hint ? root.st.hint : ""
                premove: root.premove
                onMoveRequested: (u) => { root.forceActiveFocus(); root.send({ cmd: "move", uci: u }) }
                onPremoveRequested: (u) => root.premove = u
                onPremoveCleared: root.premove = ""
                onIllegal: root.sound("illegal")
            }
            PlayerBar { visible: !root.wide; side: root.flipped ? 1 : 0; width: root.boardSide }
            Row {   // narrow layout: the essential controls under the board
                visible: !root.wide
                spacing: 6
                Btn { label: "↶"; tip: "Take back"; onClicked: root.send({ cmd: "undo" }) }
                Btn { label: "↷"; tip: "Redo"; enabled: root.st && root.st.canRedo; onClicked: root.send({ cmd: "redo" }) }
                Btn { label: "↕"; tip: "Flip board"; onClicked: root.flipped = !root.flipped }
                Btn { label: "Hint"; enabled: root.st && root.st.engine && !root.over; onClicked: root.send({ cmd: "hint" }) }
                Btn { label: "New"; onClicked: root.dialog = "new" }
                Btn { label: "⌂"; tip: "Resign"; enabled: !root.over; onClicked: root.send({ cmd: "resign" }) }
            }
        }

        // side panel
        ColumnLayout {
            visible: root.wide
            width: root.panelW
            height: root.boardSide
            spacing: 6

            PlayerBar { side: root.flipped ? 0 : 1; Layout.fillWidth: true }

            Rectangle {   // result / status line
                Layout.fillWidth: true
                implicitHeight: statusText.implicitHeight + pal.gw(8)
                radius: pal.r(4)
                color: pal.sunken
                Text {
                    id: statusText
                    anchors.fill: parent; anchors.margins: 4
                    wrapMode: Text.Wrap
                    color: pal.text; font.pixelSize: pal.fw(11)
                    text: !root.st ? "" : root.over ? root.st.result + " · " + root.st.termination
                        : root.st.botThinking ? root.st.names[root.st.turn === "w" ? 0 : 1] + " is thinking…"
                        : !root.st.engine ? "Stockfish is not installed: no bots, hints or review"
                        : (root.st.turn === "w" ? "White" : "Black") + " to move"
                          + (root.notice !== "" ? " · " + root.notice : "")
                }
            }

            // move list (or review)
            Rectangle {
                Layout.fillWidth: true
                Layout.fillHeight: true
                radius: pal.r(4)
                color: pal.sunken
                clip: true

                ListView {
                    id: moves
                    visible: !root.showReview
                    anchors.fill: parent; anchors.margins: 4
                    model: Math.ceil(root.n / 2)
                    boundsBehavior: Flickable.StopAtBounds
                    onCountChanged: positionViewAtEnd()
                    Controls.ScrollBar.vertical: SlimScrollBar { }
                    delegate: Row {
                        id: mrow
                        required property int index
                        height: pal.gw(20)
                        spacing: 4
                        Text { width: pal.gw(26); text: (mrow.index + 1) + "."; color: pal.dim; font.pixelSize: pal.fw(11); anchors.verticalCenter: parent.verticalCenter }
                        Repeater {
                            model: 2
                            Rectangle {
                                id: cell
                                required property int index
                                readonly property int ply: mrow.index * 2 + cell.index
                                readonly property var p: ply < root.n ? root.plies[ply] : null
                                visible: p !== null
                                width: (moves.width - 40) / 2; height: pal.gw(18); radius: pal.r(3)
                                color: root.pos === ply + 1 ? pal.accentSoft : (cma.containsMouse ? pal.surface : "transparent")
                                Row {
                                    anchors.verticalCenter: parent.verticalCenter
                                    x: 4; spacing: 4
                                    Rectangle {
                                        visible: cell.p && cell.p.class
                                        width: pal.gw(12); height: pal.gw(12); radius: height / 2
                                        anchors.verticalCenter: parent.verticalCenter
                                        color: cell.p && cell.p.class ? cs.classColor(cell.p.class) : "transparent"
                                        Text { anchors.centerIn: parent; text: cell.p && cell.p.class ? cs.classGlyph(cell.p.class) : ""; color: "white"; font.pixelSize: pal.fw(7); font.bold: true }
                                    }
                                    Text { text: cell.p ? cell.p.san : ""; color: pal.text; font.pixelSize: pal.fw(12) }
                                }
                                MouseArea { id: cma; anchors.fill: parent; hoverEnabled: true; onClicked: { root.cursor = cell.ply + 1 >= root.n ? -1 : cell.ply + 1; root.forceActiveFocus() } }
                            }
                        }
                    }
                }

                Flickable {
                    visible: root.showReview
                    anchors.fill: parent; anchors.margins: 6
                    contentHeight: rev.implicitHeight
                    clip: true
                    ColumnLayout {
                        id: rev
                        width: parent.width
                        spacing: 6
                        readonly property var r: root.st ? root.st.review : null
                        Text {
                            text: rev.r && rev.r.complete ? "Game review" : "Game review · analysing…"
                            color: pal.text; font.bold: true; font.pixelSize: pal.fw(13)
                        }
                        RowLayout {
                            Layout.fillWidth: true
                            Repeater {
                                model: 2
                                ColumnLayout {
                                    required property int index
                                    Layout.fillWidth: true
                                    Layout.preferredWidth: 1   // equal halves
                                    Text { text: root.st ? root.st.names[parent.index] : ""; color: pal.dim; font.pixelSize: pal.fw(11) }
                                    Text {
                                        objectName: "accuracy" + parent.index
                                        readonly property var a: rev.r ? rev.r.accuracy[parent.index] : null
                                        text: a === null || a === undefined ? "–" : a.toFixed(1)
                                        color: pal.text; font.pixelSize: pal.fw(22); font.bold: true
                                    }
                                }
                            }
                        }
                        Repeater {   // classification counts, white | black
                            model: cs.order
                            RowLayout {
                                required property string modelData
                                Layout.fillWidth: true
                                readonly property int w: rev.r && rev.r.counts[0][modelData] ? rev.r.counts[0][modelData] : 0
                                readonly property int b: rev.r && rev.r.counts[1][modelData] ? rev.r.counts[1][modelData] : 0
                                visible: w + b > 0
                                Text { text: parent.w; color: pal.text; font.pixelSize: pal.fw(11); Layout.preferredWidth: pal.gw(20) }
                                Rectangle { width: pal.gw(12); height: pal.gw(12); radius: height / 2; color: cs.classColor(parent.modelData)
                                    Text { anchors.centerIn: parent; text: cs.classGlyph(parent.parent.modelData); color: "white"; font.pixelSize: pal.fw(7); font.bold: true } }
                                Text { text: parent.modelData; color: pal.text; font.pixelSize: pal.fw(11); Layout.fillWidth: true }
                                Text { text: parent.b; color: pal.text; font.pixelSize: pal.fw(11) }
                            }
                        }
                        Text { text: "Key moments"; color: pal.dim; font.pixelSize: pal.fw(11); visible: rev.r && rev.r.moments.length > 0 }
                        Repeater {
                            model: rev.r ? rev.r.moments : []
                            Rectangle {
                                required property var modelData
                                Layout.fillWidth: true
                                implicitHeight: pal.gw(22); radius: pal.r(3)
                                color: kma.containsMouse ? pal.surface : "transparent"
                                Row {
                                    anchors.verticalCenter: parent.verticalCenter; x: 4; spacing: 6
                                    Rectangle { width: pal.gw(12); height: pal.gw(12); radius: height / 2; color: cs.classColor(modelData.class); anchors.verticalCenter: parent.verticalCenter }
                                    Text {
                                        text: (Math.floor(modelData.ply / 2) + 1) + (modelData.ply % 2 ? "…" : ". ") + modelData.san
                                              + "  " + modelData.class + (modelData.best && modelData.best !== modelData.san ? " (best " + modelData.best + ")" : "")
                                        color: pal.text; font.pixelSize: pal.fw(11)
                                    }
                                }
                                MouseArea { id: kma; anchors.fill: parent; hoverEnabled: true; onClicked: root.cursor = modelData.ply + 1 }
                            }
                        }
                    }
                }
            }

            // advantage graph
            Canvas {
                id: graph
                Layout.fillWidth: true
                implicitHeight: pal.gw(54)
                property var pts: root.st ? root.st.graph : []
                property int at: root.pos
                onPtsChanged: requestPaint()
                onAtChanged: requestPaint()
                onWidthChanged: requestPaint()
                onPaint: {
                    const ctx = getContext("2d"); ctx.reset()
                    const w = width, h = height, d = pts
                    ctx.fillStyle = "#3a3a3a"; ctx.fillRect(0, 0, w, h)
                    if (d.length < 2) return
                    const y = (cp) => h / 2 - h / 2 * (2 / (1 + Math.exp(-0.004 * (cp === null ? 0 : cp))) - 1)
                    const dx = w / (d.length - 1)
                    ctx.beginPath(); ctx.moveTo(0, h)
                    let last = 0
                    for (let i = 0; i < d.length; i++) { last = d[i] === null ? last : d[i]; ctx.lineTo(i * dx, y(last)) }
                    ctx.lineTo(w, h); ctx.closePath()
                    ctx.fillStyle = "#e8e8e8"; ctx.fill()
                    ctx.strokeStyle = "#888"; ctx.beginPath(); ctx.moveTo(0, h / 2); ctx.lineTo(w, h / 2); ctx.stroke()
                    ctx.strokeStyle = "#f06a4f"; ctx.lineWidth = 2
                    ctx.beginPath(); ctx.moveTo(at * dx, 0); ctx.lineTo(at * dx, h); ctx.stroke()
                }
                MouseArea {
                    anchors.fill: parent
                    onClicked: (m) => {
                        const i = Math.round(m.x / (graph.width / Math.max(1, graph.pts.length - 1)))
                        root.cursor = i >= root.n ? -1 : Math.max(0, i)
                    }
                }
            }

            // stepping
            RowLayout {
                Layout.fillWidth: true
                spacing: 6
                Btn { label: "⏮"; tip: "Start"; Layout.fillWidth: true; onClicked: root.cursor = 0 }
                Btn { label: "◀"; tip: "Back (←)"; Layout.fillWidth: true; onClicked: root.cursor = Math.max(0, root.pos - 1) }
                Btn { label: "▶"; tip: "Forward (→)"; Layout.fillWidth: true; onClicked: root.cursor = root.pos + 1 >= root.n ? -1 : root.pos + 1 }
                Btn { label: "⏭"; tip: "Live"; Layout.fillWidth: true; onClicked: root.cursor = -1 }
            }
            // game controls
            Flow {
                Layout.fillWidth: true
                spacing: 6
                Btn { objectName: "btnUndo"; label: "↶ Back"; tip: "Take back"; onClicked: root.send({ cmd: "undo" }) }
                Btn { label: "↷"; tip: "Redo"; enabled: root.st && root.st.canRedo; onClicked: root.send({ cmd: "redo" }) }
                Btn { objectName: "btnHint"; label: "Hint"; enabled: root.st && root.st.engine && !root.over && root.live; onClicked: root.send({ cmd: "hint" }) }
                Btn { label: "↕"; tip: "Flip board"; onClicked: root.flipped = !root.flipped }
                Btn { label: "½"; tip: "Offer a draw"; enabled: !root.over; onClicked: root.send({ cmd: "draw" }) }
                Btn { label: "⚐"; tip: "Resign"; enabled: !root.over; onClicked: root.send({ cmd: "resign" }) }
                Btn { objectName: "btnReview"; label: "Review"; on: root.showReview; onClicked: root.showReview = !root.showReview }
                Btn { objectName: "btnNew"; label: "New game"; onClicked: root.dialog = "new" }
                Btn { label: "PGN"; tip: "Export PGN"; onClicked: root.send({ cmd: "pgn" }) }
                Btn { label: "Import"; tip: "Paste a PGN or FEN"; onClicked: { root.pgnText = ""; pgnEdit.text = ""; root.dialog = "import"; Qt.callLater(() => { if (pgnEdit.Window.window) pgnEdit.Window.window.requestActivate(); pgnEdit.forceActiveFocus() }) } }
                Btn { label: root.sounds ? "♪" : "✕♪"; tip: "Sounds"; on: root.sounds; onClicked: root.sounds = !root.sounds }
            }

            PlayerBar { side: root.flipped ? 1 : 0; Layout.fillWidth: true }
        }
    }

    // ------------------------------------------------------------- dialogs
    Rectangle {
        anchors.fill: parent
        visible: root.dialog !== ""
        color: "#b0000000"
        z: 50
        MouseArea { anchors.fill: parent; onClicked: root.dialog = "" }

        Rectangle {
            id: dlg
            anchors.centerIn: parent
            width: Math.min(parent.width - 20, pal.gw(460))
            height: Math.min(parent.height - 20, dlgBody.implicitHeight + pal.gw(24))
            radius: pal.r(8)
            color: pal.bg
            border.color: pal.lineHot
            MouseArea { anchors.fill: parent }   // swallow clicks

            property string mode: "bot"
            property string bot: "kenji"
            property string side: "white"
            property var tc: [0, 0]
            property bool setup: false

            Flickable {
                anchors.fill: parent; anchors.margins: 12
                contentHeight: dlgBody.implicitHeight
                clip: true
                ColumnLayout {
                    id: dlgBody
                    width: parent.width
                    spacing: 8

                    // ---- new game
                    Text { visible: root.dialog === "new"; text: "New game"; color: pal.text; font.bold: true; font.pixelSize: pal.fw(14) }
                    RowLayout {
                        visible: root.dialog === "new"; spacing: 6
                        Btn { label: "vs Bot"; on: dlg.mode === "bot"; onClicked: dlg.mode = "bot" }
                        Btn { objectName: "btnPassPlay"; label: "Pass and play"; on: dlg.mode === "human"; onClicked: dlg.mode = "human" }
                    }
                    Flow {
                        visible: root.dialog === "new" && dlg.mode === "bot"
                        Layout.fillWidth: true; spacing: 6
                        Repeater {
                            model: root.st ? root.st.bots : []
                            Rectangle {
                                required property var modelData
                                objectName: "bot-" + modelData.id
                                width: (dlgBody.width - 6) / 2; height: pal.gw(44); radius: pal.r(6)
                                color: dlg.bot === modelData.id ? pal.accentSoft : (bma.containsMouse ? pal.surfaceHi : pal.surface)
                                border.color: dlg.bot === modelData.id ? pal.accent : pal.line
                                Column {
                                    anchors.fill: parent; anchors.margins: 5
                                    Text { text: modelData.name + "  ·  " + modelData.elo; color: pal.text; font.bold: true; font.pixelSize: pal.fw(12) }
                                    Text { text: modelData.style; color: pal.dim; font.pixelSize: pal.fw(10); width: parent.width; elide: Text.ElideRight }
                                }
                                MouseArea { id: bma; anchors.fill: parent; hoverEnabled: true; onClicked: dlg.bot = modelData.id }
                            }
                        }
                    }
                    RowLayout {
                        visible: root.dialog === "new" && dlg.mode === "bot"; spacing: 6
                        Text { text: "Play as"; color: pal.dim; font.pixelSize: pal.fw(11) }
                        Btn { label: "White"; on: dlg.side === "white"; onClicked: dlg.side = "white" }
                        Btn { label: "Black"; on: dlg.side === "black"; onClicked: dlg.side = "black" }
                        Btn { label: "Random"; on: dlg.side === "random"; onClicked: dlg.side = "random" }
                    }
                    Flow {
                        visible: root.dialog === "new"; Layout.fillWidth: true; spacing: 6
                        Text { text: "Time"; color: pal.dim; font.pixelSize: pal.fw(11); height: pal.gw(26); verticalAlignment: Text.AlignVCenter }
                        Repeater {
                            model: [[0, 0, "No clock"], [1, 0, "1"], [3, 2, "3|2"], [5, 0, "5"], [10, 0, "10"], [15, 10, "15|10"], [30, 0, "30"]]
                            Btn {
                                required property var modelData
                                label: modelData[2]
                                on: dlg.tc[0] === modelData[0] && dlg.tc[1] === modelData[1]
                                onClicked: dlg.tc = [modelData[0], modelData[1]]
                            }
                        }
                    }
                    RowLayout {
                        visible: root.dialog === "new"; spacing: 6
                        Btn { label: "Set up position (FEN)"; on: dlg.setup; onClicked: dlg.setup = !dlg.setup }
                    }
                    Rectangle {
                        visible: root.dialog === "new" && dlg.setup
                        Layout.fillWidth: true; implicitHeight: pal.gw(28); radius: pal.r(4); color: pal.sunken; border.color: pal.line
                        TextInput {
                            id: fenInput
                            anchors.fill: parent; anchors.margins: 6
                            color: pal.text; font.pixelSize: pal.fw(11); clip: true
                            selectByMouse: true
                            text: root.st ? root.st.fen : ""
                            // a click must activate the desktop window, or typing goes to
                            // KRunner while the field looks focused (QA 2026-12-07)
                            TapHandler { onTapped: { if (fenInput.Window.window) fenInput.Window.window.requestActivate(); fenInput.forceActiveFocus() } }
                        }
                    }
                    RowLayout {
                        visible: root.dialog === "new"; spacing: 6
                        Item { Layout.fillWidth: true }
                        Btn { label: "Cancel"; onClicked: root.dialog = "" }
                        Btn {
                            objectName: "btnStart"
                            label: "Start"; on: true
                            onClicked: {
                                root.send({ cmd: "new", mode: dlg.mode, bot: dlg.bot, side: dlg.side,
                                            base: dlg.tc[0], inc: dlg.tc[1], fen: dlg.setup ? fenInput.text : "" })
                                root.flipped = dlg.mode === "bot" && dlg.side === "black"
                                root.premove = ""; root.cursor = -1; root.showReview = false; root.prevResult = "*"
                                root.dialog = ""
                            }
                        }
                    }

                    // ---- PGN export / import
                    Text { visible: root.dialog === "pgn" || root.dialog === "import"; text: root.dialog === "pgn" ? "PGN" : "Import PGN or FEN"
                           color: pal.text; font.bold: true; font.pixelSize: pal.fw(14) }
                    Rectangle {
                        visible: root.dialog === "pgn" || root.dialog === "import"
                        Layout.fillWidth: true; implicitHeight: pal.gw(180); radius: pal.r(4); color: pal.sunken; border.color: pal.line
                        Flickable {
                            anchors.fill: parent; anchors.margins: 6; clip: true
                            contentHeight: pgnEdit.contentHeight
                            TextEdit {
                                id: pgnEdit
                                width: parent.width
                                // the whole box is the editor: empty, it was one line tall and a
                                // click lower in the box focused nothing (typing went to KRunner)
                                height: Math.max(contentHeight, parent.height)
                                wrapMode: TextEdit.Wrap
                                color: pal.text; font.pixelSize: pal.fw(11); font.family: "monospace"
                                selectByMouse: true
                                readOnly: root.dialog === "pgn"
                                text: root.pgnText
                                TapHandler { onTapped: { if (pgnEdit.Window.window) pgnEdit.Window.window.requestActivate(); pgnEdit.forceActiveFocus() } }
                                Component.onCompleted: if (root.dialog === "import") Qt.callLater(() => { if (pgnEdit.Window.window) pgnEdit.Window.window.requestActivate(); pgnEdit.forceActiveFocus() })
                            }
                        }
                    }
                    RowLayout {
                        visible: root.dialog === "pgn" || root.dialog === "import"; spacing: 6
                        Item { Layout.fillWidth: true }
                        Btn { visible: root.dialog === "pgn"; label: "Copy"; onClicked: { pgnEdit.selectAll(); pgnEdit.copy(); root.notice = "PGN copied" } }
                        Btn { visible: root.dialog === "import"; label: "Paste"; onClicked: pgnEdit.paste() }
                        Btn { label: "Close"; onClicked: root.dialog = "" }
                        Btn {
                            visible: root.dialog === "import"; label: "Import"; on: true
                            onClicked: { root.send({ cmd: "import", text: pgnEdit.text }); root.cursor = -1; root.dialog = "" }
                        }
                    }
                }
            }
        }
    }
}
