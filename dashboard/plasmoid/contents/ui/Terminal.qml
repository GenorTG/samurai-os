/*
SPDX-FileCopyrightText: 2026 Samurai OS contributors
SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

A real terminal, not a command box.

A tmux session owns the pseudo-terminal and emulates it, so fish, ssh, vim and htop all
behave exactly as they do in Konsole. Every 150 ms the pane asks tmux for the finished
grid (`term.sh dump`) and paints it as rich text; keystrokes are handed straight back with
`tmux send-keys`. That keeps the terminal honest: no half-implemented escape parsing, no
lost full-screen applications.
*/
import QtQuick
import QtQuick.Controls
import QtQuick.Controls as Controls
import QtQuick.Layouts
import org.kde.kirigami as Kirigami
import org.kde.plasma.plasma5support as P5Support

import "../code/ansi.js" as Ansi

Item {
    id: root

    property string session: ""
    property string command: "fish"
    property bool active: false
    property int fontPx: 12
    property bool running: false

    property string screenHtml: ""
    property string debug: ""
    property int cursorX: 0
    property int cursorY: 0
    property int paneCols: 100
    property int paneRows: 30
    property bool cursorVisible: true
    property bool cursorBlink: true
    property bool started: false

    readonly property string scriptPath: Qt.resolvedUrl("../code/term.sh").toString().replace(/^file:\/\//, "")

    signal exited()

    focus: true

    // ------------------------------------------------------------------ metrics
    FontMetrics {
        id: metrics
        font: termFont
    }
    property font termFont: Qt.font({
        family: "monospace",
        pixelSize: root.fontPx,
        weight: Font.Normal
    })

    readonly property real charW: metrics.averageCharacterWidth > 0 ? metrics.averageCharacterWidth : 8
    readonly property real lineH: metrics.height > 0 ? metrics.height : 16
    readonly property int cols: Math.max(20, Math.floor(width / charW))
    readonly property int rows: Math.max(4, Math.floor(height / lineH))

    onColsChanged: root.resizeRemote()
    onRowsChanged: root.resizeRemote()
    onWidthChanged: if (root.active && !root.started) root.ensureStarted()
    onHeightChanged: if (root.active && !root.started) root.ensureStarted()
    onActiveChanged: {
        if (root.active) {
            root.ensureStarted()
            input.forceActiveFocus()
        }
    }
    Component.onCompleted: {
        if (root.active) {
            root.ensureStarted()
            input.forceActiveFocus()
        }
    }

    // ------------------------------------------------------------------- engine
    // tmux sessions and keystrokes go through one-shot shell commands; the *screen* is
    // streamed to a file by `term.sh stream` and read here over XHR. Reading a file is
    // free -- polling the Plasma executable engine at frame rate is not, because that
    // engine is one shared process for the whole desktop.
    readonly property string screenFile: "/tmp/samurai-term/" + root.session + ".screen"

    P5Support.DataSource {
        id: engine
        engine: "executable"
        onNewData: (source, data) => { }
    }

    function q(arg) {
        return JSON.stringify(arg)
    }

    function ensureStarted() {
        if (root.started || root.session === "" || root.width < 40 || root.height < 30)
            return
        root.started = true
        engine.connectSource("sh " + q(root.scriptPath) + " open " + root.session + " " +
                             root.cols + " " + root.rows + " " + root.command)
        engine.connectSource("sh -c " + q("setsid sh " + root.scriptPath + " stream " +
                                          root.session + " >/dev/null 2>&1 &"))
        root.resizeRemote()
    }

    function resizeRemote() {
        if (!root.started || root.session === "")
            return
        engine.connectSource("sh " + q(root.scriptPath) + " resize " + root.session + " " +
                             root.cols + " " + root.rows)
    }

    function refresh() {
        if (!root.active || !root.started)
            return
        const xhr = new XMLHttpRequest()
        try {
            xhr.open("GET", "file://" + root.screenFile, false)
            xhr.send()
        } catch (e) {
            root.debug = "xhr: " + e
            return
        }
        const body = xhr.responseText || ""
        root.debug = "st=" + xhr.status + " len=" + body.length
        if (body === "")
            return
        root.consume(body)
    }

    Timer {
        interval: 120
        repeat: true
        running: root.active && root.started
        onTriggered: root.refresh()
    }

    function consume(out) {
        if (out === "") {
            root.running = false
            return
        }
        root.running = true
        const newline = out.indexOf("\n")
        const header = newline < 0 ? out : out.slice(0, newline)
        const body = newline < 0 ? "" : out.slice(newline + 1)
        if (header.indexOf("@@") === 0) {
            const bits = header.slice(2).trim().split(/\s+/)
            root.cursorX = parseInt(bits[0]) || 0
            root.cursorY = parseInt(bits[1]) || 0
            root.cursorVisible = bits[2] !== "0"
        }
        root.screenHtml = Ansi.toHtml(body.replace(/\n$/, ""), "#cfd3e0", "#0b0d12")
    }

    function sendText(text) {
        if (text === "" || root.session === "")
            return
        engine.connectSource("sh " + q(root.scriptPath) + " send " + root.session + " " + text)
    }

    function sendKey(key) {
        if (root.session === "")
            return
        engine.connectSource("sh " + q(root.scriptPath) + " key " + root.session + " " + key)
    }

    function handleKey(event) {
        var mod = event.modifiers
        var ctrl = (mod & Qt.ControlModifier) !== 0
        var shift = (mod & Qt.ShiftModifier) !== 0

        // Ctrl+letter is a control key in every shell
        if (ctrl && !shift && event.key >= Qt.Key_A && event.key <= Qt.Key_Z) {
            root.sendKey("C-" + String.fromCharCode(event.key).toLowerCase())
            return true
        }
        switch (event.key) {
        case Qt.Key_Return:
        case Qt.Key_Enter:     root.sendKey("Enter"); return true
        case Qt.Key_Backspace: root.sendKey("BSpace"); return true
        case Qt.Key_Tab:       root.sendKey(shift ? "BTab" : "Tab"); return true
        case Qt.Key_Escape:    root.sendKey("Escape"); return true
        case Qt.Key_Delete:    root.sendKey("DC"); return true
        case Qt.Key_Insert:    root.sendKey("IC"); return true
        case Qt.Key_Home:      root.sendKey(ctrl ? "C-a" : "Home"); return true
        case Qt.Key_End:       root.sendKey(ctrl ? "C-e" : "End"); return true
        case Qt.Key_PageUp:    root.sendKey("PPage"); return true
        case Qt.Key_PageDown:  root.sendKey("NPage"); return true
        case Qt.Key_Left:      root.sendKey(ctrl ? "C-Left" : "Left"); return true
        case Qt.Key_Right:     root.sendKey(ctrl ? "C-Right" : "Right"); return true
        case Qt.Key_Up:        root.sendKey("Up"); return true
        case Qt.Key_Down:      root.sendKey("Down"); return true
        case Qt.Key_F1:        root.sendKey("F1"); return true
        case Qt.Key_F2:        root.sendKey("F2"); return true
        case Qt.Key_F3:        root.sendKey("F3"); return true
        case Qt.Key_F4:        root.sendKey("F4"); return true
        case Qt.Key_F5:        root.sendKey("F5"); return true
        case Qt.Key_F6:        root.sendKey("F6"); return true
        case Qt.Key_F7:        root.sendKey("F7"); return true
        case Qt.Key_F8:        root.sendKey("F8"); return true
        case Qt.Key_F9:        root.sendKey("F9"); return true
        case Qt.Key_F10:       root.sendKey("F10"); return true
        case Qt.Key_F11:       root.sendKey("F11"); return true
        case Qt.Key_F12:       root.sendKey("F12"); return true
        }
        return false
    }

    // ------------------------------------------------------------------ drawing
    Rectangle {
        anchors.fill: parent
        color: "#0b0d12"
        radius: 6
        border.width: 1
        border.color: input.activeFocus ? "#3a4056" : "#191d28"

        Text {
            id: screen
            anchors.fill: parent
            anchors.margins: 6
            textFormat: Text.RichText
            text: root.screenHtml
            font: root.termFont
            color: "#cfd3e0"
            wrapMode: Text.NoWrap
            clip: true
            renderType: Text.NativeRendering
        }

        Rectangle {
            x: 6 + root.cursorX * root.charW
            y: 6 + root.cursorY * root.lineH
            width: root.charW
            height: root.lineH
            visible: root.cursorVisible && root.cursorBlink && input.activeFocus
            color: "#e8e9f0"
            opacity: 0.55
            radius: 1

            Timer {
                interval: 520
                running: input.activeFocus
                repeat: true
                onTriggered: root.cursorBlink = !root.cursorBlink
            }
        }

        Controls.Label {
            anchors.centerIn: parent
            visible: !root.running && root.screenHtml === ""
            text: root.started ? "opening " + root.session + "…" : "waiting for the session"
            color: "#4a5064"
            font.pixelSize: 11
        }
    }

    MouseArea {
        anchors.fill: parent
        hoverEnabled: true
        onClicked: input.forceActiveFocus()
        onWheel: (wheel) => {
            if (root.session === "")
                return
            engine.connectSource("sh " + q(root.scriptPath) + " scroll " + root.session + " " +
                                 (wheel.angleDelta.y > 0 ? "up" : "down"))
        }
    }

    TextInput {
        id: input
        // Invisible, but a real text input: that is what gives us an input method,
        // key repeat and dead keys for free.
        width: 1
        height: 1
        opacity: 0
        focus: root.active
        font: root.termFont
        selectByMouse: false
        onTextChanged: {
            if (length > 0) {
                root.sendText(text)
                text = ""
            }
        }
        Keys.onPressed: (event) => {
            if (root.handleKey(event))
                event.accepted = true
        }
    }
}
