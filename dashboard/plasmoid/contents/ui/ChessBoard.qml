/*
SPDX-FileCopyrightText: 2026 Samurai OS contributors
SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

The Chess pane's board: drawing and input only. Rules live in samurai-chess; the board
gets the position (fen), the legal moves per square and the marks to draw, and emits
moveRequested(uci). Drag or click-to-move, legal-move dots, last move / check
highlights, hint arrow, right-click arrows and circles, premove, promotion picker,
classification badge on the last move's square.
*/
import QtQuick
import QtQuick.Controls as Controls

Item {
    id: board

    property string fen: "8/8/8/8/8/8/8/8 w - - 0 1"
    property var legal: ({})          // "e2" -> ["e2e4", ...]; empty = no input
    property bool flipped: false
    property string lastMove: ""      // uci
    property string checkSquare: ""
    property string hintMove: ""      // uci
    property string badgeClass: ""    // classification of lastMove
    property string premove: ""       // uci shown as queued
    property bool canPremove: false   // not our turn yet, but input allowed as premove
    property string myColor: "w"      // pieces the user may pick up ("w", "b", or "wb")
    property string piecesDir: Qt.resolvedUrl("../images/chess/cburnett/")
    property color light: "#f0d9b5"
    property color dark: "#b58863"

    readonly property ChessStyle cs: ChessStyle { }

    signal moveRequested(string uci)
    signal premoveRequested(string uci)
    signal premoveCleared()
    signal illegal()

    readonly property real sq: Math.floor(Math.min(width, height) / 8)
    readonly property var pieces: parseFen(fen)
    property string selected: ""
    property string dragFrom: ""
    property point dragPos: Qt.point(0, 0)
    property var userArrows: []       // [{from, to}] ; from === to = circle
    property string arrowStart: ""
    property string promoFrom: ""
    property string promoTo: ""
    property bool promoPre: false

    function parseFen(f) {
        const out = {}
        const rows = (f || "").split(" ")[0].split("/")
        for (let r = 0; r < 8 && r < rows.length; r++) {
            let file = 0
            for (const ch of rows[r]) {
                if (ch >= "1" && ch <= "8") { file += Number(ch); continue }
                out["abcdefgh"[file] + (8 - r)] = ch
                file++
            }
        }
        return out
    }
    function colOf(s) { const f = s.charCodeAt(0) - 97; return board.flipped ? 7 - f : f }
    function rowOf(s) { const r = Number(s[1]) - 1; return board.flipped ? r : 7 - r }
    function squareAt(x, y) {
        const c = Math.floor(x / board.sq), r = Math.floor(y / board.sq)
        if (c < 0 || c > 7 || r < 0 || r > 7) return ""
        const file = board.flipped ? 7 - c : c
        const rank = board.flipped ? r + 1 : 8 - r
        return "abcdefgh"[file] + rank
    }
    function centre(s) { return Qt.point((colOf(s) + 0.5) * board.sq, (rowOf(s) + 0.5) * board.sq) }
    function colorOf(p) { return p ? (p === p.toUpperCase() ? "w" : "b") : "" }
    function pieceUrl(p) { return board.piecesDir + (colorOf(p)) + p.toUpperCase() + ".svg" }
    function mine(s) { const p = board.pieces[s]; return !!p && board.myColor.indexOf(colorOf(p)) >= 0 }
    function targets(from) {
        const t = {}
        const list = board.legal[from] || []
        for (const u of list) t[u.slice(2, 4)] = true
        return t
    }
    readonly property var dots: board.selected !== "" ? targets(board.selected)
                              : board.dragFrom !== "" ? targets(board.dragFrom) : ({})

    // Pseudo-moves for premove: any destination; the backend checks legality when it plays.
    function attempt(from, to) {
        if (from === to || from === "" || to === "") return false
        const p = board.pieces[from]
        const promo = p && p.toUpperCase() === "P" && (to[1] === "8" || to[1] === "1")
        if (board.canPremove) {
            if (promo) { board.promoFrom = from; board.promoTo = to; board.promoPre = true; return true }
            board.premoveRequested(from + to)
            return true
        }
        const list = board.legal[from] || []
        const hit = list.filter((u) => u.slice(2, 4) === to)
        if (hit.length === 0) { board.illegal(); return false }
        if (hit.length > 1 || (promo && hit[0].length === 5)) {
            board.promoFrom = from; board.promoTo = to; board.promoPre = false
            return true
        }
        board.moveRequested(hit[0])
        return true
    }
    function canPick(s) {
        return board.mine(s) && (board.canPremove || (board.legal[s] || []).length > 0)
    }

    // ---- squares
    Repeater {
        model: 64
        Rectangle {
            required property int index
            readonly property int c: index % 8
            readonly property int r: Math.floor(index / 8)
            readonly property string name: board.squareAt((c + 0.5) * board.sq, (r + 0.5) * board.sq)
            x: c * board.sq; y: r * board.sq
            width: board.sq; height: board.sq
            color: (c + r) % 2 === 0 ? board.light : board.dark
            Rectangle {   // last move, selection, premove
                anchors.fill: parent
                readonly property bool last: board.lastMove.length >= 4
                    && (board.lastMove.slice(0, 2) === parent.name || board.lastMove.slice(2, 4) === parent.name)
                readonly property bool pre: board.premove.length >= 4
                    && (board.premove.slice(0, 2) === parent.name || board.premove.slice(2, 4) === parent.name)
                color: pre ? "#80d4573b" : (board.selected === parent.name ? "#8014551e"
                       : last ? "#66cdd26a" : "transparent")
            }
            Rectangle {   // check
                anchors.fill: parent
                visible: board.checkSquare === parent.name
                gradient: Gradient {
                    orientation: Gradient.Vertical
                    GradientStop { position: 0.0; color: "#00ff0000" }
                    GradientStop { position: 0.5; color: "#c0ff2020" }
                    GradientStop { position: 1.0; color: "#00ff0000" }
                }
                radius: width / 2
            }
            Text {   // coordinates on the edge squares
                visible: c === 0
                text: parent.name[1]
                font.pixelSize: Math.max(11, board.sq * 0.18); font.bold: true
                color: (c + r) % 2 === 0 ? board.dark : board.light
                x: 2; y: 1
            }
            Text {
                visible: r === 7
                text: parent.name[0]
                font.pixelSize: Math.max(11, board.sq * 0.18); font.bold: true
                color: (c + r) % 2 === 0 ? board.dark : board.light
                anchors.right: parent.right; anchors.bottom: parent.bottom
                anchors.rightMargin: 2
            }
        }
    }

    // ---- pieces
    Repeater {
        model: Object.keys(board.pieces)
        Image {
            required property string modelData
            readonly property bool dragging: board.dragFrom === modelData
            source: board.pieceUrl(board.pieces[modelData])
            sourceSize: Qt.size(board.sq * 2, board.sq * 2)
            width: board.sq; height: board.sq
            x: dragging ? board.dragPos.x - board.sq / 2 : board.colOf(modelData) * board.sq
            y: dragging ? board.dragPos.y - board.sq / 2 : board.rowOf(modelData) * board.sq
            z: dragging ? 10 : 1
            smooth: true
        }
    }

    // ---- legal-move dots
    Repeater {
        model: Object.keys(board.dots)
        Rectangle {
            required property string modelData
            readonly property bool capture: !!board.pieces[modelData]
            width: capture ? board.sq : board.sq * 0.32
            height: width
            radius: width / 2
            x: board.colOf(modelData) * board.sq + (board.sq - width) / 2
            y: board.rowOf(modelData) * board.sq + (board.sq - height) / 2
            color: capture ? "transparent" : "#40000000"
            border.width: capture ? board.sq * 0.08 : 0
            border.color: "#40000000"
            z: 2
        }
    }

    // ---- arrows: hint (green-blue), user (orange)
    Canvas {
        id: arrows
        anchors.fill: parent
        z: 5
        property var marks: board.userArrows
        property string hint: board.hintMove
        onMarksChanged: requestPaint()
        onHintChanged: requestPaint()
        onWidthChanged: requestPaint()
        Connections { target: board; function onFlippedChanged() { arrows.requestPaint() } }
        function arrow(ctx, from, to, color) {
            const a = board.centre(from), b = board.centre(to)
            ctx.strokeStyle = color; ctx.fillStyle = color
            if (from === to) {
                ctx.lineWidth = board.sq * 0.07
                ctx.beginPath(); ctx.arc(a.x, a.y, board.sq * 0.45, 0, Math.PI * 2); ctx.stroke()
                return
            }
            const ang = Math.atan2(b.y - a.y, b.x - a.x)
            const head = board.sq * 0.42
            const ex = b.x - Math.cos(ang) * head * 0.8, ey = b.y - Math.sin(ang) * head * 0.8
            ctx.lineWidth = board.sq * 0.18; ctx.lineCap = "butt"
            ctx.beginPath(); ctx.moveTo(a.x, a.y); ctx.lineTo(ex, ey); ctx.stroke()
            ctx.beginPath()
            ctx.moveTo(b.x, b.y)
            ctx.lineTo(b.x - head * Math.cos(ang - 0.5), b.y - head * Math.sin(ang - 0.5))
            ctx.lineTo(b.x - head * Math.cos(ang + 0.5), b.y - head * Math.sin(ang + 0.5))
            ctx.closePath(); ctx.fill()
        }
        onPaint: {
            const ctx = getContext("2d")
            ctx.reset()
            if (hint.length >= 4) arrow(ctx, hint.slice(0, 2), hint.slice(2, 4), "rgba(21,120,200,0.75)")
            for (const m of marks) arrow(ctx, m.from, m.to, "rgba(240,140,30,0.8)")
        }
    }

    // ---- classification badge (chess.com style) on the moved-to square
    Rectangle {
        visible: board.badgeClass !== "" && board.lastMove.length >= 4
        readonly property string at: board.lastMove.slice(2, 4)
        width: Math.max(14, board.sq * 0.36); height: width; radius: width / 2
        x: at ? (board.colOf(at) + 1) * board.sq - width * 0.7 : 0
        y: at ? board.rowOf(at) * board.sq - width * 0.3 : 0
        z: 8
        color: board.cs.classColor(board.badgeClass)
        border.color: "white"; border.width: 1.5
        Text {
            anchors.centerIn: parent
            text: board.cs.classGlyph(board.badgeClass)
            color: "white"; font.bold: true; font.pixelSize: parent.width * 0.55
        }
    }

    // ---- input
    MouseArea {
        anchors.fill: parent
        z: 20
        acceptedButtons: Qt.LeftButton | Qt.RightButton
        enabled: board.promoFrom === ""
        property string pressed: ""
        onPressed: (m) => {
            const s = board.squareAt(m.x, m.y)
            if (m.button === Qt.RightButton) {
                board.arrowStart = s
                if (board.premove !== "") board.premoveCleared()
                board.selected = ""
                return
            }
            board.userArrows = []
            if (board.selected !== "" && s !== board.selected && !board.canPick(s)) {
                board.attempt(board.selected, s)
                board.selected = ""
                return
            }
            if (board.canPick(s)) {
                pressed = s
                board.dragFrom = s
                board.dragPos = Qt.point(m.x, m.y)
            } else {
                board.selected = ""
            }
        }
        onPositionChanged: (m) => { if (board.dragFrom !== "") board.dragPos = Qt.point(m.x, m.y) }
        onReleased: (m) => {
            const s = board.squareAt(m.x, m.y)
            if (m.button === Qt.RightButton) {
                if (board.arrowStart !== "" && s !== "") {
                    const next = board.userArrows.filter((a) => !(a.from === board.arrowStart && a.to === s))
                    if (next.length === board.userArrows.length) next.push({ from: board.arrowStart, to: s })
                    board.userArrows = next
                }
                board.arrowStart = ""
                return
            }
            const from = board.dragFrom
            board.dragFrom = ""
            if (from === "") return
            if (s === from) {   // a click: select (second click on it deselects)
                board.selected = board.selected === from ? "" : from
                return
            }
            board.selected = ""
            board.attempt(from, s)
        }
    }

    // ---- promotion picker
    Rectangle {
        anchors.fill: parent
        visible: board.promoFrom !== ""
        color: "#99000000"
        z: 30
        MouseArea { anchors.fill: parent; onClicked: board.promoFrom = "" }
        Column {
            readonly property string sqn: board.promoTo
            x: sqn ? board.colOf(sqn) * board.sq : 0
            y: sqn ? (board.rowOf(sqn) < 4 ? board.rowOf(sqn) * board.sq : (board.rowOf(sqn) - 3) * board.sq) : 0
            Repeater {
                model: ["q", "n", "r", "b"]
                Rectangle {
                    required property string modelData
                    objectName: "promo-" + modelData
                    width: board.sq; height: board.sq
                    radius: board.sq / 2
                    color: hov.hovered ? "#ffffff" : "#e0e0e0"
                    HoverHandler { id: hov }
                    Image {
                        anchors.fill: parent; anchors.margins: board.sq * 0.06
                        sourceSize: Qt.size(board.sq * 2, board.sq * 2)
                        readonly property string side: board.promoTo[1] === "8" ? "w" : "b"
                        source: board.piecesDir + side + parent.modelData.toUpperCase() + ".svg"
                    }
                    MouseArea {
                        anchors.fill: parent
                        onClicked: {
                            const u = board.promoFrom + board.promoTo + parent.modelData
                            const pre = board.promoPre
                            board.promoFrom = ""
                            if (pre) board.premoveRequested(u)
                            else board.moveRequested(u)
                        }
                    }
                }
            }
        }
    }
}
