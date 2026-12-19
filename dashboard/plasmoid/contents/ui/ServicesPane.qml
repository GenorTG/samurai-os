/*
SPDX-FileCopyrightText: 2026 Samurai OS contributors
SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

Service control: your own services, and the system's behind a password.

The user side is a direct systemctl --user. The system side lists without privileges and
changes through pkexec, so the Plasma polkit dialog asks for the password; the desktop
never sees or stores it. Nothing here accepts a typed unit name: the list comes from
systemd and the action names are fixed.
*/
import QtQuick
import QtQuick.Controls
import QtQuick.Controls as Controls
import QtQuick.Layouts
import org.kde.kirigami as Kirigami
import org.kde.plasma.plasma5support as P5Support

ColumnLayout {
    id: root
    spacing: 8

    DesktopPalette { id: pal }

    property string scope: "user"
    property var units: []
    property string filter: ""
    property string note: ""
    property bool busy: false

    readonly property string servicesSh: Qt.resolvedUrl("../code/services.sh").toString().replace(/^file:\/\//, "")
    readonly property var shown: {
        const q = root.filter.trim().toLowerCase()
        if (q === "")
            return root.units
        return root.units.filter(u => u.name.toLowerCase().indexOf(q) >= 0
                                  || u.desc.toLowerCase().indexOf(q) >= 0)
    }

    // samurai-desktopd keeps both unit lists in services.json (systemd over D-Bus, every
    // 15 s and right after an action); reading it costs no process. services.sh is the
    // fallback without the daemon (91/129 ms of systemctl + awk per refresh).
    DesktopState { id: daemon; interval: 5000; awake: root.visible }
    function readDaemon() {
        const xhr = new XMLHttpRequest()
        xhr.onreadystatechange = function () {
            if (xhr.readyState !== XMLHttpRequest.DONE) return
            try {
                const d = JSON.parse(xhr.responseText)
                root.units = (d[root.scope] || []).map(u => ({ name: u.name, active: u.active, enabled: u.enabled, desc: u.desc }))
            } catch (e) { }
        }
        xhr.open("GET", "file://" + daemon.runtimeDir + "/samurai-desktop/services.json")
        xhr.send()
    }
    function refresh() {
        if (root.busy)
            return
        if (daemon.live) {
            root.readDaemon()
            return
        }
        list.connectSource("sh " + JSON.stringify(root.servicesSh) + " list " + root.scope)
    }

    function act(unit, verb) {
        root.busy = true
        root.note = root.scope === "system"
                    ? "Waiting for authorization to " + verb + " " + unit + "…"
                    : verb + " " + unit + "…"
        action.connectSource("sh " + JSON.stringify(root.servicesSh) + " action "
                             + root.scope + " " + verb + " " + unit)
    }

    P5Support.DataSource {
        id: list
        engine: "executable"
        onNewData: (source, data) => {
            disconnectSource(source)  // one-shot: a source left connected never runs the same command again
            const lines = (data["stdout"] || "").split("\n")
            const found = []
            for (let i = 0; i < lines.length; i++) {
                const f = lines[i].split("|")
                if (f.length < 4 || f[0] === "") continue
                found.push({ name: f[0], active: f[1], enabled: f[2], desc: f[3] })
            }
            root.units = found
        }
    }

    P5Support.DataSource {
        id: action
        engine: "executable"
        onNewData: (source, data) => {
            disconnectSource(source)  // one-shot: a source left connected never runs the same command again
            const err = (data["stderr"] || "").trim()
            const code = data["exit code"] === undefined ? 0 : Number(data["exit code"])
            root.busy = false
            root.note = code === 0 ? "" : (err !== "" ? err.split("\n")[0] : "The action did not run")
            if (daemon.live) {
                // ask the daemon to re-read now, then pick the new list up shortly after
                refresher.connectSource("sh -c " + JSON.stringify("PATH=\"$PATH:$HOME/.local/bin\" exec samurai-desktopd ctl refresh services"))
                reread.restart()
            } else {
                root.refresh()
            }
        }
    }

    P5Support.DataSource {
        id: refresher
        engine: "executable"
        onNewData: (source, data) => disconnectSource(source)
    }
    Timer { id: reread; interval: 700; onTriggered: root.refresh() }

    Timer {
        // the daemon file is re-read often (no process); the shell fallback every 15 s
        interval: daemon.live ? 3000 : 15000
        running: root.visible
        repeat: true
        onTriggered: if (!root.busy) root.refresh()
    }

    Component.onCompleted: root.refresh()
    Connections { target: daemon; function onLiveChanged() { root.refresh() } }
    onScopeChanged: root.refresh()

    // --------------------------------------------------------------- controls
    RowLayout {
        Layout.fillWidth: true
        spacing: 4

        Repeater {
            model: [
                { id: "user", label: "Your services" },
                { id: "system", label: "System services" }
            ]
            delegate: Rectangle {
                id: tab
                required property var modelData
                implicitHeight: pal.gw(26)
                implicitWidth: label.implicitWidth + pal.gw(22)
                radius: pal.r(7)
                color: root.scope === tab.modelData.id ? pal.accent : (tabMouse.containsMouse ? pal.surfaceHi : "transparent")
                border.width: 1
                border.color: root.scope === tab.modelData.id ? pal.accent : pal.line

                Controls.Label {
                    id: label
                    anchors.centerIn: parent
                    text: tab.modelData.label
                    color: root.scope === tab.modelData.id ? pal.textOnAccent : pal.dim
                    font.pixelSize: pal.fw(10)
                    font.weight: Font.DemiBold
                }
                MouseArea {
                    id: tabMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    onClicked: {
                        root.scope = tab.modelData.id
                        root.note = ""
                    }
                }
            }
        }

        Item { Layout.fillWidth: true }

        Controls.BusyIndicator {
            visible: root.busy
            running: root.busy
            implicitWidth: pal.gw(16)
            implicitHeight: pal.gw(16)
        }
        HeaderButton {
            Layout.preferredWidth: pal.gw(28)
            text: "\u21BB"
            pixelSize: pal.fw(12)
            Tip { shown: parent.hovered; text: "Read the service list again" }
            onClicked: root.refresh()
        }
    }

    Controls.TextField {
        Layout.fillWidth: true
        implicitHeight: pal.gw(28)
        placeholderText: "Filter services"
        text: root.filter
        color: pal.text
        placeholderTextColor: pal.dim
        font.pixelSize: pal.fw(10)
        leftPadding: 8
        onTextChanged: root.filter = text
        background: Rectangle {
            radius: pal.r(7)
            color: pal.sunken
            border.width: 1
            border.color: parent.activeFocus ? pal.accent : pal.line
        }
    }

    Controls.Label {
        Layout.fillWidth: true
        visible: root.note !== ""
        text: root.note
        color: root.note.indexOf("Waiting") === 0 ? pal.neutral : pal.dim
        font.pixelSize: pal.fw(9)
        wrapMode: Text.WordWrap
    }

    // ------------------------------------------------------------------- list
    Controls.ScrollView {
        rightPadding: 10   // a gutter for the bar: it never sits on the content
        Controls.ScrollBar.vertical: SlimScrollBar {}
        Layout.fillWidth: true
        Layout.fillHeight: true
        clip: true

        ListView {
            id: view
            model: root.shown
            clip: true
            boundsBehavior: Flickable.StopAtBounds
            spacing: 2

            delegate: Rectangle {
                id: row
                required property var modelData
                width: ListView.view.width
                height: pal.gw(44)
                radius: pal.r(8)
                color: hover.containsMouse ? pal.surfaceHi : "transparent"
                border.width: 1     // each row is clickable on its own: it needs its own edge
                border.color: pal.line

                RowLayout {
                    anchors.fill: parent
                    anchors.leftMargin: 8
                    anchors.rightMargin: 6
                    spacing: 9

                    Rectangle {
                        width: pal.gw(7)
                        height: pal.gw(7)
                        radius: pal.r(4)
                        color: row.modelData.active === "active" ? pal.positive
                               : row.modelData.active === "failed" ? pal.negative
                               : pal.faint
                    }

                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: 1
                        Controls.Label {
                            Layout.fillWidth: true
                            text: row.modelData.name.replace(/\.service$/, "")
                            color: pal.text
                            font.pixelSize: pal.fw(10)
                            font.family: "monospace"
                            elide: Text.ElideMiddle
                        }
                        Controls.Label {
                            Layout.fillWidth: true
                            text: row.modelData.desc
                            color: pal.dim
                            font.pixelSize: pal.fw(9)
                            elide: Text.ElideRight
                        }
                    }

                    Controls.Label {
                        text: row.modelData.active + " · " + row.modelData.enabled
                        color: row.modelData.active === "active" ? pal.positive : pal.faint
                        font.pixelSize: pal.fw(8)
                    }

                    Controls.ToolButton {
                        implicitWidth: pal.gw(22)
                        implicitHeight: pal.gw(22)
                        text: "\u22ee"
                        font.pixelSize: pal.fw(11)
                        onClicked: menu.popup()
                    }
                }

                MouseArea {
                    id: hover
                    anchors.fill: parent
                    hoverEnabled: true
                    acceptedButtons: Qt.NoButton
                }

                SmartMenu {
                    id: menu

                    Controls.MenuItem {
                        text: "Start"
                        icon.name: "media-playback-start"
                        enabled: row.modelData.active !== "active"
                        onTriggered: root.act(row.modelData.name, "start")
                    }
                    Controls.MenuItem {
                        text: "Restart"
                        icon.name: "view-refresh"
                        enabled: row.modelData.active === "active"
                        onTriggered: root.act(row.modelData.name, "restart")
                    }
                    Controls.MenuItem {
                        text: "Stop"
                        icon.name: "media-playback-stop"
                        enabled: row.modelData.active === "active"
                        onTriggered: root.act(row.modelData.name, "stop")
                    }
                    Controls.MenuSeparator { }
                    Controls.MenuItem {
                        text: "Start at login"
                        icon.name: "emblem-default"
                        enabled: row.modelData.enabled !== "enabled"
                        onTriggered: root.act(row.modelData.name, "enable")
                    }
                    Controls.MenuItem {
                        text: "Do not start at login"
                        icon.name: "emblem-unreadable"
                        enabled: row.modelData.enabled === "enabled"
                        onTriggered: root.act(row.modelData.name, "disable")
                    }
                }
            }
        }
    }

    Controls.Label {
        Layout.fillWidth: true
        visible: root.shown.length === 0
        text: root.busy ? "Reading services…" : "No service matches that filter"
        color: pal.dim
        font.pixelSize: pal.fw(10)
    }

    Controls.Label {
        Layout.fillWidth: true
        visible: root.scope === "system"
        text: "System services ask for your password when you change one."
        color: pal.faint
        font.pixelSize: pal.fw(8)
        wrapMode: Text.WordWrap
    }
}
