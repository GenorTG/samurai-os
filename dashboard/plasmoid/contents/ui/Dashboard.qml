/*
SPDX-FileCopyrightText: 2026 Samurai OS contributors
SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

The Samurai desktop surface: a status strip over a grid of live panes.

This file is the whole experience, deliberately free of window and plasmoid types so
that it can run in three places without a rewrite:
  * the real desktop   -- plasmoid/contents/ui/main.qml (a Plasma containment)
  * the dev harness    -- standalone/main.qml (a plain window, `qml standalone/main.qml`)
  * the ISO's live mode
*/
import QtQuick
import QtQuick.Controls
import QtQuick.Controls as Controls
import QtQuick.Layouts
import org.kde.kirigami as Kirigami
import org.kde.plasma.plasma5support as P5Support

Item {
    id: root

    // ------------------------------------------------------------------ palette
    readonly property color cBg: "#0d0e12"
    readonly property color cSurface: "#161821"
    readonly property color cSurfaceHi: "#1d2030"
    readonly property color cLine: "#2a2e3d"
    readonly property color cText: "#e9eaf0"
    readonly property color cDim: "#98a0b8"
    readonly property color cAccent: "#d9453c"
    readonly property color cAccentWarm: "#f0b429"

    // ------------------------------------------------------------------- state
    property var panes: []
    property int expanded: -1
    property bool editMode: false

    // terminal sessions live here so the SSH manager can open a tab in the console pane
    property var sessions: []
    property string activeSessionId: ""

    readonly property string store: ".config/samurai/dashboard.json"

    // State files go through code/state.sh: the JSON travels as one argument, so there
    // is no quoting to get wrong. (Qt 6's Qt.btoa(string) no longer emits standard
    // base64 either, which is why the earlier base64 route wrote garbage.)
    readonly property string statePath: Qt.resolvedUrl("../code/state.sh").toString().replace(/^file:\/\//, "")

    function writeState(where, data) {
        beat.connectSource("sh " + JSON.stringify(root.statePath) + " write " +
                           JSON.stringify(where) + " " + JSON.stringify(JSON.stringify(data)))
    }



    // Heartbeat: the desktop writes what it thinks it is to the runtime directory, so
    // `samurai desktop status` (and a human over ssh) can tell whether the containment
    // is alive, sized and connected without needing a screenshot.
    property int engineTicks: 0

    P5Support.DataSource {
        id: beat
        engine: "executable"
        onNewData: (source, data) => { root.engineTicks++ }
    }

    // ---------------------------------------------------------------- mailbox
    // The strip and the taskbar are separate applets in separate panels. They cannot
    // reach this object directly, so they drop a request file and the desktop picks it
    // up. One small file beats a second pane model living in the panel.
    property string lastRequest: ""
    readonly property string requestFile: "/tmp/samurai-desktop-request.json"

    function pollRequests() {
        const xhr = new XMLHttpRequest()
        try {
            xhr.open("GET", "file://" + root.requestFile, false)
            xhr.send()
        } catch (e) {
            return
        }
        const body = (xhr.responseText || "").trim()
        if (body === "" || body === root.lastRequest)
            return
        root.lastRequest = body
        let request = null
        try {
            request = JSON.parse(body)
        } catch (e) {
            return
        }
        if (request.action === "add" && request.pane) {
            root.addPane(request.pane)
            root.editMode = true
        } else if (request.action === "arrange") {
            root.editMode = !root.editMode
        }
    }

    Timer {
        interval: 700
        running: true
        repeat: true
        onTriggered: root.pollRequests()
    }

    function heartbeat() {
        const state = {
            at: new Date().toISOString(),
            width: Math.round(root.width),
            height: Math.round(root.height),
            panes: root.panes.length,
            paneTypes: root.panes.map((p) => p.type),
            expanded: root.expanded,
            sessions: root.sessions.length,
            activeSession: root.activeSessionId,
            engineTicks: root.engineTicks,
            editMode: root.editMode
        }
        root.writeState("~/.cache/samurai-desktop/status.json", state)
    }

    Timer {
        interval: 2000
        running: true
        repeat: true
        triggeredOnStart: true
        onTriggered: root.heartbeat()
    }

    signal disableRequested()

    // --------------------------------------------------------------- persistence
    function save() {
        root.writeState("~/" + root.store, { panes: root.panes })
    }

    function load(text) {
        try {
            const data = JSON.parse(text)
            if (Array.isArray(data.panes) && data.panes.length > 0)
                root.panes = data.panes
        } catch (e) {
            // first run: defaults stay
        }
    }

    function titleFor(type) {
        return ({ console: "Console", monitor: "Monitor", logs: "Logs",
                  ssh: "SSH hosts", shortcuts: "Shortcuts", clock: "Clock",
                  media: "Media" })[type] || type
    }

    function addPane(type) {
        const next = root.panes.slice()
        next.push({ type: type, title: root.titleFor(type) })
        root.panes = next
        root.editMode = true
        root.save()
    }

    function removePane(index) {
        const next = root.panes.slice()
        next.splice(index, 1)
        root.panes = next
        if (root.expanded >= next.length)
            root.expanded = -1
        root.save()
    }

    function movePane(from, to) {
        if (to < 0 || to >= root.panes.length || from === to)
            return
        const next = root.panes.slice()
        const item = next.splice(from, 1)[0]
        next.splice(to, 0, item)
        root.panes = next
        root.expanded = -1
        root.save()
    }

    // ---------------------------------------------------------------- sessions
    function openSession(label, command, kind) {
        const id = "t" + Date.now().toString(36) + Math.floor(Math.random() * 1000).toString(36)
        const next = root.sessions.slice()
        next.push({ id: id, label: label, command: command, kind: kind || "ssh" })
        root.sessions = next
        root.activeSessionId = id
        root.focusTerminal()
    }

    function closeSession(id) {
        const index = root.sessions.findIndex((s) => s.id === id)
        if (index < 0)
            return
        const next = root.sessions.slice()
        next.splice(index, 1)
        root.sessions = next
        if (root.activeSessionId === id)
            root.activeSessionId = next.length > 0 ? next[Math.max(0, index - 1)].id : ""
        // the tmux session is left alone on purpose: the pane kills it when it goes away
    }

    function newLocalSession() {
        root.openSession("Local", "fish", "local")
    }

    function focusTerminal() {
        let index = -1
        for (let i = 0; i < root.panes.length; i++)
            if (root.panes[i].type === "console")
                index = i
        if (index < 0) {
            root.addPaneSilently("console")
            index = root.panes.length - 1
        }
        root.editMode = false
        root.expanded = index
    }

    function addPaneSilently(type) {
        const next = root.panes.slice()
        next.push({ type: type, title: root.titleFor(type) })
        root.panes = next
        root.save()
    }

    // The strip clock opens the full calendar: create the pane if it is missing, then
    // enlarge it, so the click always lands on something.
    function focusClock() {
        let index = -1
        for (let i = 0; i < root.panes.length; i++)
            if (root.panes[i].type === "clock")
                index = i
        if (index < 0) {
            root.addPane("clock")
            index = root.panes.length - 1
        }
        root.editMode = false
        root.expanded = index
    }

    function defaultPanes() {
        return [
            { type: "monitor", title: "Monitor" },
            { type: "console", title: "Console" },
            { type: "logs", title: "Logs" },
            { type: "media", title: "Media" },
            { type: "clock", title: "Clock" },
            { type: "shortcuts", title: "Shortcuts" }
        ]
    }

    P5Support.DataSource {
        id: io
        engine: "executable"
        onNewData: (source, data) => {
            if (source.indexOf("cat ~/" + root.store) >= 0)
                root.load((data["stdout"] || "{}").trim())
        }
    }

    Component.onCompleted: {
        root.panes = root.defaultPanes()
        root.sessions = [{ id: "local", label: "Local", command: "fish", kind: "local" }]
        root.activeSessionId = "local"
        io.connectSource("sh -c 'cat ~/" + root.store + " 2>/dev/null || true'")
    }

    Shortcut {
        sequences: ["Escape"]
        enabled: root.expanded >= 0
        onActivated: root.expanded = -1
    }

    // ------------------------------------------------------------------ surfaces
    Rectangle {
        anchors.fill: parent
        color: root.cBg

        // a soft brand wash so the surface is not a flat void
        Rectangle {
            anchors.fill: parent
            gradient: Gradient {
                GradientStop { position: 0.0; color: "#101218" }
                GradientStop { position: 0.55; color: root.cBg }
                GradientStop { position: 1.0; color: "#0a0b0f" }
            }
        }
    }

    Item {
        anchors.fill: parent
        clip: true

            // ---- the grid
            Grid {
                id: grid
                anchors.fill: parent
                anchors.margins: Kirigami.Units.gridUnit
                visible: root.expanded < 0
                columns: width > 1500 ? 3 : (width > 900 ? 2 : 1)
                spacing: Kirigami.Units.gridUnit
                readonly property int rows: Math.max(1, Math.ceil(root.panes.length / columns))
                readonly property real cellWidth: (width - spacing * (columns - 1)) / columns
                readonly property real cellHeight: (height - spacing * (rows - 1)) / rows

                Repeater {
                    model: root.panes
                    delegate: DashboardPane {
                        required property int index
                        width: grid.cellWidth
                        height: grid.cellHeight
                        paneType: root.panes[index].type
                        title: root.panes[index].title
                        editMode: root.editMode
                        expanded: false
                        sessions: root.sessions
                        activeSessionId: root.activeSessionId
                        onSessionOpened: (label, command, kind) => root.openSession(label, command, kind)
                        onSessionClosed: (id) => root.closeSession(id)
                        onNewLocalSessionRequested: root.newLocalSession()
                        onExpandRequested: { root.expanded = index; root.editMode = false }
                        onCloseRequested: root.removePane(index)
                        onMoveRequested: (direction) => root.movePane(index, index + direction)
                    }
                }
            }

            // ---- one pane, enlarged
            DashboardPane {
                id: enlarged
                anchors.fill: parent
                anchors.margins: Kirigami.Units.gridUnit
                visible: root.expanded >= 0 && root.expanded < root.panes.length
                paneType: visible ? root.panes[root.expanded].type : ""
                title: visible ? root.panes[root.expanded].title : ""
                expanded: true
                editMode: false
                sessions: root.sessions
                activeSessionId: root.activeSessionId
                onSessionOpened: (label, command, kind) => root.openSession(label, command, kind)
                onSessionClosed: (id) => root.closeSession(id)
                onNewLocalSessionRequested: root.newLocalSession()
                onExpandRequested: root.expanded = -1
                onCloseRequested: root.removePane(root.expanded)
            }

            // ---- empty state, only when every pane was removed
            Column {
                anchors.centerIn: parent
                spacing: Kirigami.Units.smallSpacing
                visible: root.panes.length === 0
                Controls.Label {
                    anchors.horizontalCenter: parent.horizontalCenter
                    text: "This desktop is empty"
                    color: root.cText
                    font.pixelSize: 18
                }
                Controls.Button {
                    anchors.horizontalCenter: parent.horizontalCenter
                    text: "Add a pane"
                    icon.name: "list-add"
                    onClicked: addMenu.popup()
                }
            }
        }

    // ------------------------------------------------------------------- menus
    Controls.Menu {
        id: addMenu
        Controls.MenuItem { text: "Monitor";   icon.name: "utilities-system-monitor"; onTriggered: root.addPane("monitor") }
        Controls.MenuItem { text: "Console";   icon.name: "utilities-terminal";       onTriggered: root.addPane("console") }
        Controls.MenuItem { text: "Logs";      icon.name: "text-x-generic";           onTriggered: root.addPane("logs") }
        Controls.MenuItem { text: "SSH hosts"; icon.name: "network-server";           onTriggered: root.addPane("ssh") }
        Controls.MenuItem { text: "Clock";     icon.name: "clock";                    onTriggered: root.addPane("clock") }
        Controls.MenuItem { text: "Shortcuts"; icon.name: "view-grid";                onTriggered: root.addPane("shortcuts") }
    }

    // right-click anywhere on the surface: the desktop's own menu
    MouseArea {
        anchors.fill: parent
        acceptedButtons: Qt.RightButton
        z: -1
        onClicked: desktopMenu.popup()
    }

    Controls.Menu {
        id: desktopMenu
        Controls.MenuItem {
            text: root.editMode ? "Done editing" : "Edit layout"
            icon.name: "configure"
            onTriggered: root.editMode = !root.editMode
        }
        Controls.MenuItem { text: "Add pane"; icon.name: "list-add"; onTriggered: addMenu.popup() }
        Controls.MenuSeparator { }
        Controls.MenuItem { text: "Desktop settings"; icon.name: "preferences-desktop"; onTriggered: root.run("systemsettings6 kcm_plasmashell") }
        Controls.MenuSeparator { }
        Controls.MenuItem { text: "Leave the Samurai desktop"; icon.name: "go-home"; onTriggered: root.disableRequested() }
    }

    // --------------------------------------------------------------- run helper
    P5Support.DataSource {
        id: runner
        engine: "executable"
        onNewData: (source, data) => { }
    }

    function run(command) {
        runner.connectSource("sh -c " + JSON.stringify("setsid " + command + " >/dev/null 2>&1 &"))
    }
}
