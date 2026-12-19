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

    property string what: ""          // dnd | power
    property string value: ""         // empty until the first read
    property int seq: 0

    readonly property string script: "bash " + JSON.stringify(Qt.resolvedUrl("../code/dbus-wait.sh").toString().replace(/^file:\/\//, ""))

    function cmd(mode) { return live.script + " " + live.what + " " + mode + " " + (live.seq = (live.seq + 1) % 64) }
    function read() { source.connectSource(live.cmd("now")) }
    function arm() { source.connectSource(live.cmd("wait")); live.read() }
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
                if (ok) live.arm()
                else retry.start()
            }
        }
    }
    // a refused or failed action announces nothing: read the truth again shortly after a click
    Timer { id: settle; interval: 700; onTriggered: live.read() }
    Timer { id: retry; interval: 10000; onTriggered: live.arm() }
    Component.onCompleted: live.arm()
}
