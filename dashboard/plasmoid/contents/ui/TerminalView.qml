/*
SPDX-FileCopyrightText: 2026 Samurai OS contributors
SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

What a terminal looks like and how it takes input.

It is a plain item, so the same view can live inside the desktop grid and inside a real
window: a Plasma desktop surface is a background layer and never holds keyboard focus,
so the moment you want to actually type, this view goes into a frameless window that
does. Nothing about the terminal itself changes when that happens.
*/
import QtQuick
import QtQuick.Controls
import QtQuick.Controls as Controls
import org.kde.kirigami as Kirigami

Item {
    id: root

    property string session: ""
    property int fontPx: 12
    property bool active: false
    property bool running: false
    property string screenHtml: ""
    property int cursorX: 0
    property int cursorY: 0
    property bool cursorVisible: true
    property bool cursorBlink: true
    property bool started: false

    signal clicked()
    signal textTyped(string text)
    signal keyPressed(string key)

    readonly property bool hasFocus: input.activeFocus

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

    function takeFocus() {
        input.forceActiveFocus()
    }

    function handleKey(event) {
        const mod = event.modifiers
        const ctrl = (mod & Qt.ControlModifier) !== 0
        const shift = (mod & Qt.ShiftModifier) !== 0

        if (ctrl && !shift && event.key >= Qt.Key_A && event.key <= Qt.Key_Z) {
            root.keyPressed("C-" + String.fromCharCode(event.key).toLowerCase())
            return true
        }
        switch (event.key) {
        case Qt.Key_Return:
        case Qt.Key_Enter:     root.keyPressed("Enter"); return true
        case Qt.Key_Backspace: root.keyPressed("BSpace"); return true
        case Qt.Key_Tab:       root.keyPressed(shift ? "BTab" : "Tab"); return true
        case Qt.Key_Escape:    root.keyPressed("Escape"); return true
        case Qt.Key_Delete:    root.keyPressed("DC"); return true
        case Qt.Key_Insert:    root.keyPressed("IC"); return true
        case Qt.Key_Home:      root.keyPressed(ctrl ? "C-a" : "Home"); return true
        case Qt.Key_End:       root.keyPressed(ctrl ? "C-e" : "End"); return true
        case Qt.Key_PageUp:    root.keyPressed("PPage"); return true
        case Qt.Key_PageDown:  root.keyPressed("NPage"); return true
        case Qt.Key_Left:      root.keyPressed(ctrl ? "C-Left" : "Left"); return true
        case Qt.Key_Right:     root.keyPressed(ctrl ? "C-Right" : "Right"); return true
        case Qt.Key_Up:        root.keyPressed("Up"); return true
        case Qt.Key_Down:      root.keyPressed("Down"); return true
        case Qt.Key_F1:        root.keyPressed("F1"); return true
        case Qt.Key_F2:        root.keyPressed("F2"); return true
        case Qt.Key_F3:        root.keyPressed("F3"); return true
        case Qt.Key_F4:        root.keyPressed("F4"); return true
        case Qt.Key_F5:        root.keyPressed("F5"); return true
        case Qt.Key_F6:        root.keyPressed("F6"); return true
        case Qt.Key_F7:        root.keyPressed("F7"); return true
        case Qt.Key_F8:        root.keyPressed("F8"); return true
        case Qt.Key_F9:        root.keyPressed("F9"); return true
        case Qt.Key_F10:       root.keyPressed("F10"); return true
        case Qt.Key_F11:       root.keyPressed("F11"); return true
        case Qt.Key_F12:       root.keyPressed("F12"); return true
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
        onClicked: {
            input.forceActiveFocus()
            root.clicked()
        }
        onWheel: (wheel) => root.keyPressed(wheel.angleDelta.y > 0 ? "@scroll-up" : "@scroll-down")
    }

    TextInput {
        id: input
        // invisible, but a real text input: it brings an input method, key repeat and dead
        // keys with it
        width: 1
        height: 1
        opacity: 0
        focus: root.active
        font: root.termFont
        selectByMouse: false
        onTextChanged: {
            if (length > 0) {
                root.textTyped(text)
                text = ""
            }
        }
        Keys.onPressed: (event) => {
            if (root.handleKey(event))
                event.accepted = true
        }
    }
}
