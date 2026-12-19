/*
SPDX-FileCopyrightText: 2026 Samurai OS contributors
SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

One system switch, live (code/dbus-wait.sh). `value` is what the system says; a click may set it
ahead with expect(), and the next read from the system confirms or corrects it.
*/
import QtQuick
import org.kde.plasma.plasma5support as P5Support

Item {
    id: live
    visible: false

    property string what: ""          // dnd | power | media
    property bool awake: true         // false: no new waiter once the current one ends
    property bool waiting: false
    property string value: ""         // empty until the first read
    property int seq: 0

    readonly property string script: "bash " + JSON.stringify(Qt.resolvedUrl("../code/dbus-wait.sh").toString().replace(/^file:\/\//, ""))

    function cmd(mode) { return live.script + " " + live.what + " " + mode + " " + (live.seq = (live.seq + 1) % 64) }
    function read() { source.connectSource(live.cmd("now")) }
    function arm() {
        if (!live.waiting) { live.waiting = true; source.connectSource(live.cmd("wait")) }
        live.read()
    }
    onAwakeChanged: if (live.awake) live.arm()
    function expect(v) { live.value = v; settle.restart() }

    P5Support.DataSource {
        id: source
        engine: "executable"
        onNewData: (src, data) => {
            disconnectSource(src)
            const out = (data["stdout"] || "").trim()
            const ok = data["exit code"] === 0 && out !== ""
            if (ok) live.value = out
            if (src.indexOf(" wait ") > 0) {
                live.waiting = false
                if (!ok) retry.start()
                else if (live.awake) live.arm()
            }
        }
    }
    // a refused or failed action announces nothing: read the truth again shortly after a click
    Timer { id: settle; interval: 700; onTriggered: live.read() }
    Timer { id: retry; interval: 10000; onTriggered: live.arm() }
    Component.onCompleted: live.arm()
}
