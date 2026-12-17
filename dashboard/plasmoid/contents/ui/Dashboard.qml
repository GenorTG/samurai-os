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
    // Every colour comes from the active KDE colour scheme. See Palette.qml.
    DesktopPalette { id: pal }

    readonly property color cBg: pal.bg
    readonly property color cSurface: pal.surface
    readonly property color cSurfaceHi: pal.surfaceHi
    readonly property color cLine: pal.line
    readonly property color cLineHot: pal.lineHot   // the chooser used it; it did not exist
    readonly property color cText: pal.text
    readonly property color cDim: pal.dim
    readonly property color cAccent: pal.accent
    readonly property color cAccentWarm: pal.neutral

    // ------------------------------------------------------------------- state
    property var panes: []
    property int expanded: -1
    property int lastExpanded: -1
    onExpandedChanged: if (expanded >= 0) lastExpanded = expanded
    function zoomIndexSafe() { return lastExpanded }
    property bool editMode: false

    // terminal sessions live here so the SSH manager can open a tab in the console pane
    property var sessions: []
    property string activeSessionId: ""

    readonly property string store: ".config/samurai/dashboard.json"
    // how the wheel behaves over a widget that has reached the end of its own list:
    //   grace (default): the desktop waits ~0.7 s of continued scrolling before it moves
    //   lock: the desktop never scrolls while the pointer is over a widget (Shift overrides)
    //   free: the desktop scrolls at once
    property string scrollMode: "grace"
    readonly property string uiStore: ".config/samurai/desktop-ui.json"
    function setScrollMode(mode) {
        root.scrollMode = mode
        root.writeState("~/" + root.uiStore, { scrollMode: mode })
    }
    function overCard(px, py) {
        const a = gridArea.mapFromItem(gridFlick, px, py)
        const row = gridArea.childAt(a.x, a.y)
        if (!row) return false
        const r = row.mapFromItem(gridArea, a.x, a.y)
        return row.childAt(r.x, r.y) !== null
    }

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
        onNewData: (source, data) => { disconnectSource(source); root.engineTicks++ }  // one-shot
    }

    // ---------------------------------------------------------------- mailbox
    // The strip and the taskbar are separate applets in separate panels. They cannot
    // reach this object directly, so they drop a request file and the desktop picks it
    // up. One small file beats a second pane model living in the panel.
    property int settingsIndex: -1
    property var settingsDraft: ({})
    property bool chooserOpen: false

    // Every widget this desktop knows how to host, with what it is for. The chooser reads
    // this, so adding a widget is a described choice instead of a list of nouns.
    readonly property var baseCatalog: [
        { type: "search",    name: "Search",     hint: "Find and launch anything, from the desk" },
        { type: "monitor",   name: "Monitor",    hint: "CPU, memory, swap and GPU load" },
        { type: "console",   name: "Console",    hint: "A real fish terminal, one tab per session" },
        { type: "ssh",       name: "SSH hosts",  hint: "Saved connections, one click to open a terminal" },
        { type: "services",  name: "Services",   hint: "User services, and system services behind your password" },
        { type: "gaming",    name: "Gaming",     hint: "Recent Steam games, GameMode and MangoHud" },
        { type: "messaging", name: "Messaging",  hint: "Your messengers with unread counts, and Do Not Disturb" },
        { type: "sandbox",   name: "Sandbox",    hint: "Open a console with its own empty home, no SSH keys" },
        { type: "logs",      name: "Logs",       hint: "Journal categories: system, services, docker, python, AI" },
        { type: "media",     name: "Media",      hint: "What is playing, with transport controls" },
        { type: "clock",     name: "Clock",      hint: "Time, date and the month at a glance" },
        { type: "shortcuts", name: "Shortcuts",  hint: "The applications you launch all day" },
        { type: "chess",     name: "Chess",      hint: "Play bots from 400 to 3000 Elo with Stockfish, review your games" }
    ]

    // Installed AI command-line tools become widgets of their own. The list is read from
    // the machine (code/ai.sh), so installing one from the toolbox adds its widget without
    // a new desktop release.
    property var aiTools: []
    readonly property var widgetCatalog: {
        const entries = baseCatalog.slice()
        for (let i = 0; i < aiTools.length; i++)
            entries.push(aiTools[i])
        return entries
    }

    P5Support.DataSource {
        id: aiList
        engine: "executable"
        onNewData: (source, data) => {
            disconnectSource(source)  // one-shot: a source left connected never runs the same command again
            const lines = (data["stdout"] || "").split("\n")
            const tools = []
            for (let i = 0; i < lines.length; i++) {
                const f = lines[i].split("|")
                if (f.length < 4 || f[0] === "") continue
                tools.push({
                    type: "ai",
                    name: f[1],
                    hint: f[3] + (f[2] ? " · " + f[2] : "") + " · " + f[4],
                    settings: { tool: f[0], binary: f[2] }
                })
            }
            root.aiTools = tools
        }
    }

    readonly property string aiSh: Qt.resolvedUrl("../code/ai.sh").toString().replace(/^file:\/\//, "")

    function refreshAiTools() {
        aiList.connectSource("sh " + JSON.stringify(root.aiSh) + " list")
    }

    function openSettings(index) {
        if (index < 0 || index >= root.panes.length)
            return
        root.settingsIndex = index
        root.settingsDraft = Object.assign({}, root.panes[index].settings || {})
        chooser.close()
        settingsDialog.open()
    }

    function applySettings() {
        if (root.settingsIndex < 0)
            return
        const next = root.panes.slice()
        const pane = Object.assign({}, next[root.settingsIndex])
        pane.settings = Object.assign({}, root.settingsDraft)
        next[root.settingsIndex] = pane
        root.panes = next
        root.save()
        root.settingsIndex = -1
        settingsDialog.close()
    }

    function clearPaneSettings() {
        if (root.settingsIndex < 0)
            return
        const next = root.panes.slice()
        const pane = Object.assign({}, next[root.settingsIndex])
        delete pane.settings
        next[root.settingsIndex] = pane
        root.panes = next
        root.save()
        root.settingsIndex = -1
        settingsDialog.close()
    }

    property string lastRequest: ""
    readonly property string consoleSh: Qt.resolvedUrl("../code/console.sh").toString().replace(/^file:\/\//, "")
    readonly property string requestFile: "/tmp/samurai-desktop-request.json"

    function pollRequests() {
        if (root.priming)
            return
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
        if (request.action === "add" && request.pane === "*") {
            chooser.open()
        } else if (request.action === "add" && request.pane) {
            root.addPane(request.pane)
            root.editMode = true
        } else if (request.action === "show" && request.pane) {
            // the strip's clock: open that widget full-size, add it when it is missing
            // zoomToIndex sizes the enlarged view; setting `expanded` alone left it blank
            let at = root.panes.findIndex((p) => p.type === request.pane)
            if (at < 0) {
                root.addPane(request.pane)
                root.editMode = false
                at = root.panes.length - 1
            }
            if (at >= 0 && root.panes[at].type === request.pane)
                root.zoomToIndex(at, false)
        } else if (request.action === "arrange") {
            root.editMode = !root.editMode
        } else if (request.action === "settings") {
            root.openSettings(request.index === undefined ? 0 : request.index)
        } else if (request.action === "collapse") {
            root.expanded = -1
        } else if (request.action === "terminal") {
            // the path an SSH connection takes: open a tab on the console
            root.openSession(request.label || "Terminal", request.command || "fish",
                             request.kind || "ssh")
        }
        // consume it: a stale request would otherwise replay the next time the shell starts
        root.writeState("/tmp/samurai-desktop-request.json", { at: 0 })
    }

    Timer {
        interval: 700
        running: true
        repeat: true
        onTriggered: root.pollRequests()
    }

    // The first moments belong to loading the layout; a request file from the previous
    // session is history, not a command.
    property bool priming: true
    Timer {
        interval: 1600
        running: true
        repeat: false
        onTriggered: root.priming = false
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
        // written only when something changed (and once a minute as a liveness mark):
        // every write is a process, and this ran every two seconds for nothing
        const key = JSON.stringify(Object.assign({}, state, { at: 0, engineTicks: 0 }))
        const now = Date.now()
        if (key === root.lastBeat && now - root.lastBeatAt < 60000)
            return
        root.lastBeat = key
        root.lastBeatAt = now
        root.writeState("~/.cache/samurai-desktop/status.json", state)
    }
    property string lastBeat: ""
    property real lastBeatAt: 0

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
            // unknown types (a pane from a newer release, or the blank pane an unquoted
            // "*" used to create) are dropped instead of drawn empty
            const known = (p) => p && (p.type === "ai" || root.baseCatalog.some((e) => e.type === p.type))
            const panes = Array.isArray(data.panes) ? data.panes.filter(known) : []
            if (panes.length > 0)
                root.panes = panes
        } catch (e) {
            // first run: defaults stay
        }
    }

    function titleFor(type) {
        return ({ search: "Search", console: "Console", monitor: "Monitor",
                  logs: "Logs", services: "Services", ssh: "SSH hosts",
                  shortcuts: "Shortcuts", clock: "Clock", media: "Media",
                  gaming: "Gaming", sandbox: "Sandbox", messaging: "Messaging",
                  ai: "AI tool", chess: "Chess" })[type] || type
    }

    function addPane(type) {
        // only widgets this desktop knows; a stray request must not create a blank pane
        if (!root.baseCatalog.some((e) => e.type === type))
            return
        const next = root.panes.slice()
        next.push({ type: type, title: root.titleFor(type) })
        root.panes = next
        root.editMode = true
        root.save()
    }

    // A catalog entry carries its own title and settings, which is how one widget type
    // (the AI pane) can appear once per installed tool with a different face each time.
    function addWidget(entry) {
        if (!entry || !entry.type)
            return
        const pane = { type: entry.type, title: entry.name || root.titleFor(entry.type) }
        if (entry.settings)
            pane.settings = Object.assign({}, entry.settings)
        const next = root.panes.slice()
        next.push(pane)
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
    // ---- persistent console tabs: the list (id, label, command, kind, order) is written
    // on every change; samurai-desktopd keeps each tab's directory and scrollback, and
    // console.sh restores them without running anything again (see console.sh).
    readonly property string tabsStore: ".local/state/samurai/console/tabs.json"
    property bool tabsLoaded: false
    property var reopenPopped: []
    function saveTabs() {
        if (!root.tabsLoaded) return
        root.writeState("~/" + root.tabsStore, { tabs: root.sessions, active: root.activeSessionId })
    }
    function loadTabs(text) {
        try {
            const d = JSON.parse(text)
            const ok = (t) => t && /^[A-Za-z0-9]+$/.test(t.id) && typeof t.label === "string"
            const tabs = Array.isArray(d.tabs) ? d.tabs.filter(ok) : []
            if (tabs.length > 0) {
                root.sessions = tabs.map(t => ({ id: t.id, label: t.label, command: t.command || "fish", kind: t.kind || "local", popped: t.popped === true, pinned: t.pinned === true }))
                root.reopenPopped = tabs.filter(t => t.popped === true).map(t => t.id)
                root.activeSessionId = tabs.some(t => t.id === d.active) ? d.active : tabs[0].id
            }
        } catch (e) { }
        root.tabsLoaded = true
        root.saveTabs()
        // popped tabs come back in their own windows
        for (const id of root.reopenPopped) {
            const t = root.sessions.find(x => x.id === id)
            if (t) root.launchPopout(t, true)
        }
    }
    onSessionsChanged: root.saveTabs()
    onActiveSessionIdChanged: root.saveTabs()

    function openSession(label, command, kind) {
        const id = "t" + Date.now().toString(36) + Math.floor(Math.random() * 1000).toString(36)
        const next = root.sessions.slice()
        next.push({ id: id, label: label, command: command, kind: kind || "ssh" })
        root.sessions = next
        root.activeSessionId = id
        root.focusTerminal()
    }

    // pinned tabs stay at the front and cannot be closed by accident (unpin first)
    function setPinned(id, on) {
        const next = root.sessions.map(t => t.id === id ? Object.assign({}, t, { pinned: on }) : t)
        root.sessions = next.filter(t => t.pinned).concat(next.filter(t => !t.pinned))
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
        // take the session with it: a closed tab must not leave a shell running
        root.run("sh " + JSON.stringify(root.consoleSh) + " close " + JSON.stringify(id))
    }

    // popped is persisted with the tab list: a restored popped tab reopens its window
    // The window runs console.sh itself: it attaches to the tab's tmux session, or creates
    // and restores it (a popped tab after a reboot). Own app scope: it outlives plasmashell.
    function shq(s) { return "'" + String(s).replace(/'/g, "'\\''") + "'" }
    function launchPopout(t, keepOpen) {
        const unit = "app-samurai-popout-" + t.id
        let cmd = "setsid -f systemd-run --user --scope --collect --quiet --unit=" + unit
            + " konsole --separate --hide-menubar --hide-tabbar -p tabtitle=" + root.shq(t.label)
            + " -e sh " + root.shq(root.consoleSh) + " " + t.id
        if (t.command && t.command !== "fish")
            cmd += " " + root.shq(t.command)
        // restoring keeps a window that is still open (only the shell restarted)
        // KDE re-scopes Konsole, so the window is found by its command line (desktopd popin)
        const open = "pgrep -f -- 'konsole.*console[.]sh " + t.id + "( |$)' >/dev/null"   // [.] never matches this line itself
        const first = keepOpen ? open + " || "
                               : "PATH=\"$PATH:$HOME/.local/bin\" samurai-desktopd popin " + t.id + " >/dev/null; "
        root.run("sh -c " + JSON.stringify(first + cmd + " </dev/null >/dev/null 2>&1"))
    }
    function setPopped(id, out) {
        const t = root.sessions.find(x => x.id === id)
        if (!t) return
        if (out) root.launchPopout(t)
        else root.run("sh -c " + JSON.stringify("PATH=\"$PATH:$HOME/.local/bin\" exec samurai-desktopd popin " + id))
        root.sessions = root.sessions.map(x => x.id === id ? Object.assign({}, x, { popped: out }) : x)
    }

    // a Konsole tab moved into the console: its tmux session is already renamed to this id
    function adoptSession(id, label) {
        if (root.sessions.some(t => t.id === id))
            return
        const next = root.sessions.slice()
        next.push({ id: id, label: label, command: "fish", kind: "local" })
        root.sessions = next
        root.activeSessionId = id
        root.focusTerminal()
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
        root.zoomToIndex(index)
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
        root.zoomToIndex(index)
    }

    // How much width a widget asks for. Two columns for a terminal, one for a readout;
    // the setting can override it, and rows never exceed three columns.
    function spanOf(pane) {
        // the user's choice (settings or the resize grip) wins over the type's default
        if (pane.settings && pane.settings.span !== undefined)
            return Math.min(3, Math.max(1, pane.settings.span))
        if (pane.type === "search")
            return 3
        if (pane.type === "services" || pane.type === "gaming" || pane.type === "console")
            return 2
        return 1
    }

    // The smallest body each widget can be drawn at without losing controls (QA
    // 2026-12-06: a crushed 1-row Monitor hid its bars). Rows grow to fit these unless the
    // user chose a smaller height; then the widget scrolls inside.
    function minBodyOf(type) {
        return ({ monitor: 210, clock: 230, gaming: 270, sandbox: 210, messaging: 170,
                  media: 170, search: 140, console: 150, services: 200, logs: 200, ssh: 200,
                  shortcuts: 120, ai: 260, chess: 300 })[type] || 150
    }

    // Height in row units (1-4). A row is as tall as its tallest widget asks for.
    function rowsOf(pane) {
        if (pane.settings && pane.settings.rows !== undefined)
            return Math.min(4, Math.max(1, pane.settings.rows))
        const t = pane.type
        return (t === "search" || t === "console" || t === "services" || t === "clock"
                || t === "ai" || t === "gaming" || t === "chess") ? 2 : 1
    }

    // Patch one widget's settings and persist (used by the resize grip).
    function patchPane(index, patch) {
        const next = root.panes.slice()
        const pane = Object.assign({}, next[index])
        pane.settings = Object.assign({}, pane.settings || {}, patch)
        next[index] = pane
        root.panes = next
        root.save()
    }

    // ---- zoom: the widget grows from its own place on the desktop to the whole surface
    property rect zoomFrom: Qt.rect(0, 0, 0, 0)
    property bool zooming: false
    function zoomIn(index, item) {
        const p = item.mapToItem(zoomLayer, 0, 0)
        root.zoomFrom = Qt.rect(p.x, p.y, item.width, item.height)
        enlarged.x = zoomLayer.x + p.x; enlarged.y = zoomLayer.y + p.y
        enlarged.width = item.width; enlarged.height = item.height
        root.editMode = false
        root.expanded = index
        root.zooming = true
        zoomOutAnim.stop()
        zoomInAnim.start()
    }
    // Zoom a widget by its index (used by "open in console", the clock request, ...).
    // The grid cell is found by objectName; a widget added this instant has no cell yet,
    // so it is retried once the layout has run, and falls back to growing from the centre.
    function findCell(item, name) {
        if (!item) return null
        if (item.objectName === name) return item
        const kids = item.children || []
        for (let i = 0; i < kids.length; i++) {
            const hit = root.findCell(kids[i], name)
            if (hit) return hit
        }
        return null
    }
    function zoomToIndex(index, retried) {
        if (root.expanded === index && !root.zooming) return
        const cell = root.findCell(gridArea, "cell-" + index)
        if (cell) { root.zoomIn(index, cell); return }
        if (!retried) { Qt.callLater(root.zoomToIndex, index, true); return }
        const cx = zoomLayer.width / 2, cy = zoomLayer.height / 2
        root.zoomFrom = Qt.rect(cx - 40, cy - 30, 80, 60)
        enlarged.x = zoomLayer.x + cx - 40; enlarged.y = zoomLayer.y + cy - 30
        enlarged.width = 80; enlarged.height = 60
        root.editMode = false
        root.expanded = index
        root.zooming = true
        zoomInAnim.start()
    }
    function zoomOut() {
        if (root.expanded < 0)
            return
        zoomInAnim.stop()
        root.zooming = true
        zoomOutAnim.start()
    }

    function rowsFor(list) {
        const rows = []
        let row = []
        let used = 0
        for (let i = 0; i < list.length; i++) {
            const span = root.spanOf(list[i])
            if (used + span > 3 && row.length > 0) {
                rows.push({ cells: row, used: used })
                row = []
                used = 0
            }
            row.push({ index: i, span: span })
            used += span
        }
        if (row.length > 0)
            rows.push({ cells: row, used: used })

        // A short row used to leave a black column at the right edge. Grow its last
        // widget into the leftover columns instead; a row is always three wide.
        for (let r = 0; r < rows.length; r++) {
            const left = 3 - rows[r].used
            if (left > 0 && rows[r].cells.length > 0)
                rows[r].cells[rows[r].cells.length - 1].span += left
            let weight = 1
            for (let c = 0; c < rows[r].cells.length; c++)
                weight = Math.max(weight, root.rowsOf(root.panes[rows[r].cells[c].index]))
            rows[r].weight = weight
            // 56 px = card header and padding around the body
            let need = 0
            for (let c = 0; c < rows[r].cells.length; c++) {
                const p = root.panes[rows[r].cells[c].index]
                if (!(p.settings && p.settings.rows !== undefined))
                    need = Math.max(need, root.minBodyOf(p.type) + 56)
            }
            rows[r].minPx = need
        }
        return rows
    }

    function defaultPanes() {
        return [
            { type: "search", title: "Search" },
            { type: "monitor", title: "Monitor" },
            { type: "console", title: "Console", settings: { rows: 3 } },
            { type: "logs", title: "Logs" },
            { type: "services", title: "Services" },
            { type: "clock", title: "Clock" },
            { type: "media", title: "Media" },
            { type: "shortcuts", title: "Shortcuts" }
        ]
    }

    P5Support.DataSource {
        id: io
        engine: "executable"
        onNewData: (source, data) => {
            disconnectSource(source)  // one-shot: a source left connected never runs the same command again
            if (source.indexOf("cat ~/" + root.store) >= 0)
                root.load((data["stdout"] || "{}").trim())
            else if (source.indexOf(root.tabsStore) >= 0)
                root.loadTabs((data["stdout"] || "").trim())
            else if (source.indexOf(root.uiStore) >= 0) {
                try {
                    const ui = JSON.parse((data["stdout"] || "{}").trim())
                    if (["grace", "lock", "free"].indexOf(ui.scrollMode) >= 0) root.scrollMode = ui.scrollMode
                } catch (e) { /* defaults */ }
            }
        }
    }

    Component.onCompleted: {
        // A request file left over from the previous session must not replay: it used to
        // switch the desktop into arrange mode the moment plasmashell started.
        root.writeState("/tmp/samurai-desktop-request.json", { at: 0 })
        root.panes = root.defaultPanes()
        root.sessions = [{ id: "local", label: "Local", command: "fish", kind: "local" }]
        root.activeSessionId = "local"
        io.connectSource("sh -c 'cat ~/" + root.store + " 2>/dev/null || true'")
        io.connectSource("sh -c 'cat ~/" + root.tabsStore + " 2>/dev/null || true'")
        io.connectSource("sh -c 'cat ~/" + root.uiStore + " 2>/dev/null || true'")
        root.refreshAiTools()
    }

    Shortcut {
        sequences: ["Escape"]
        enabled: root.expanded >= 0
        onActivated: root.zoomOut()
    }

    // ------------------------------------------------------------------ surfaces
    Rectangle {
        anchors.fill: parent
        color: root.cBg
    }

    Item {
        anchors.fill: parent
        clip: true

            // ---- edit bar: its own slim row at the top, so it never covers a widget.
            // A small "Edit" toggle (dim until the pointer is on it); in edit mode it also offers
            // Add widget and says what drags do. Right-click on it opens the desktop menu.
            Item {
                id: editBar
                z: 20
                anchors.top: parent.top
                anchors.left: parent.left
                anchors.right: parent.right
                height: root.expanded < 0 ? 28 : 0
                visible: root.expanded < 0
                MouseArea {
                    anchors.fill: parent
                    acceptedButtons: Qt.RightButton
                    onClicked: desktopMenu.popup()
                }
                Row {
                    anchors.left: parent.left
                    anchors.leftMargin: 12
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: 6
                    Controls.ToolButton {
                        id: editToggle
                        text: root.editMode ? "Done" : "Edit"
                        icon.name: root.editMode ? "dialog-ok-apply" : "document-edit"
                        icon.width: 14
                        icon.height: 14
                        font.pixelSize: 11
                        implicitHeight: 24
                        highlighted: root.editMode
                        opacity: root.editMode || hovered ? 1.0 : 0.45
                        Behavior on opacity { NumberAnimation { duration: 150 } }
                        Controls.ToolTip.visible: hovered && !root.editMode
                        Controls.ToolTip.text: "Edit the desktop: add, move, resize, remove widgets (or right-click)"
                        onClicked: root.editMode = !root.editMode
                    }
                    Controls.ToolButton {
                        visible: root.editMode
                        text: "Add widget"
                        icon.name: "list-add"
                        icon.width: 14
                        icon.height: 14
                        font.pixelSize: 11
                        implicitHeight: 24
                        onClicked: { root.refreshAiTools(); chooser.open() }
                    }
                    Controls.Label {
                        visible: root.editMode
                        anchors.verticalCenter: parent.verticalCenter
                        text: "Drag a widget to move it  ·  drag its corner to resize  ·  ✕ removes it"
                        color: root.cDim
                        font.pixelSize: 11
                    }
                }
            }

            // ---- the grid
            // ---- widgets, laid out by span
            // The grid scrolls when the widgets ask for more height than the screen has,
            // instead of crushing every row to fit.
            Flickable {
                id: gridFlick
                anchors.top: editBar.bottom
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.bottom: parent.bottom
                visible: root.expanded < 0 || root.zooming
                clip: true
                contentWidth: width
                contentHeight: Math.max(height, gridArea.implicitHeight + 24)
                interactive: contentHeight > height + 1
                boundsBehavior: Flickable.StopAtBounds
                Controls.ScrollBar.vertical: SlimScrollBar {
                    policy: gridFlick.interactive ? Controls.ScrollBar.AsNeeded : Controls.ScrollBar.AlwaysOff
                }
                // Wheel events reach the desktop only when no widget used them (it was at the end
                // of its list, or has none). Without a pause the desktop then scrolled away under
                // the pointer; the scroll mode decides how long it waits.
                WheelHandler {
                    id: deskWheel
                    acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
                    property double lastSeen: 0
                    property double burstStart: 0
                    onWheel: (event) => {
                        const now = Date.now()
                        const shift = (event.modifiers & Qt.ShiftModifier) !== 0
                        if (!shift && root.scrollMode !== "free" && root.overCard(event.x, event.y)) {
                            if (root.scrollMode === "lock") return
                            if (now - deskWheel.lastSeen > 350) deskWheel.burstStart = now
                            deskWheel.lastSeen = now
                            if (now - deskWheel.burstStart < 700) return
                        }
                        const d = event.pixelDelta.y !== 0 ? event.pixelDelta.y : event.angleDelta.y * 0.5
                        const max = Math.max(0, gridFlick.contentHeight - gridFlick.height)
                        gridFlick.contentY = Math.max(0, Math.min(max, gridFlick.contentY - d))
                    }
                }
            ColumnLayout {
                id: gridArea
                x: 12
                y: 12
                width: gridFlick.width - 24
                height: gridFlick.contentHeight - 24
                spacing: 12

                Repeater {
                    model: root.rowsFor(root.panes)
                    delegate: RowLayout {
                        id: widgetRow
                        required property var modelData
                        Layout.fillWidth: true
                        Layout.fillHeight: true
                        // never below the minimum: the grid's scroll range is the sum of
                        // preferred heights, so a smaller preferred hid the last row (QA)
                        Layout.preferredHeight: Math.max(widgetRow.modelData.weight * 110, widgetRow.modelData.minPx)
                        Layout.verticalStretchFactor: widgetRow.modelData.weight
                        Layout.minimumHeight: Math.max(120, widgetRow.modelData.weight * 105, widgetRow.modelData.minPx)
                        spacing: 12

                        Repeater {
                            model: widgetRow.modelData.cells
                            delegate: Item {
                                id: cell
                                required property var modelData
                                objectName: "cell-" + modelData.index
                                Layout.fillWidth: true
                                Layout.fillHeight: true
                                Layout.preferredWidth: cell.modelData.span * 160
                                Layout.horizontalStretchFactor: cell.modelData.span
                                Layout.minimumWidth: 140

                                DashboardPane {
                                    anchors.fill: parent
                                    paneType: root.panes[cell.modelData.index].type
                                    title: root.panes[cell.modelData.index].title
                                    editMode: root.editMode
                                    expanded: false
                                    settings: root.panes[cell.modelData.index].settings || ({})
                                    minBody: root.minBodyOf(root.panes[cell.modelData.index].type)
                                    sessions: root.sessions
                                    activeSessionId: root.activeSessionId
                                    onSettingsRequested: root.openSettings(cell.modelData.index)
                                    onExpandRequested: root.zoomIn(cell.modelData.index, cell)
                                    onCloseRequested: root.removePane(cell.modelData.index)
                                    onMoveRequested: (direction) => root.movePane(cell.modelData.index, cell.modelData.index + direction)
                                    onSessionOpened: (label, command, kind) => root.openSession(label, command, kind)
                                    onSessionClosed: (id) => root.closeSession(id)
                                    onSessionPopped: (id, out) => root.setPopped(id, out)
                                    onSessionPinned: (id, on) => root.setPinned(id, on)
                                    onNewLocalSessionRequested: root.newLocalSession()
                                    onSessionAdopted: (id, label) => root.adoptSession(id, label)
                                }

                                // ---- resize: drag the corner in arrange mode. Snaps to
                                // grid columns (width) and row units (height); the ghost
                                // shows where it will land before you let go.
                                Rectangle {
                                    id: ghost
                                    visible: gripMouse.pressed
                                    x: 0; y: 0
                                    property int spanNow: cell.modelData.span
                                    property int rowsNow: widgetRow.modelData.weight
                                    readonly property real colW: (gridArea.width - 24) / 3
                                    readonly property real rowU: cell.height / Math.max(1, widgetRow.modelData.weight)
                                    width: spanNow * colW + (spanNow - 1) * 12
                                    height: rowsNow * rowU
                                    z: 20
                                    radius: 14
                                    color: Qt.rgba(pal.accent.r, pal.accent.g, pal.accent.b, 0.10)
                                    border.width: 2
                                    border.color: pal.accent
                                    Controls.Label {
                                        anchors.centerIn: parent
                                        text: ghost.spanNow + " × " + ghost.rowsNow
                                        color: pal.accent
                                        font.pixelSize: 22
                                        font.bold: true
                                    }
                                }
                                Rectangle {
                                    id: grip
                                    visible: root.editMode
                                    z: 21
                                    width: 22; height: 22; radius: 6
                                    anchors.right: parent.right
                                    anchors.bottom: parent.bottom
                                    anchors.margins: 4
                                    color: gripMouse.containsMouse || gripMouse.pressed ? pal.accent : pal.surfaceHi
                                    border.width: 1
                                    border.color: pal.accent
                                    Controls.Label {
                                        anchors.centerIn: parent
                                        text: "\u21F2"
                                        color: gripMouse.containsMouse || gripMouse.pressed ? pal.textOnAccent : pal.text
                                        font.pixelSize: 13
                                    }
                                    MouseArea {
                                        id: gripMouse
                                        anchors.fill: parent
                                        hoverEnabled: true
                                        cursorShape: Qt.SizeFDiagCursor
                                        preventStealing: true
                                        property point start
                                        onPressed: (mouse) => {
                                            start = mapToItem(cell, mouse.x, mouse.y)
                                            ghost.spanNow = cell.modelData.span
                                            ghost.rowsNow = root.rowsOf(root.panes[cell.modelData.index])
                                        }
                                        onPositionChanged: (mouse) => {
                                            if (!pressed) return
                                            const p = mapToItem(cell, mouse.x, mouse.y)
                                            const w = cell.width + (p.x - start.x)
                                            const h = cell.height * root.rowsOf(root.panes[cell.modelData.index]) / Math.max(1, widgetRow.modelData.weight)
                                                      + (p.y - start.y)
                                            ghost.spanNow = Math.max(1, Math.min(3, Math.round((w + 12) / (ghost.colW + 12))))
                                            ghost.rowsNow = Math.max(1, Math.min(4, Math.round(h / ghost.rowU)))
                                        }
                                        onReleased: root.patchPane(cell.modelData.index,
                                                                   { span: ghost.spanNow, rows: ghost.rowsNow })
                                    }
                                }
                            }
                        }
                    }
                }
            }

            // ---- one pane, enlarged
            }

            // dim the grid behind the zoom
            Rectangle {
                anchors.fill: parent
                color: root.cBg
                opacity: root.expanded >= 0 ? (zoomOutAnim.running ? 0 : 0.85) : 0
                visible: opacity > 0
                Behavior on opacity { NumberAnimation { duration: 260; easing.type: Easing.OutCubic } }
                MouseArea { anchors.fill: parent; onClicked: root.zoomOut() }
            }

            Item { id: zoomLayer; anchors.fill: parent; anchors.margins: 12 }

            ParallelAnimation {
                id: zoomInAnim
                readonly property int ms: 280
                NumberAnimation { target: enlarged; property: "x"; to: zoomLayer.x; duration: zoomInAnim.ms; easing.type: Easing.OutCubic }
                NumberAnimation { target: enlarged; property: "y"; to: zoomLayer.y; duration: zoomInAnim.ms; easing.type: Easing.OutCubic }
                NumberAnimation { target: enlarged; property: "width"; to: zoomLayer.width; duration: zoomInAnim.ms; easing.type: Easing.OutCubic }
                NumberAnimation { target: enlarged; property: "height"; to: zoomLayer.height; duration: zoomInAnim.ms; easing.type: Easing.OutCubic }
                onFinished: root.zooming = false
            }
            ParallelAnimation {
                id: zoomOutAnim
                readonly property int ms: 240
                NumberAnimation { target: enlarged; property: "x"; to: zoomLayer.x + root.zoomFrom.x; duration: zoomOutAnim.ms; easing.type: Easing.InOutCubic }
                NumberAnimation { target: enlarged; property: "y"; to: zoomLayer.y + root.zoomFrom.y; duration: zoomOutAnim.ms; easing.type: Easing.InOutCubic }
                NumberAnimation { target: enlarged; property: "width"; to: root.zoomFrom.width; duration: zoomOutAnim.ms; easing.type: Easing.InOutCubic }
                NumberAnimation { target: enlarged; property: "height"; to: root.zoomFrom.height; duration: zoomOutAnim.ms; easing.type: Easing.InOutCubic }
                onFinished: { root.expanded = -1; root.zooming = false }
            }

            DashboardPane {
                id: enlarged
                z: 5
                visible: root.expanded >= 0 && root.expanded < root.panes.length
                paneType: visible ? root.panes[root.expanded].type : ""
                title: visible ? root.panes[root.expanded].title : ""
                expanded: true
                editMode: false
                settings: root.expanded >= 0 ? (root.panes[root.expanded].settings || ({})) : ({})
                sessions: root.sessions
                activeSessionId: root.activeSessionId
                onSettingsRequested: root.openSettings(root.expanded)
                onSessionOpened: (label, command, kind) => root.openSession(label, command, kind)
                onSessionClosed: (id) => root.closeSession(id)
                onSessionPopped: (id, out) => root.setPopped(id, out)
                onSessionPinned: (id, on) => root.setPinned(id, on)
                onNewLocalSessionRequested: root.newLocalSession()
                                    onSessionAdopted: (id, label) => root.adoptSession(id, label)
                onExpandRequested: root.zoomOut()
                onCloseRequested: { root.expanded = -1; root.removePane(root.zoomIndexSafe()) }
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
                Controls.MenuItem { text: "Search";    icon.name: "edit-find";                onTriggered: root.addPane("search") }
                Controls.MenuItem { text: "Monitor";   icon.name: "utilities-system-monitor"; onTriggered: root.addPane("monitor") }
        Controls.MenuItem { text: "Console";   icon.name: "utilities-terminal";       onTriggered: root.addPane("console") }
                Controls.MenuItem { text: "Services";  icon.name: "system-run";               onTriggered: root.addPane("services") }
                Controls.MenuItem { text: "Gaming";    icon.name: "applications-games";       onTriggered: root.addPane("gaming") }
                Controls.MenuItem { text: "Sandbox";   icon.name: "security-high";            onTriggered: root.addPane("sandbox") }
                Controls.MenuItem { text: "Messaging"; icon.name: "internet-chat";            onTriggered: root.addPane("messaging") }
        Controls.MenuItem { text: "Logs";      icon.name: "text-x-generic";           onTriggered: root.addPane("logs") }
        Controls.MenuItem { text: "SSH hosts"; icon.name: "network-server";           onTriggered: root.addPane("ssh") }
        Controls.MenuItem { text: "Clock";     icon.name: "clock";                    onTriggered: root.addPane("clock") }
        Controls.MenuItem { text: "Shortcuts"; icon.name: "view-grid";                onTriggered: root.addPane("shortcuts") }
        Controls.MenuItem { text: "Chess";     icon.name: "games-config-board";       onTriggered: root.addPane("chess") }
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
        Controls.MenuItem {
            text: "Add a widget…"
            icon.name: "list-add"
            onTriggered: { root.refreshAiTools(); chooser.open() }
        }
        Controls.MenuSeparator { }
        Controls.Menu {
            title: "Scrolling over widgets"
            Controls.MenuItem {
                text: "Wait a moment before the desktop scrolls"
                checkable: true; checked: root.scrollMode === "grace"
                onTriggered: root.setScrollMode("grace")
            }
            Controls.MenuItem {
                text: "Never scroll the desktop over a widget (hold Shift to)"
                checkable: true; checked: root.scrollMode === "lock"
                onTriggered: root.setScrollMode("lock")
            }
            Controls.MenuItem {
                text: "Scroll the desktop at once"
                checkable: true; checked: root.scrollMode === "free"
                onTriggered: root.setScrollMode("free")
            }
        }
        Controls.MenuItem { text: "Desktop settings"; icon.name: "preferences-desktop"; onTriggered: root.run("systemsettings6 kcm_plasmashell") }
        Controls.MenuSeparator { }
        Controls.MenuItem { text: "Leave the Samurai desktop"; icon.name: "go-home"; onTriggered: root.disableRequested() }
    }

    // --------------------------------------------------------------- run helper
    P5Support.DataSource {
        id: runner
        engine: "executable"
        onNewData: (source, data) => disconnectSource(source)  // one-shot: a source left connected never runs the same command again
    }

    function run(command) {
        runner.connectSource("sh -c " + JSON.stringify("setsid " + command + " >/dev/null 2>&1 &"))
    }

    // ------------------------------------------------------------------ dialogs
    OverlayCard {
        id: settingsDialog
        title: root.settingsIndex >= 0
               ? root.panes[root.settingsIndex].title + " settings"
               : "Widget settings"

        function accept() {
            root.applySettings()
        }

        ColumnLayout {
            anchors.fill: parent
            spacing: 8

            readonly property string paneType: root.settingsIndex >= 0
                                               ? root.panes[root.settingsIndex].type : ""

            Controls.Label {
                Layout.fillWidth: true
                text: "Width in the grid (columns)"
                color: root.cDim
                font.pixelSize: 11
            }
            Controls.SpinBox {
                Layout.fillWidth: true
                from: 1
                to: 3
                value: root.settingsDraft.span !== undefined
                       ? root.settingsDraft.span
                       : (root.settingsIndex >= 0 ? root.spanOf(root.panes[root.settingsIndex]) : 1)
                onValueModified: root.settingsDraft.span = value
            }
            Controls.Label {
                Layout.fillWidth: true
                text: "Height in the grid (rows)"
                color: root.cDim
                font.pixelSize: 11
            }
            Controls.SpinBox {
                Layout.fillWidth: true
                from: 1
                to: 4
                value: root.settingsDraft.rows !== undefined
                       ? root.settingsDraft.rows
                       : (root.settingsIndex >= 0 ? root.rowsOf(root.panes[root.settingsIndex]) : 1)
                onValueModified: root.settingsDraft.rows = value
            }
            Controls.CheckBox {
                Layout.fillWidth: true
                text: "Scroll inside: lay the widget out at full size and scroll it"
                checked: root.settingsDraft.scroll === true
                onToggled: root.settingsDraft.scroll = checked
            }

            Controls.Label {
                Layout.fillWidth: true
                text: "Terminal font size"
                color: root.cDim
                font.pixelSize: 11
                visible: parent.paneType === "console"
            }
            Controls.SpinBox {
                Layout.fillWidth: true
                visible: parent.paneType === "console"
                from: 9
                to: 20
                value: root.settingsDraft.fontPx !== undefined ? root.settingsDraft.fontPx : 12
                onValueModified: root.settingsDraft.fontPx = value
            }

            Controls.Label {
                Layout.fillWidth: true
                text: "Refresh every (seconds)"
                color: root.cDim
                font.pixelSize: 11
                visible: parent.paneType === "monitor"
            }
            Controls.SpinBox {
                Layout.fillWidth: true
                visible: parent.paneType === "monitor"
                from: 1
                to: 10
                value: root.settingsDraft.interval !== undefined
                       ? Math.round(root.settingsDraft.interval / 1000) : 2
                onValueModified: root.settingsDraft.interval = value * 1000
            }

            Controls.Label {
                Layout.fillWidth: true
                text: "How far back to look (minutes)"
                color: root.cDim
                font.pixelSize: 11
                visible: parent.paneType === "logs"
            }
            Controls.SpinBox {
                Layout.fillWidth: true
                visible: parent.paneType === "logs"
                from: 1
                to: 240
                value: root.settingsDraft.windowMinutes !== undefined
                       ? root.settingsDraft.windowMinutes : 10
                onValueModified: root.settingsDraft.windowMinutes = value
            }
            Controls.CheckBox {
                Layout.fillWidth: true
                visible: parent.paneType === "services"
                text: "Show system services first"
                checked: root.settingsDraft.scope === "system"
                onToggled: root.settingsDraft.scope = checked ? "system" : "user"
            }

            Controls.CheckBox {
                Layout.fillWidth: true
                visible: parent.paneType === "clock"
                text: "24-hour clock"
                checked: root.settingsDraft.clock24 !== false
                onToggled: root.settingsDraft.clock24 = checked
            }

            Controls.Label {
                Layout.fillWidth: true
                visible: false
                text: ""
                color: root.cDim
                font.pixelSize: 11
                wrapMode: Text.WordWrap
            }

            Item { Layout.fillHeight: true }

            RowLayout {
                Layout.fillWidth: true
                spacing: 8
                Controls.Button {
                    text: "Reset to defaults"
                    onClicked: root.clearPaneSettings()
                }
                Item { Layout.fillWidth: true }
                Controls.Button {
                    text: "Cancel"
                    onClicked: settingsDialog.close()
                }
                Controls.Button {
                    text: "Save"
                    highlighted: true
                    onClicked: settingsDialog.accept()
                }
            }
        }
    }

    OverlayCard {
        id: chooser
        title: "Add a widget"

        // the list scrolls inside the dialog: it ran out of the frame with 15 widgets (QA)
        Controls.ScrollView {
            rightPadding: 10   // a gutter for the bar: it never sits on the content
            Controls.ScrollBar.vertical: SlimScrollBar {}
            anchors.fill: parent
            clip: true
            contentWidth: availableWidth
        ColumnLayout {
            width: parent.width
            spacing: 6

            Repeater {
                model: root.widgetCatalog
                delegate: Controls.ItemDelegate {
                    id: entry
                    required property var modelData
                    Layout.fillWidth: true
                    implicitHeight: 48
                    onClicked: {
                        root.addWidget(entry.modelData)
                        chooser.close()
                    }
                    background: Rectangle {
                        radius: 8
                        color: entry.hovered ? root.cSurfaceHi : root.cSurface
                        border.width: 1
                        border.color: entry.hovered ? root.cLineHot : root.cLine
                    }
                    contentItem: ColumnLayout {
                        spacing: 1
                        Controls.Label {
                            text: entry.modelData.name
                            color: root.cText
                            font.pixelSize: 12
                            font.bold: true
                        }
                        Controls.Label {
                            text: entry.modelData.hint
                            color: root.cDim
                            font.pixelSize: 10
                            elide: Text.ElideRight
                            Layout.fillWidth: true
                        }
                    }
                }
            }
        }
        }
    }
}
