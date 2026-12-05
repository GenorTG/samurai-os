/*
SPDX-FileCopyrightText: 2026 Samurai OS contributors
SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

A real terminal, in two places at once.

tmux owns the pseudo-terminal and emulates it, so fish, ssh, vim and htop behave exactly
as they do in Konsole. Every 150 ms the pane asks tmux for the finished grid and paints
it; keystrokes go straight back with `tmux send-keys`.

Where the picture is drawn is the interesting part. A Plasma desktop surface is a
background layer, and a background layer never holds keyboard focus -- so typing into a
grid cell is impossible no matter how the item asks for it. Clicking the terminal
therefore opens the same view in a frameless window at the same place: the pixels do not
move, but the window can take the keyboard. Escape (or losing focus) puts it back.
*/
import QtQuick
import QtQuick.Window
import QtQuick.Controls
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
    property int cursorX: 0
    property int cursorY: 0
    property bool cursorVisible: true
    property bool started: false
    property string debug: ""

    readonly property string screenFile: "/tmp/samurai-term/" + root.session + ".screen"
    readonly property string scriptPath: Qt.resolvedUrl("../code/term.sh").toString().replace(/^file:\/\//, "")

    onActiveChanged: {
        if (root.active) {
            root.ensureStarted()
            inline.takeFocus()
        }
    }
    Component.onCompleted: if (root.active) root.ensureStarted()
    onWidthChanged: if (root.active && !root.started) root.ensureStarted()
    onHeightChanged: if (root.active && !root.started) root.ensureStarted()

    // ------------------------------------------------------------------- engine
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
    }

    readonly property int cols: Math.max(20, Math.floor(width / inline.charW))
    readonly property int rows: Math.max(4, Math.floor(height / inline.lineH))

    onColsChanged: root.resizeRemote()
    onRowsChanged: root.resizeRemote()

    function resizeRemote() {
        if (!root.started || root.session === "")
            return
        engine.connectSource("sh " + q(root.scriptPath) + " resize " + root.session + " " +
                             root.cols + " " + root.rows)
    }

    function refresh() {
        if (!root.active && !floatWindow.visible)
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
        if (body === "")
            return
        root.consume(body)
    }

    Timer {
        interval: 120
        repeat: true
        running: root.active || floatWindow.visible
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
        if (key === "@scroll-up" || key === "@scroll-down") {
            engine.connectSource("sh " + q(root.scriptPath) + " scroll " + root.session + " " +
                                 (key === "@scroll-up" ? "up" : "down"))
            return
        }
        engine.connectSource("sh " + q(root.scriptPath) + " key " + root.session + " " + key)
    }

    // ------------------------------------------------------------------- views
    TerminalView {
        id: inline
        anchors.fill: parent
        visible: !floatWindow.visible
        session: root.session
        fontPx: root.fontPx
        active: root.active && !floatWindow.visible
        running: root.running
        screenHtml: root.screenHtml
        cursorX: root.cursorX
        cursorY: root.cursorY
        cursorVisible: root.cursorVisible
        started: root.started
        onTextTyped: (text) => root.sendText(text)
        onKeyPressed: (key) => root.sendKey(key)
        onClicked: {
            // the desktop cannot hold the keyboard, so typing happens in a window
            if (floatWindow.visible)
                return
            const origin = root.mapToGlobal(0, 0)
            floatWindow.x = Math.round(origin.x)
            floatWindow.y = Math.round(origin.y)
            floatWindow.width = Math.max(520, Math.round(root.width))
            floatWindow.height = Math.max(320, Math.round(root.height))
            floatWindow.visible = true
            floatView.takeFocus()
        }
    }

    Window {
        id: floatWindow
        flags: Qt.FramelessWindowHint | Qt.Tool
        color: "#0b0d12"
        visible: false
        title: "Samurai console"
        onActiveChanged: if (!active) visible = false

        TerminalView {
            id: floatView
            anchors.fill: parent
            session: root.session
            fontPx: root.fontPx
            active: floatWindow.visible
            running: root.running
            screenHtml: root.screenHtml
            cursorX: root.cursorX
            cursorY: root.cursorY
            cursorVisible: root.cursorVisible
            started: root.started
            onTextTyped: (text) => root.sendText(text)
            onKeyPressed: (key) => root.sendKey(key)

            Shortcut {
                sequences: ["Escape"]
                enabled: floatWindow.visible
                onActivated: floatWindow.visible = false
            }
        }
    }
}
