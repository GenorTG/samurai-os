// SPDX-FileCopyrightText: 2026 Samurai OS contributors
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
//
// The desktop's stand-in for KWin's Alt+Tab. The desktop is not a window, so the switcher cannot
// list it; this window can. It shows a picture of the desktop (written by the desktop itself) and is
// named after whatever is open full-size ("Desktop" when nothing is). The samurai-dock KWin script
// parks it off-screen and out of the taskbar, so it stays mapped (KWin only draws live thumbnails
// of mapped windows) without ever showing. Activating it shows the desktop.
//
//   qml6 widget-proxy.qml -- --pane desktop --title Desktop
import QtQuick
import QtQuick.Window
import org.kde.plasma.plasma5support as P5Support
import "tag.js" as Tag

Window {
    id: win
    property string pane: "desktop"
    property string label: "Desktop"
    property real seq: 0
    property string snapFile: ""
    property bool armed: false
    readonly property string marker: "\u2063"   // invisible; the KWin script finds the window by it

    width: 640
    height: 360
    title: label + marker
    color: "#171c27"
    visible: true

    Component.onCompleted: {
        const a = Qt.application.arguments
        for (let i = 0; i < a.length - 1; i++) {
            if (a[i] === "--pane") win.pane = a[i + 1].replace(/[^a-z0-9]/g, "")
            if (a[i] === "--title") win.label = a[i + 1]
        }
        armTimer.start()
        readTitle()
        titleWatch.arm()
    }
    Timer { id: armTimer; interval: 2500; onTriggered: win.armed = true }

    Image {
        anchors.fill: parent
        source: win.snapFile !== "" ? "file://" + win.snapFile : ""
        cache: false
        fillMode: Image.PreserveAspectCrop
    }
    Text {
        anchors.centerIn: parent
        visible: win.snapFile === ""
        text: win.label
        color: "#ede4d3"
        font.pixelSize: 26
        font.bold: true
    }

    function readTitle() {
        const xhr = new XMLHttpRequest()
        try { xhr.open("GET", "file:///tmp/samurai-desktop-title.json", false); xhr.send() } catch (e) { return }
        try {
            const j = JSON.parse(xhr.responseText)
            if (j.title) win.label = j.title
            if (j.file) win.snapFile = j.file
            win.seq = j.seq || Date.now()
        } catch (e) { }
    }

    // event-driven, like the request files: inotifywait sleeps until the desktop writes the title
    P5Support.DataSource {
        id: titleWatch
        engine: "executable"
        property double armedAt: 0
        function arm() {
            armedAt = Date.now()
            connectSource("sh -c '[ -e /tmp/samurai-desktop-title.json ] || touch /tmp/samurai-desktop-title.json; inotifywait -qq -e close_write -e delete_self -e move_self /tmp/samurai-desktop-title.json' #" + Tag.next())
        }
        onNewData: (source, data) => {
            disconnectSource(source)
            win.readTitle()
            // inotifywait exits 0 on an event; anything else means it could not run: retry slowly
            if (data["exit code"] !== undefined && data["exit code"] !== 0) { retry.start(); return }
            titleWatch.arm()
            win.readTitle()
        }
    }
    Timer { id: retry; interval: 3000; onTriggered: titleWatch.arm() }

    P5Support.DataSource {
        id: runner
        engine: "executable"
        onNewData: (source, data) => disconnectSource(source)
    }
    // after the taskbar has shown the desktop, hand the keyboard to it (KWin script shortcut)
    Timer {
        id: handoff
        interval: 450
        onTriggered: runner.connectSource("sh -c 'busctl --user call org.kde.kglobalaccel /component/kwin org.kde.kglobalaccel.Component invokeShortcut s SamuraiFocusDesktop' #h" + Tag.next())
    }
    onActiveChanged: {
        if (!active || !armed) return
        handoff.restart()
        runner.connectSource("sh -c 'printf \"{\\\"pane\\\":\\\"" + win.pane + "\\\",\\\"at\\\":%s}\" \"$(date +%s%3N)\" > /tmp/samurai-taskbar-request.json' #" + Tag.next())
    }
}
