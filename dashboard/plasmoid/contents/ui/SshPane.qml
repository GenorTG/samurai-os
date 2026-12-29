/*
SPDX-FileCopyrightText: 2026 Samurai OS contributors
SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

SSH hosts: a terminal-first connection manager.

A store at ~/.config/samurai/connections.json (favourites, groups, jump host, agent forwarding,
a command to run after login, per-host saved commands) with: type-to-connect (user@host:port, Enter),
online dots, one-click connect, "Run" menu (htop, btop, tmux, logs, any command you save) that opens
a tab straight into that tool on the remote machine, files over sftp, a key picker built from
~/.ssh, and Discover: tailnet machines, known_hosts and ~/.ssh/config. Every connection is a
console tab on the desktop, so several hosts can be live at once.
*/
import QtQuick
import QtQuick.Window
import QtQuick.Controls
import QtQuick.Controls as Controls
import QtQuick.Layouts
import org.kde.kirigami as Kirigami
import org.kde.plasma.plasma5support as P5Support
import "../code/tag.js" as Tag

ColumnLayout {
    id: root
    spacing: Kirigami.Units.smallSpacing

    DesktopPalette { id: pal }

    property var connections: []
    property var keys: []             // [{path, type, comment}]
    property var tailnet: []          // [{name, addr, up, os}]
    property var known: []            // [{host, port}]
    property var online: ({})         // "host:port" -> true/false
    property string mode: "list"      // list | form | discover
    property string discoverTab: "tailscale"
    property string filter: ""
    property bool loading: true
    readonly property string store: ".config/samurai/connections.json"

    readonly property string statePath: Qt.resolvedUrl("../code/state.sh").toString().replace(/^file:\/\//, "")
    readonly property string scriptPath: Qt.resolvedUrl("../code/ssh.sh").toString().replace(/^file:\/\//, "")

    signal connectRequested(string command, string label)
    property int draftRev: 0

    // ---------------------------------------------------------------- persistence
    P5Support.DataSource {
        id: io
        engine: "executable"
        onNewData: (source, data) => {
            disconnectSource(source)  // one-shot: a source left connected never runs the same command again
            if (source.indexOf("cat ~/" + root.store) >= 0)
                root.load((data["stdout"] || "{}").trim())
            // the path is quoted (sh "/…/ssh.sh" import): matching "ssh.sh import" never
            // hit, so import did nothing (QA 2026-12-06)
            else if (/ssh\.sh"? import$/.test(source))
                root.absorbImport((data["stdout"] || ""))
            else if (/ssh\.sh"? keys$/.test(source))
                root.keys = (data["stdout"] || "").trim().split("\n").filter(l => l !== "").map(l => {
                    const f = l.split("|"); return { path: f[0], type: f[1] || "", comment: f[2] || "" } })
            else if (/ssh\.sh"? tailscale$/.test(source))
                root.tailnet = (data["stdout"] || "").trim().split("\n").filter(l => l !== "").map(l => {
                    const f = l.split("|"); return { name: f[0], addr: f[1], up: f[2] === "up", os: f[3] || "" } })
            else if (/ssh\.sh"? known$/.test(source))
                root.known = (data["stdout"] || "").trim().split("\n").filter(l => l !== "").map(l => {
                    const f = l.split("|"); return { host: f[0], port: f[1] || "22" } })
            else if (source.indexOf("probe-many") >= 0) {
                const next = {}
                for (const l of (data["stdout"] || "").trim().split("\n")) {
                    const f = l.split("|")
                    if (f.length >= 3) next[f[0] + ":" + f[1]] = f[2] === "up"
                }
                root.online = next
            }
        }
    }

    function load(text) {
        root.loading = false
        try {
            const data = JSON.parse(text)
            if (Array.isArray(data.connections))
                root.connections = data.connections
        } catch (e) {
            root.connections = []
        }
    }

    function save() {
        const text = JSON.stringify({ connections: root.connections })
        if (Tag.stage("~/" + root.store, text)) {
            io.connectSource("sh " + JSON.stringify(root.statePath) + " commit " + JSON.stringify("~/" + root.store)
                             + " " + Tag.slotOf("~/" + root.store) + " #" + Tag.next())
            return
        }
        io.connectSource("sh " + JSON.stringify(root.statePath) + " write " +
                         JSON.stringify("~/" + root.store) + " " +
                         JSON.stringify(JSON.stringify({ connections: root.connections })))
    }

    // The grid copy and the full-screen copy of this widget are two instances: re-read the
    // store (a file read, no process) so a change made in one shows in the other (the grid
    // still showed an unpinned app, QA 2026-12-06).
    DesktopState { id: storeHome; interval: 600000 }
    property string lastStore: ""
    Timer {
        interval: 3000
        running: storeHome.homeDir !== "" && root.visible
        repeat: true
        onTriggered: {
            const xhr = new XMLHttpRequest()
            xhr.onreadystatechange = function () {
                if (xhr.readyState !== XMLHttpRequest.DONE) return
                const t = (xhr.responseText || "").trim()
                if (t !== "" && t !== root.lastStore) {
                    root.lastStore = t
                    root.load(t)
                }
            }
            xhr.open("GET", "file://" + storeHome.homeDir + "/" + root.store)
            xhr.send()
        }
    }

    Component.onCompleted: io.connectSource("sh -c 'cat ~/" + root.store + " 2>/dev/null || true'")

    // ---------------------------------------------------------------- derived lists
    readonly property var presets: [
        { label: "htop",                  cmd: "htop" },
        { label: "btop",                  cmd: "btop" },
        { label: "tmux (attach or start)", cmd: "tmux new-session -A -s main" },
        { label: "Logs (journalctl -f)",  cmd: "journalctl -f" },
        { label: "GPU (nvtop)",           cmd: "nvtop" },
        { label: "Docker containers",     cmd: "docker ps -a" },
        { label: "Disk usage",            cmd: "df -h" }
    ]
    function looksLikeTarget(t) { return /^([A-Za-z0-9._-]+@)?[A-Za-z0-9._-]+(:[0-9]{1,5})?$/.test(t.trim()) }
    function groupsList() {
        const g = {}
        root.connections.forEach(c => { if (c.group) g[c.group] = true })
        return Object.keys(g).sort()
    }
    readonly property var visibleConnections: {
        const needle = root.filter.toLowerCase()
        const list = root.connections.filter(c => needle === "" ||
            (c.name + " " + c.host + " " + (c.user || "") + " " + (c.group || "")).toLowerCase().indexOf(needle) >= 0)
        return list.map(c => Object.assign({}, c, { section: c.favorite ? "★ Favourites" : (c.group || "Hosts") }))
            .sort((a, b) => {
                const sa = a.favorite ? "" : a.section.toLowerCase()
                const sb = b.favorite ? "" : b.section.toLowerCase()
                if (sa !== sb) return sa < sb ? -1 : 1
                return a.name.toLowerCase() < b.name.toLowerCase() ? -1 : 1
            })
    }
    readonly property bool canQuickConnect: root.filter.trim() !== "" && root.looksLikeTarget(root.filter)
        && !root.connections.some(c => c.name.toLowerCase() === root.filter.trim().toLowerCase())

    // ---------------------------------------------------------------- operations
    function newId() {
        return "c" + Date.now().toString(36) + Math.floor(Math.random() * 1000).toString(36)
    }
    function q(s) { return "'" + String(s).replace(/'/g, "'\\''") + "'" }
    function plainWord(s) { return /^[A-Za-z0-9_@%+=:,.\/~-]+$/.test(s) ? s : q(s) }
    function byId(id) { return root.connections.find(c => c.id === id) }
    function target(c) { return (c.user ? c.user + "@" : "") + c.host }

    // the ssh command line of a connection; `remote` runs that command on the machine (a tty is forced)
    function commandFor(c, remote) {
        const a = ["ssh"]
        if (c.port && String(c.port) !== "22") a.push("-p", String(c.port))
        if (c.identity) a.push("-i", root.plainWord(c.identity))
        const jump = c.jump ? root.byId(c.jump) : null
        if (jump) a.push("-J", root.target(jump) + (jump.port && String(jump.port) !== "22" ? ":" + jump.port : ""))
        if (c.agent) a.push("-A")
        const run = remote !== undefined ? remote : (c.startup || "")
        if (run !== "") a.push("-t")
        a.push(root.plainWord(root.target(c)))
        if (run !== "") a.push(root.q(run))
        return a.join(" ")
    }
    function touch(c) {
        const next = root.connections.map(x => x.id === c.id ? Object.assign({}, x, { last: Date.now() }) : x)
        root.connections = next
        root.save()
    }
    function connect(c, remote, label) {
        root.touch(c)
        root.connectRequested(root.commandFor(c, remote), label || c.name || c.host)
    }
    function quickConnect(text) {
        const m = text.trim().match(/^(?:([A-Za-z0-9._-]+)@)?([A-Za-z0-9._-]+)(?::([0-9]{1,5}))?$/)
        if (!m) return
        const c = { id: "", name: m[2], host: m[2], user: m[1] || "", port: m[3] || "22", identity: "" }
        root.connectRequested(root.commandFor(c), text.trim())
        root.status = "connecting to " + text.trim() + " — press Save in the menu to keep it"
    }
    function saveQuick(text) {
        const m = text.trim().match(/^(?:([A-Za-z0-9._-]+)@)?([A-Za-z0-9._-]+)(?::([0-9]{1,5}))?$/)
        if (!m) return
        root.upsert({ id: root.newId(), name: m[2], host: m[2], user: m[1] || "", port: m[3] || "22",
                      identity: "", group: "", notes: "" })
        root.filter = ""
    }
    function upsert(entry) {
        const next = root.connections.slice()
        const index = next.findIndex((c) => c.id === entry.id)
        if (index >= 0) next[index] = entry; else next.push(entry)
        root.connections = next
        root.save()
        root.probeAll()
    }
    function remove(id) {
        root.connections = root.connections.filter((c) => c.id !== id)
        root.save()
    }
    function toggleFavourite(c) {
        root.upsert(Object.assign({}, c, { favorite: !c.favorite }))
    }
    function addCommand(c, label, cmd) {
        const cmds = (c.cmds || []).concat([{ label: label, cmd: cmd }])
        root.upsert(Object.assign({}, c, { cmds: cmds }))
    }
    function files(c) {
        const url = "sftp://" + root.target(c) + (c.port && String(c.port) !== "22" ? ":" + c.port : "")
        clip.connectSource("sh -c " + JSON.stringify("setsid xdg-open " + root.q(url) + " >/dev/null 2>&1 &"))
    }
    function copyCommand(c) {
        const cmd = root.commandFor(c)
        clip.connectSource("sh -c " + JSON.stringify("printf '%s' " + root.q(cmd)
            + " | wl-copy 2>/dev/null || printf '%s' " + root.q(cmd) + " | xclip -selection clipboard 2>/dev/null"))
        root.status = "command copied"
    }
    function importConfig() { io.connectSource("sh " + JSON.stringify(root.scriptPath) + " import") }
    function absorbImport(stdout) {
        const lines = stdout.trim().split("\n").filter((l) => l !== "")
        const next = root.connections.slice()
        let added = 0
        for (const line of lines) {
            const parts = line.split("|")
            if (parts.length < 3) continue
            const name = parts[0]
            if (next.some((c) => c.name === name)) continue
            next.push({ id: root.newId(), name: name, host: parts[1] || name, user: parts[2] || "",
                        port: parts[3] || "22", identity: parts[4] || "", group: "ssh config", notes: "" })
            added++
        }
        if (added > 0) { root.connections = next; root.save(); root.probeAll() }
        root.status = added === 0 ? "nothing new in ~/.ssh/config" : added + " added from ~/.ssh/config"
    }
    function addDiscovered(name, host, port, group) {
        if (root.connections.some(c => c.host === host && String(c.port || "22") === String(port))) {
            root.status = name + " is already in the list"
            return
        }
        root.upsert({ id: root.newId(), name: name, host: host, user: "", port: String(port), identity: "",
                      group: group, notes: "" })
        root.status = name + " added"
    }
    function isAdded(host, port) {
        return root.connections.some(c => c.host === host && String(c.port || "22") === String(port))
    }

    // reachability dots: one process, all hosts in parallel
    function safeHost(h) { return /^[A-Za-z0-9._:-]+$/.test(h) }
    function probeAll() {
        const lines = root.connections.filter(c => root.safeHost(c.host) && /^[0-9]{1,5}$/.test(String(c.port || "22")))
            .map(c => c.host + "|" + (c.port || "22"))
        if (lines.length === 0) return
        io.connectSource("sh -c " + JSON.stringify("printf '%s\\n' " + lines.map(l => "'" + l + "'").join(" ")
            + " | sh " + JSON.stringify(root.scriptPath) + " probe-many #" + Tag.next()))
    }
    Timer {
        interval: 30000
        running: root.visible && root.mode === "list"
        repeat: true
        triggeredOnStart: true
        onTriggered: root.probeAll()
    }
    function refreshKeys() { io.connectSource("sh " + JSON.stringify(root.scriptPath) + " keys") }
    function openDiscover() {
        root.mode = "discover"
        io.connectSource("sh " + JSON.stringify(root.scriptPath) + " tailscale")
        io.connectSource("sh " + JSON.stringify(root.scriptPath) + " known")
    }

    property string status: ""

    P5Support.DataSource {
        id: clip
        engine: "executable"
        onNewData: (source, data) => disconnectSource(source)
    }

    // ------------------------------------------------------------------ editing
    property var draft: null
    readonly property bool editing: root.mode === "form"

    function startNew() {
        root.draft = { id: root.newId(), name: "", host: "", user: "", port: "22", identity: "",
                       group: "", notes: "", jump: "", agent: false, startup: "", favorite: false }
        root.filter = ""
        root.refreshKeys()
        root.mode = "form"
        Qt.callLater(() => { if (nameField.Window.window) nameField.Window.window.requestActivate(); nameField.forceActiveFocus() })
    }
    function startEdit(c) {
        root.draft = Object.assign({}, c)
        root.refreshKeys()
        root.mode = "form"
        Qt.callLater(() => { if (nameField.Window.window) nameField.Window.window.requestActivate(); nameField.forceActiveFocus() })
    }
    function closeForm() { root.draft = null; root.mode = "list" }
    function commitDraft() {
        if (root.draft === null) return
        const entry = Object.assign({}, root.draft)
        if (entry.host.trim() === "") return
        if (entry.name.trim() === "") entry.name = entry.host.trim()
        root.upsert(entry)
        root.closeForm()
    }

    // ------------------------------------------------------------------- header
    RowLayout {
        Layout.fillWidth: true
        spacing: Kirigami.Units.smallSpacing
        visible: root.mode !== "form"

        Controls.TextField {
            id: filterField
            Layout.fillWidth: true
            Layout.preferredHeight: pal.gw(28)
            placeholderText: "Find a host, or type user@host[:port] and press Enter"
            font.pixelSize: pal.fw(11)
            text: root.filter
            onTextChanged: root.filter = text
            onAccepted: {
                if (root.visibleConnections.length > 0 && !root.canQuickConnect) root.connect(root.visibleConnections[0])
                else if (root.canQuickConnect) root.quickConnect(root.filter)
            }
        }
        Controls.ToolButton {
            Layout.preferredHeight: pal.gw(28)
            text: "New"
            icon.name: "list-add"
            font.pixelSize: pal.fw(11)
            Tip { shown: parent.hovered; text: "Add a host by hand" }
            onClicked: root.startNew()
        }
        Controls.ToolButton {
            Layout.preferredHeight: pal.gw(28)
            text: root.mode === "discover" ? "Back" : "Discover"
            icon.name: root.mode === "discover" ? "go-previous" : "edit-find"
            font.pixelSize: pal.fw(11)
            Tip { shown: parent.hovered; text: "Find hosts: tailnet machines, known_hosts, ~/.ssh/config" }
            onClicked: root.mode === "discover" ? root.mode = "list" : root.openDiscover()
        }
    }

    Controls.Label {
        Layout.fillWidth: true
        visible: root.status !== ""
        text: root.status
        color: pal.dim
        font.pixelSize: pal.fw(10)
        elide: Text.ElideRight
        Timer {
            interval: 7000
            running: root.status !== ""
            onTriggered: root.status = ""
        }
    }

    // type-to-connect row
    Rectangle {
        Layout.fillWidth: true
        Layout.preferredHeight: pal.gw(38)
        visible: root.mode === "list" && root.canQuickConnect
        radius: pal.r(8)
        color: pal.surfaceHi
        border.width: 1
        border.color: pal.accent
        RowLayout {
            anchors.fill: parent
            anchors.margins: 6
            spacing: 8
            Controls.Label {
                Layout.fillWidth: true
                text: "Connect to  " + root.filter.trim()
                color: pal.text
                font.pixelSize: pal.fw(12)
                font.bold: true
                elide: Text.ElideRight
            }
            Controls.Button { text: "Connect"; implicitHeight: pal.gw(26); font.pixelSize: pal.fw(10); highlighted: true; onClicked: root.quickConnect(root.filter) }
            Controls.Button { text: "Save host"; implicitHeight: pal.gw(26); font.pixelSize: pal.fw(10); onClicked: root.saveQuick(root.filter) }
        }
    }

    // --------------------------------------------------------------------- list
    ListView {
        id: list
        Layout.fillWidth: true
        Layout.fillHeight: true
        clip: true
        spacing: 3
        visible: root.mode === "list"
        model: root.visibleConnections
        boundsBehavior: Flickable.StopAtBounds
        Controls.ScrollBar.vertical: SlimScrollBar {}
        rightMargin: 10
        section.property: "section"
        section.delegate: Controls.Label {
            required property string section
            width: list.width - 10
            height: pal.gw(22)
            verticalAlignment: Text.AlignBottom
            text: section
            color: pal.dim
            font.pixelSize: pal.fw(9)
            font.letterSpacing: 0.8
            font.capitalization: Font.AllUppercase
        }

        delegate: Rectangle {
            id: row
            required property var modelData
            readonly property bool up: root.online[modelData.host + ":" + (modelData.port || "22")] === true
            readonly property bool known: (modelData.host + ":" + (modelData.port || "22")) in root.online
            width: list.width - 10
            height: pal.gw(46)
            radius: pal.r(8)
            color: rowMouse.containsMouse ? pal.surfaceHi : pal.sunken
            border.width: 0

            MouseArea {
                id: rowMouse
                anchors.fill: parent
                hoverEnabled: true
                acceptedButtons: Qt.LeftButton | Qt.RightButton
                onDoubleClicked: root.connect(row.modelData)
                onClicked: (mouse) => { if (mouse.button === Qt.RightButton) moreMenu.popup() }
            }

            SmartMenu {
                id: runMenu
                Repeater {
                    model: root.presets
                    delegate: Controls.MenuItem {
                        required property var modelData
                        text: modelData.label
                        onTriggered: root.connect(row.modelData, modelData.cmd, row.modelData.name + " · " + modelData.cmd.split(" ")[0])
                    }
                }
                Controls.MenuSeparator { visible: (row.modelData.cmds || []).length > 0 }
                Repeater {
                    model: row.modelData.cmds || []
                    delegate: Controls.MenuItem {
                        required property var modelData
                        text: modelData.label
                        onTriggered: root.connect(row.modelData, modelData.cmd, row.modelData.name + " · " + modelData.label)
                    }
                }
                Controls.MenuSeparator {}
                Controls.MenuItem {
                    text: "Run a command…"
                    icon.name: "utilities-terminal"
                    onTriggered: { cmdPrompt.target = row.modelData; cmdPrompt.visible = true; cmdField.text = ""; cmdField.forceActiveFocus() }
                }
            }
            SmartMenu {
                id: moreMenu
                Controls.MenuItem { text: "Connect"; icon.name: "network-connect"; onTriggered: root.connect(row.modelData) }
                Controls.MenuItem { text: "Files (sftp)"; icon.name: "folder-remote"; onTriggered: root.files(row.modelData) }
                Controls.MenuItem { text: "Copy ssh command"; icon.name: "edit-copy"; onTriggered: root.copyCommand(row.modelData) }
                Controls.MenuItem {
                    text: row.modelData.favorite ? "Remove from favourites" : "Add to favourites"
                    icon.name: "starred-symbolic"
                    onTriggered: root.toggleFavourite(row.modelData)
                }
                Controls.MenuSeparator {}
                Controls.MenuItem { text: "Edit…"; icon.name: "document-edit"; onTriggered: root.startEdit(row.modelData) }
                Controls.MenuItem { text: "Delete"; icon.name: "edit-delete"; onTriggered: root.remove(row.modelData.id) }
            }

            RowLayout {
                anchors.fill: parent
                anchors.leftMargin: 10
                anchors.rightMargin: 6
                spacing: 8

                Rectangle {
                    width: pal.gw(8); height: pal.gw(8); radius: height / 2
                    color: !row.known ? pal.faint : (row.up ? pal.positive : pal.negative)
                    Tip { shown: dotHover.hovered; text: !row.known ? "not checked yet" : (row.up ? "reachable" : "not reachable") }
                    HoverHandler { id: dotHover }
                }
                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: -2
                    Controls.Label {
                        Layout.fillWidth: true
                        text: (row.modelData.favorite ? "★ " : "") + row.modelData.name
                        color: pal.text; font.pixelSize: pal.fw(12); font.bold: true; elide: Text.ElideRight
                    }
                    Controls.Label {
                        Layout.fillWidth: true
                        text: root.target(row.modelData)
                              + (row.modelData.port && String(row.modelData.port) !== "22" ? ":" + row.modelData.port : "")
                              + (row.modelData.jump && root.byId(row.modelData.jump) ? "  via " + root.byId(row.modelData.jump).name : "")
                        color: pal.dim; font.pixelSize: pal.fw(9); font.family: "monospace"; elide: Text.ElideRight
                    }
                }
                Controls.Button {
                    implicitHeight: pal.gw(26)
                    font.pixelSize: pal.fw(10)
                    text: "Run"
                    icon.name: "utilities-terminal"
                    onClicked: runMenu.popup()
                    Tip { shown: parent.hovered; text: "Open a tool on that machine: htop, tmux, logs, your own commands" }
                }
                Controls.Button {
                    implicitHeight: pal.gw(26)
                    font.pixelSize: pal.fw(10)
                    text: "Connect"
                    icon.name: "network-connect"
                    highlighted: true
                    onClicked: root.connect(row.modelData)
                }
                Controls.ToolButton {
                    implicitWidth: pal.gw(26); implicitHeight: pal.gw(26)
                    icon.name: "overflow-menu"
                    icon.width: pal.gw(14); icon.height: pal.gw(14)
                    display: Controls.AbstractButton.IconOnly
                    onClicked: moreMenu.popup()
                }
            }
        }

        Controls.Label {
            anchors.centerIn: parent
            visible: root.mode === "list" && root.visibleConnections.length === 0 && !root.loading && !root.canQuickConnect
            text: root.filter === ""
                  ? "No hosts yet.\nPress Discover to pick from your tailnet, known_hosts or ~/.ssh/config,\nor type user@host above and press Enter."
                  : "Nothing matches “" + root.filter + "”"
            color: pal.dim
            font.pixelSize: pal.fw(11)
            width: parent.width - 20
            horizontalAlignment: Text.AlignHCenter
            wrapMode: Text.WordWrap
        }
    }

    // a one-off command on a host
    Rectangle {
        id: cmdPrompt
        property var target: null
        Layout.fillWidth: true
        Layout.preferredHeight: pal.gw(38)
        visible: false
        radius: pal.r(8)
        color: pal.surfaceHi
        border.width: 1
        border.color: pal.accent
        RowLayout {
            anchors.fill: parent
            anchors.margins: 6
            spacing: 6
            Controls.Label { text: cmdPrompt.target ? cmdPrompt.target.name + " $" : ""; color: pal.dim; font.pixelSize: pal.fw(11); font.family: "monospace" }
            Controls.TextField {
                id: cmdField
                Layout.fillWidth: true
                Layout.preferredHeight: pal.gw(26)
                font.pixelSize: pal.fw(11)
                font.family: "monospace"
                placeholderText: "command to run there (opens in a new tab)"
                onAccepted: {
                    if (text.trim() === "" || !cmdPrompt.target) return
                    root.connect(cmdPrompt.target, text.trim(), cmdPrompt.target.name + " · " + text.trim().split(" ")[0])
                    cmdPrompt.visible = false
                }
                Keys.onEscapePressed: cmdPrompt.visible = false
            }
            Controls.Button {
                text: "Save"
                implicitHeight: pal.gw(26)
                font.pixelSize: pal.fw(10)
                enabled: cmdField.text.trim() !== ""
                Tip { shown: parent.hovered; text: "Keep it in this host's Run menu" }
                onClicked: { root.addCommand(cmdPrompt.target, cmdField.text.trim().split(" ").slice(0, 3).join(" "), cmdField.text.trim()); cmdPrompt.visible = false }
            }
            Controls.ToolButton { icon.name: "dialog-close"; display: Controls.AbstractButton.IconOnly; onClicked: cmdPrompt.visible = false }
        }
    }

    // ----------------------------------------------------------------- discover
    ColumnLayout {
        Layout.fillWidth: true
        Layout.fillHeight: true
        visible: root.mode === "discover"
        spacing: 4

        RowLayout {
            Layout.fillWidth: true
            Repeater {
                model: [{ id: "tailscale", label: "Tailnet" }, { id: "known", label: "Known hosts" }, { id: "config", label: "~/.ssh/config" }]
                delegate: Controls.ToolButton {
                    required property var modelData
                    text: modelData.label
                    checkable: true
                    checked: root.discoverTab === modelData.id
                    font.pixelSize: pal.fw(11)
                    onClicked: { root.discoverTab = modelData.id; if (modelData.id === "config") root.importConfig() }
                }
            }
            Item { Layout.fillWidth: true }
            Controls.Button {
                visible: root.discoverTab === "tailscale"
                text: "Add all online"
                implicitHeight: pal.gw(26)
                font.pixelSize: pal.fw(10)
                onClicked: root.tailnet.filter(t => t.up && (t.os === "linux" || t.os === "macOS")).forEach(t => root.addDiscovered(t.name, t.addr, 22, "Tailnet"))
            }
        }
        ListView {
            Layout.fillWidth: true
            Layout.fillHeight: true
            clip: true
            spacing: 3
            visible: root.discoverTab !== "config"
            model: root.discoverTab === "tailscale" ? root.tailnet : root.known
            boundsBehavior: Flickable.StopAtBounds
            Controls.ScrollBar.vertical: SlimScrollBar {}
            rightMargin: 10
            delegate: Rectangle {
                id: drow
                required property var modelData
                readonly property bool isTail: root.discoverTab === "tailscale"
                readonly property string host: isTail ? modelData.addr : modelData.host
                readonly property string port: isTail ? "22" : modelData.port
                readonly property string label: isTail ? modelData.name : modelData.host
                width: ListView.view.width - 10
                height: pal.gw(40)
                radius: pal.r(8)
                color: pal.sunken
                border.width: 0
                RowLayout {
                    anchors.fill: parent
                    anchors.leftMargin: 10
                    anchors.rightMargin: 6
                    spacing: 8
                    Rectangle { visible: drow.isTail; width: pal.gw(8); height: pal.gw(8); radius: height / 2; color: drow.modelData.up ? pal.positive : pal.faint }
                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: -2
                        Controls.Label { Layout.fillWidth: true; text: drow.label; color: pal.text; font.pixelSize: pal.fw(12); font.bold: true; elide: Text.ElideRight }
                        Controls.Label {
                            Layout.fillWidth: true
                            text: drow.host + (drow.port !== "22" ? ":" + drow.port : "") + (drow.isTail ? "  ·  " + drow.modelData.os : "")
                            color: pal.dim; font.pixelSize: pal.fw(9); font.family: "monospace"; elide: Text.ElideRight
                        }
                    }
                    Controls.Button {
                        text: "Connect"; implicitHeight: pal.gw(26); font.pixelSize: pal.fw(10)
                        onClicked: root.quickConnect(drow.host + (drow.port !== "22" ? ":" + drow.port : ""))
                    }
                    Controls.Button {
                        text: root.isAdded(drow.host, drow.port) ? "Added" : "Add"
                        enabled: !root.isAdded(drow.host, drow.port)
                        implicitHeight: pal.gw(26); font.pixelSize: pal.fw(10); highlighted: true
                        onClicked: root.addDiscovered(drow.label, drow.host, drow.port, drow.isTail ? "Tailnet" : "Discovered")
                    }
                }
            }
            Controls.Label {
                anchors.centerIn: parent
                visible: parent.count === 0
                text: root.discoverTab === "tailscale" ? "No tailnet machines found (is Tailscale connected?)" : "No hosts in known_hosts"
                color: pal.dim
                font.pixelSize: pal.fw(11)
            }
        }
        Controls.Label {
            visible: root.discoverTab === "config"
            Layout.fillWidth: true
            text: "Hosts from ~/.ssh/config (and the files it includes) are added to the list when you open this tab."
            color: pal.dim
            font.pixelSize: pal.fw(11)
            wrapMode: Text.WordWrap
        }
        Item { Layout.fillHeight: true; visible: root.discoverTab === "config" }
    }

    // -------------------------------------------------------------------- editor
    // A form, not a dialog: a dialog opens its own window, and this pane lives in the
    // desktop window -- the always-bottom layer KWin never raises, so the dialog would be
    // drawn behind the desktop. The pane swaps its list for the form instead.
    Controls.ScrollView {
        rightPadding: 10   // a gutter for the bar: it never sits on the content
        Controls.ScrollBar.vertical: SlimScrollBar {}
        Layout.fillWidth: true
        Layout.fillHeight: true
        visible: root.mode === "form" && root.draft !== null
        clip: true

        ColumnLayout {
            width: root.width - 24
            spacing: 6

            Controls.Label {
                Layout.fillWidth: true
                text: root.draft && root.connections.some((c) => c.id === root.draft.id) ? "Edit host" : "New host"
                color: pal.text; font.pixelSize: pal.fw(12); font.bold: true
            }
            Controls.TextField {
                id: nameField
                Layout.fillWidth: true
                placeholderText: "Name (optional)"
                text: root.draft ? root.draft.name : ""
                onTextChanged: if (root.draft) { root.draft.name = text; root.draftRev++ }
                onAccepted: root.commitDraft()
            }
            Controls.TextField {
                Layout.fillWidth: true
                placeholderText: "Host (name or IP)"
                text: root.draft ? root.draft.host : ""
                onTextChanged: if (root.draft) { root.draft.host = text; root.draftRev++ }
                onAccepted: root.commitDraft()
            }
            RowLayout {
                Layout.fillWidth: true
                spacing: 6
                Controls.TextField {
                    Layout.fillWidth: true
                    placeholderText: "User"
                    text: root.draft ? root.draft.user : ""
                    onTextChanged: if (root.draft) { root.draft.user = text; root.draftRev++ }
                    onAccepted: root.commitDraft()
                }
                Controls.TextField {
                    Layout.preferredWidth: pal.gw(70)
                    placeholderText: "Port"
                    inputMethodHints: Qt.ImhDigitsOnly
                    text: root.draft ? root.draft.port : "22"
                    onTextChanged: if (root.draft) { root.draft.port = text; root.draftRev++ }
                    onAccepted: root.commitDraft()
                }
            }

            Controls.Label { text: "Key"; color: pal.dim; font.pixelSize: pal.fw(9) }
            Controls.ComboBox {
                id: keyBox
                Layout.fillWidth: true
                readonly property var items: [{ text: "Default (ssh and the agent decide)", value: "" }]
                    .concat(root.keys.map(k => ({ text: k.path.replace(/^.*\//, "") + "   " + k.type + (k.comment ? " · " + k.comment : ""), value: k.path })))
                    .concat([{ text: "Another file…", value: "__other__" }])
                model: items.map(i => i.text)
                currentIndex: {
                    root.draftRev
                    const id = root.draft ? root.draft.identity : ""
                    if (!id) return 0
                    const at = items.findIndex(i => i.value === id)
                    return at >= 0 ? at : items.length - 1
                }
                onActivated: (i) => {
                    if (!root.draft) return
                    const v = items[i].value
                    root.draft.identity = v === "__other__" ? (root.draft.identity || "~/.ssh/") : v
                    root.draftRev++
                }
            }
            Controls.TextField {
                Layout.fillWidth: true
                visible: root.draftRev >= 0 && root.draft !== null && root.draft.identity !== ""
                         && !root.keys.some(k => k.path === root.draft.identity)
                placeholderText: "Path of the key file"
                text: root.draft ? root.draft.identity : ""
                onTextChanged: if (root.draft && text !== root.draft.identity) { root.draft.identity = text; root.draftRev++ }
                onAccepted: root.commitDraft()
            }

            Controls.Label { text: "Group"; color: pal.dim; font.pixelSize: pal.fw(9) }
            Controls.ComboBox {
                Layout.fillWidth: true
                editable: true
                model: [""].concat(root.groupsList())
                editText: root.draft ? root.draft.group : ""
                onEditTextChanged: if (root.draft && root.draft.group !== editText) { root.draft.group = editText; root.draftRev++ }
                onActivated: (i) => { if (root.draft) { root.draft.group = model[i]; root.draftRev++ } }
            }

            Controls.Label { text: "Jump through (ProxyJump)"; color: pal.dim; font.pixelSize: pal.fw(9) }
            Controls.ComboBox {
                Layout.fillWidth: true
                readonly property var others: root.connections.filter(c => root.draft && c.id !== root.draft.id)
                model: ["None"].concat(others.map(c => c.name))
                currentIndex: {
                    root.draftRev
                    if (!root.draft || !root.draft.jump) return 0
                    const at = others.findIndex(c => c.id === root.draft.jump)
                    return at >= 0 ? at + 1 : 0
                }
                onActivated: (i) => { if (root.draft) { root.draft.jump = i === 0 ? "" : others[i - 1].id; root.draftRev++ } }
            }

            Controls.TextField {
                Layout.fillWidth: true
                placeholderText: "Run after login (e.g. tmux new-session -A -s main), optional"
                font.family: "monospace"
                text: root.draft ? (root.draft.startup || "") : ""
                onTextChanged: if (root.draft) { root.draft.startup = text; root.draftRev++ }
                onAccepted: root.commitDraft()
            }
            Controls.CheckBox {
                text: "Forward my ssh agent (-A)"
                checked: root.draft ? root.draft.agent === true : false
                onToggled: if (root.draft) { root.draft.agent = checked; root.draftRev++ }
            }
            Controls.CheckBox {
                text: "Favourite"
                checked: root.draft ? root.draft.favorite === true : false
                onToggled: if (root.draft) { root.draft.favorite = checked; root.draftRev++ }
            }
        }
    }

    // Actions stay outside the scroller: the pane can be a quarter of the screen, and a
    // Save button below the fold is a form you cannot finish.
    RowLayout {
        Layout.fillWidth: true
        visible: root.mode === "form"
        spacing: 8
        Controls.Button { text: "Cancel"; font.pixelSize: pal.fw(11); onClicked: root.closeForm() }
        Controls.Button {
            visible: root.draft !== null && root.connections.some((c) => c.id === root.draft.id)
            text: "Delete"
            font.pixelSize: pal.fw(11)
            onClicked: { const id = root.draft.id; root.closeForm(); root.remove(id) }
        }
        Item { Layout.fillWidth: true }
        Controls.Button {
            text: "Save"
            font.pixelSize: pal.fw(11)
            highlighted: true
            enabled: root.draftRev >= 0 && root.draft !== null && root.draft.host.trim() !== ""
            onClicked: root.commitDraft()
        }
    }

}
