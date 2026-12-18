// SPDX-FileCopyrightText: 2026 Samurai OS contributors
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
//
// A stand-in window for a desktop widget that is shown in the taskbar. The desktop is not a window,
// so KWin's Alt+Tab cannot list its widgets; this tiny window can. It sits minimized. When Alt+Tab
// (or anything else) activates it, it asks the taskbar to show the desktop with that widget
// expanded, and minimizes itself again.
//
//   qml6 widget-proxy.qml -- --pane <type> --title <text>
import QtQuick
import QtQuick.Window
import org.kde.plasma.plasma5support as P5Support

Window {
    id: win
    property string pane: "console"
    property string label: "Widget"
    property bool armed: false

    width: 320
    height: 160
    title: label + " (desktop widget)"
    color: "#171c27"

    Component.onCompleted: {
        const a = Qt.application.arguments
        for (let i = 0; i < a.length - 1; i++) {
            if (a[i] === "--pane") win.pane = a[i + 1].replace(/[^a-z0-9]/g, "")
            if (a[i] === "--title") win.label = a[i + 1]
        }
        // Mapped normally first: a window that starts minimized is never announced to KWin's
        // window list, so Alt+Tab would not know it. Minimize it once it has been shown.
        win.visible = true
        settle.start()
    }
    Timer { id: settle; interval: 900; onTriggered: { win.visibility = Window.Minimized; arm.start() } }
    Timer { id: arm; interval: 1200; onTriggered: win.armed = true }

    Rectangle {
        anchors.fill: parent
        color: "#171c27"
        border.width: 3
        border.color: "#f06a4f"
        Text {
            anchors.centerIn: parent
            text: win.label
            color: "#ede4d3"
            font.pixelSize: 26
            font.bold: true
        }
    }

    P5Support.DataSource {
        id: runner
        engine: "executable"
        onNewData: (source, data) => disconnectSource(source)
    }
    onActiveChanged: {
        if (!active || !armed) return
        runner.connectSource("sh -c 'printf \"{\\\"pane\\\":\\\"" + win.pane + "\\\",\\\"at\\\":%s}\" \"$(date +%s%3N)\" > /tmp/samurai-taskbar-request.json' #" + Date.now())
        win.visibility = Window.Minimized
    }
}
