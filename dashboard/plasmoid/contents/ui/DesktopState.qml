/*
SPDX-FileCopyrightText: 2026 Samurai OS contributors
SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

The samurai-desktopd snapshot ($XDG_RUNTIME_DIR/samurai-desktop/state.json), read with
XMLHttpRequest: a refresh costs no process. `live` is false when the daemon is not
running or its file is older than five seconds; widgets then fall back to their shell
samplers, so the desktop still works without the daemon.
*/
import QtQuick
import org.kde.plasma.plasma5support as P5Support

Item {
    id: ds
    visible: false

    property int interval: 1000
    // a widget that is not on screen (another widget is open full-size, the grid is hidden) sets this
    // false: no timer fires, no file is read, nothing is parsed. It reads once when it wakes.
    property bool awake: true
    onAwakeChanged: if (awake) ds.read()
    property var snapshot: null
    property bool live: false
    property string runtimeDir: ""
    property string homeDir: ""
    // set after the first read so the fallbacks never run alongside a live daemon
    property bool settled: false

    readonly property var metrics: snapshot ? snapshot.metrics : null
    readonly property var messaging: snapshot ? snapshot.messaging : null

    P5Support.DataSource {
        id: env
        engine: "executable"
        connectedSources: ["sh -c 'printf \"%s\\n%s\" \"$XDG_RUNTIME_DIR\" \"$HOME\"'"]
        onNewData: (source, data) => {
            const parts = (data["stdout"] || "").split("\n")
            ds.runtimeDir = (parts[0] || "").trim()
            ds.homeDir = (parts[1] || "").trim()
            disconnectSource(source)
            ds.read()
        }
    }

    function read() {
        if (ds.runtimeDir === "")
            return
        const xhr = new XMLHttpRequest()
        xhr.onreadystatechange = function () {
            if (xhr.readyState !== XMLHttpRequest.DONE)
                return
            let ok = false
            try {
                const s = JSON.parse(xhr.responseText)
                ok = s && s.at && Math.abs(Date.now() - s.at) < 5000
                if (ok)
                    ds.snapshot = s
            } catch (e) {
                ok = false
            }
            ds.live = ok
            ds.settled = true
        }
        xhr.open("GET", "file://" + ds.runtimeDir + "/samurai-desktop/state.json")
        xhr.send()
    }

    Timer {
        interval: ds.interval
        running: ds.runtimeDir !== "" && ds.awake
        repeat: true
        onTriggered: ds.read()
    }
}
