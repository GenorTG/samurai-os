/*
SPDX-FileCopyrightText: 2026 Samurai OS contributors
SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

The console pane is a terminal, not a picture of one.

QMLTermWidget is the terminal emulator itself (the engine behind cool-retro-term), so the
pane owns a real pseudo-terminal: fish, vim, htop and ssh read and write the pty directly,
the widget parses the escape sequences, and a keystroke is a key event. Nothing is
serialised into a shell command and nothing is replayed from a screen dump.

The program the pane runs is code/console.sh, which puts the session inside tmux -- that is
what keeps a shell alive when the tab is closed, the desktop restarts, or the same session
is opened in Konsole. It is a session container, not a transport: the terminal talks to the
pty directly.

A Plasma desktop surface does not hand the keyboard to whatever was clicked, so the press
is taken here and given to the terminal before the widget sees it.

This file imports QMLTermWidget, which is an optional package. Terminal.qml loads it
through a Loader so a missing module costs one pane, never the whole desktop.
*/
import QtQuick
import QtQuick.Window
import QMLTermWidget 2.0
import org.kde.plasma.plasma5support as P5Support
import "../code/tag.js" as Tag

Item {
    id: root

    property bool wheelRaw: true    // the wheel is the terminal's own (WheelGate.qml)
    property bool escOwn: true      // Esc is for the program in it (WidgetFocus.qml)
    property string session: ""
    property string command: "fish"
    property bool active: false
    property int fontPx: 12
    DesktopPalette { id: look }
    property string scheme: "BreezeModified"
    property bool started: false
    property double startedAt: 0
    signal exited()                 // the tab's program ended (Ctrl+D, exit, logout)

    readonly property string consoleSh: Qt.resolvedUrl("../code/console.sh").toString().replace(/^file:\/\//, "")

    onActiveChanged: {
        if (root.active) {
            root.start()
            { if (term.Window.window) term.Window.window.requestActivate(); term.forceActiveFocus() }
        }
    }

    function start() {
        if (root.started || root.session === "")
            return
        root.started = true
        root.failed = false
        root.generation++
        root.startedAt = Date.now()
        const args = [root.session]
        // A plain local console runs the user's shell inside tmux; an ssh tab runs its
        // command as the session's command, so reattaching shows the same thing either way.
        if (root.command !== "" && root.command !== "fish")
            args.push(root.command)
        termSession.shellProgram = root.consoleSh
        termSession.shellProgramArgs = args
        termSession.startShellProgram()
        { if (term.Window.window) term.Window.window.requestActivate(); term.forceActiveFocus() }
    }

    // Set when the retries are used up: the pane says so and offers a restart, instead of
    // sitting there dead.
    property bool failed: false
    // counts the sessions this pane started: an answer about an older one is not about the live one
    property int generation: 0
    property int probeGeneration: -1
    function retry() {
        root.restarts = (Date.now() - root.lastRestart < 10000) ? root.restarts + 1 : 0
        if (root.restarts >= 3) root.failed = true
        else if (root.active) reattach.restart()
    }
    function restartNow() {
        root.failed = false
        root.restarts = 0
        root.lastRestart = Date.now()
        termSession.clearScreen()
        root.start()
    }
    P5Support.DataSource {
        id: endProbe
        engine: "executable"
        onNewData: (source, data) => {
            disconnectSource(source)
            // a session was started since this was asked: the answer is about a dead one
            if (root.started || root.probeGeneration !== root.generation) return
            if ((data["stdout"] || "").trim() === "exited") root.exited()
            else root.retry()
        }
    }

    // The ratio the window really renders with (1.25, where Screen.devicePixelRatio rounds up to 2).
    // Read from the window, never measured by grabbing an item: a grab renders on the render thread
    // and crashed plasmashell while terminals were being built and torn down (findings 147, 151).
    readonly property real dpr: {
        const d = root.Window.window ? root.Window.window.devicePixelRatio : 1
        return d >= 1 && d <= 4 ? d : 1
    }

    // text must not touch the frame
    Item {
        id: termBox
        anchors.fill: parent
        anchors.leftMargin: 12
        anchors.topMargin: 8
        anchors.rightMargin: 8
        anchors.bottomMargin: 6
        clip: true

        QMLTermWidget {
            id: term
            // Drawn at the screen's real resolution: the widget paints in whole logical pixels, so at 1.25x
            // scaling every glyph was resampled (blurry) and a 7.2 px cell was squeezed to 7 (squished).
            // It is made dpr times bigger with a dpr-times bigger font and shown at 1/dpr, which lands
            // exactly on device pixels with whole-pixel cells.
            width: termBox.width * root.dpr
            height: termBox.height * root.dpr
            scale: 1 / root.dpr
            transformOrigin: Item.TopLeft
            // one assignment, not two: setting family and then size makes the widget look at a
            // half-built QFont (default family, no size) and warn about a variable-width font
            font: Qt.font({ family: "JetBrainsMono Nerd Font Mono", families: ["JetBrainsMono Nerd Font Mono", "Noto Sans Mono"], pixelSize: Math.round(look.fw(root.fontPx) * root.dpr) })
            colorScheme: root.scheme
            blinkingCursor: true
            session: QMLTermSession {
                id: termSession
                initialWorkingDirectory: "$HOME"
                // The tmux client ended (server restarted, client killed, shell exited): the
                // widget stays in the client's alternate screen with no reader, so every wheel
                // turn became Up/Down and the idle tty echoed `^[[A^[[B` (2026-12-09). Reattach.
                onFinished: {
                    root.started = false
                    // a program that dies at once is a failure, not a Ctrl+D: keep the tab
                    if (Date.now() - root.startedAt < 2000) root.retry()
                    else {
                        root.probeGeneration = root.generation
                        endProbe.connectSource("sh " + JSON.stringify(root.consoleSh) + " ended " + root.session + " #" + Tag.next())
                    }
                }
            }
    
        }
    }

    Rectangle {
        id: deadNote
        visible: root.failed
        anchors.centerIn: parent
        width: Math.min(parent.width - 24, 360)
        height: deadText.implicitHeight + 24
        color: "#e6202020"
        border.color: "#80ffffff"
        Text {
            id: deadText
            anchors.fill: parent
            anchors.margins: 12
            wrapMode: Text.WordWrap
            horizontalAlignment: Text.AlignHCenter
            color: "white"
            text: "The terminal stopped and could not be restarted. Click here to try again."
        }
        MouseArea { anchors.fill: parent; onClicked: root.restartNow() }
    }

    // The terminal takes the keyboard by itself when the desktop is brought forward (Alt+Tab, the
    // taskbar's Desktop / widget button) while this console is the one open full-size; before,
    // typing did nothing until a click.
    function grabKeyboard() {
        if (!root.active || !root.visible || root.width < 50)
            return
        if (term.Window.window) term.Window.window.requestActivate()
        term.forceActiveFocus()
    }
    Timer { id: grabTimer; interval: 120; onTriggered: root.grabKeyboard() }
    Connections {
        target: term.Window.window
        function onActiveChanged() { if (term.Window.window && term.Window.window.active) grabTimer.restart() }
    }
    property var desk: null
    Component.onCompleted: {
        let p = root.parent
        while (p && p.objectName !== "samuraiDesktop") p = p.parent
        root.desk = p
        if (root.active) root.start()
    }
    Connections {
        target: root.desk
        ignoreUnknownSignals: true
        function onFocusSeqChanged() { grabTimer.restart() }
    }

    property int restarts: 0
    property double lastRestart: 0
    Timer {
        id: reattach
        interval: 400
        onTriggered: {
            root.lastRestart = Date.now()
            termSession.clearScreen()
            root.start()
        }
    }

    // Copy and paste. The widget does not bind these itself, so Ctrl+Shift+V did nothing at all
    // (QA 2026-12-18: no way to paste text into an ssh'd Claude session). Plain Ctrl+C / Ctrl+V
    // stay with the program in the terminal (interrupt; Claude's own image paste).
    Shortcut {
        sequences: ["Ctrl+Shift+V", "Shift+Ins"]
        enabled: root.active && term.activeFocus
        onActivated: term.pasteClipboard()
    }
    Shortcut {
        sequences: ["Ctrl+Shift+C", "Ctrl+Ins"]
        enabled: root.active && term.activeFocus
        onActivated: term.copyClipboard()
    }

    // The press is taken, the keyboard handed to the terminal, and the event then ignored
    // here so the widget underneath still receives it: selection, links and mouse
    // reporting keep working.
    MouseArea {
        anchors.fill: parent
        acceptedButtons: Qt.LeftButton | Qt.MiddleButton | Qt.RightButton
        onPressed: (mouse) => {
            { if (term.Window.window) term.Window.window.requestActivate(); term.forceActiveFocus() }
            mouse.accepted = false
        }
        onWheel: (wheel) => wheel.accepted = false
    }
}
