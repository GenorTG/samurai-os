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
import "../code/screens.js" as Screens
import QtQuick.Controls
import QtQuick.Controls as Controls
import QtQuick.Layouts
import QtQuick.Window
import org.kde.kirigami as Kirigami
import org.kde.plasma.plasma5support as P5Support
import "../code/tag.js" as Tag

Item {
    id: root
    objectName: "samuraiDesktop"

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
    // messengers run inside the Messaging widget: one display server, kept while the desktop lives
    property var appCompositor: null
    function ensureCompositor() {
        if (root.appCompositor || !root.Window.window) return
        const c = Qt.createComponent("AppCompositor.qml")
        if (c.status !== Component.Ready) { console.warn(c.errorString()); return }
        root.appCompositor = c.createObject(root, { hostWindow: root.Window.window })
    }
    // Messengers start at login inside the Messaging widget, unseen until it is enlarged
    // (their autostart entries stand down: /usr/lib/samurai/messenger-gate). Once per desktop
    // start, by the first screen that has the widget: there is one display server.
    readonly property string embedRun: Qt.resolvedUrl("../code/embed-run.sh").toString().replace(/^file:\/\//, "")
    // not at once: on stealth, apps started 8 s after login failed to load (network changing)
    Timer {
        interval: 20000
        running: true
        onTriggered: {
            const have = Screens.members().filter(m => m.index >= 0 && m.types.indexOf("messaging") >= 0)
            const first = have.length === 0 || Math.min(...have.map(m => m.index)) === root.screenIndex
            if (!first || !root.panes.some(p => p.type === "messaging")) return
            root.ensureCompositor()
            if (root.appCompositor) embedStart.connectSource("sh " + JSON.stringify(root.embedRun) + " scale")
        }
    }
    P5Support.DataSource {
        id: embedStart
        engine: "executable"
        onNewData: (source, data) => {
            disconnectSource(source)
            if (!source.endsWith(" scale")) return
            // the scale must be set before the first app connects
            root.appCompositor.appScale = Math.ceil(Number((data["stdout"] || "").trim()) || 1)
            connectSource("/usr/lib/samurai/messenger-gate autostart " + JSON.stringify(root.embedRun))
        }
    }
    property var panes: []
    property int expanded: -1
    property int lastExpanded: -1
    // The console keeps its enlarged instance alive after zooming out (building a terminal, a tmux
    // attach and a QMLTermWidget on every zoom cost ~0.5 s of CPU per switch); any other widget is
    // rebuilt on demand as before.
    property string lastEnlargedType: ""
    onExpandedChanged: {
        if (expanded >= 0) {
            lastExpanded = expanded
            lastEnlargedType = root.panes[expanded] ? root.panes[expanded].type : ""
        }
        // the taskbar highlights what is shown: every screen reports its open widget to the leader
        Screens.update(root, { open: expanded >= 0 && root.panes[expanded] ? root.panes[expanded].type : "",
                               openedAt: Date.now() })
        titleTimer.restart()
    }
    // What Alt+Tab shows for the desktop: its name (the widget open full-size, "Desktop" otherwise)
    // and a picture. The name is a tiny write on change; the picture is taken once, at the moment
    // the desktop is covered (a full-scene grab is too costly to do on every change). The proxy
    // window (taskbar plugin) displays both.
    property string snapFile: ""
    property bool snapFlip: false
    function snapTitle() {
        return (root.expanded >= 0 && root.panes[root.expanded]) ? root.panes[root.expanded].title : "Desktop"
    }
    Timer {
        id: titleTimer
        interval: 350
        onTriggered: if (root.leader) root.publishTitle(root.snapTitle())
    }
    // "open" is the widget type shown full-size on any screen (the taskbar's highlight)
    function publishTitle(title) {
        root.writeState("/tmp/samurai-desktop-title.json",
                        { title: title, open: Screens.openType(Screens.members()), file: root.snapFile, seq: "@now@" })
    }
    // A grab renders on the render thread and has crashed the shell (finding 151): only a settled,
    // shown window is grabbed, one grab at a time.
    property bool snapReady: false
    property double snapAsked: 0            // a grab in flight since then; one that never ran expires
    Timer { interval: 10000; running: true; onTriggered: root.snapReady = true }
    function snapshot() {
        const win = root.Window.window
        if (!root.snapReady || !root.leader || !win || !win.visible || !root.visible
                || root.width < 10 || root.height < 10 || Date.now() - root.snapAsked < 3000) return
        const title = root.snapTitle()
        // alternate two file names: the viewer reloads by name, and a URL query is not allowed on file://
        root.snapFlip = !root.snapFlip
        const file = "/tmp/samurai-desktop-snap-" + (root.snapFlip ? "a" : "b") + ".png"
        root.snapAsked = Date.now()
        const asked = root.grabToImage(function (result) {
            root.snapAsked = 0
            result.saveToFile(file)
            root.snapFile = file
            root.publishTitle(title)
        }, Qt.size(640, Math.round(640 * root.height / root.width)))
        if (!asked) root.snapAsked = 0
    }
    Connections {
        target: root.Window.window
        ignoreUnknownSignals: true
        function onActiveChanged() { if (root.Window.window && !root.Window.window.active && root.visible) snapTimer.restart() }
    }
    Timer { id: snapTimer; interval: 150; onTriggered: root.snapshot() }
    function zoomIndexSafe() { return lastExpanded }
    property bool editMode: false

    // terminal sessions live here so the SSH manager can open a tab in the console pane
    property var sessions: []
    property string activeSessionId: ""

    readonly property string store: ".config/samurai/dashboard.json"
    ThemeWatch { }
    // bumped whenever the desktop is brought forward (Alt+Tab, taskbar entry): the open console takes the keyboard
    property int focusSeq: 0

    // State files go through code/state.sh: the JSON travels as one argument, so there
    // is no quoting to get wrong. (Qt 6's Qt.btoa(string) no longer emits standard
    // base64 either, which is why the earlier base64 route wrote garbage.)
    readonly property string statePath: Qt.resolvedUrl("../code/state.sh").toString().replace(/^file:\/\//, "")

    function writeState(where, data) {
        const text = JSON.stringify(data)
        if (Tag.stage(where, text)) {
            beat.connectSource("sh " + JSON.stringify(root.statePath) + " commit " + JSON.stringify(where) + " "
                               + Tag.slotOf(where) + " #" + Tag.next())
            return
        }
        beat.connectSource("sh " + JSON.stringify(root.statePath) + " write " +
                           JSON.stringify(where) + " " + JSON.stringify(JSON.stringify(data)))
    }



    // Heartbeat: the desktop writes what it thinks it is to the runtime directory, so
    // `samurai desktop status` (and a human over ssh) can tell whether the containment
    // is alive, sized and connected without needing a screenshot.
    P5Support.DataSource {
        id: beat
        engine: "executable"
        onNewData: (source, data) => disconnectSource(source)  // one-shot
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
        { type: "console",   name: "Console",    hint: "Terminals, SSH hosts, saved launches and AI tools in one" },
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
    // SSH hosts and the AI tools live inside the console now (its "Connect" panel)
    readonly property var widgetCatalog: baseCatalog.filter(e => e.type !== "ssh")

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

    readonly property string consoleSh: Qt.resolvedUrl("../code/console.sh").toString().replace(/^file:\/\//, "")
    readonly property string requestFile: "/tmp/samurai-desktop-request.json"

    function showPane(type) {
        let at = root.panes.findIndex((p) => p.type === type)
        if (at < 0) {
            if (root.screenMode === "off") return
            root.addPane(type)
            root.editMode = false
            at = root.panes.length - 1
        }
        if (at >= 0 && root.panes[at].type === type)
            root.zoomToIndex(at, false)
        root.focusSeq++
    }
    // The request file is a queue: writers append one JSON line each (actions.sh, state.sh append),
    // and the leader takes the whole file at once with a rename, so a request written meanwhile
    // lands in a fresh file instead of being overwritten or deleted unread.
    function takeRequests() {
        if (!root.leader)
            return false
        reqTake.connectSource("sh -c 'f=" + root.requestFile + "; t=$f.take.$$; [ -s \"$f\" ] || exit 0; mv -f \"$f\" \"$t\" && { cat \"$t\"; rm -f \"$t\"; }' #" + Tag.next())
        return true
    }
    function handleRequests(text) {
        if (root.priming)       // a file left by the previous session is history, not a command
            return
        const lines = String(text || "").split("\n")
        for (let i = 0; i < lines.length; i++) {
            if (lines[i].trim() === "")
                continue
            try { root.handleRequest(JSON.parse(lines[i])) } catch (e) { console.warn("request:", e) }
        }
    }
    P5Support.DataSource {
        id: reqTake
        engine: "executable"
        onNewData: (source, data) => {
            disconnectSource(source)
            root.handleRequests(data["stdout"])
            if (data["exit code"] !== undefined && data["exit code"] !== 0) reqRetry.start()
            else reqWatch.arm()
        }
    }
    function handleRequest(request) {
        if (request.action === "add" && request.pane === "*") {
            chooser.open()
        } else if (request.action === "add" && request.pane) {
            root.addPane(request.pane)
            root.editMode = true
        } else if (request.action === "show" && request.pane) {
            // the strip's clock: open that widget full-size, on the screen that already has it
            const has = (m) => m.types.indexOf(request.pane) >= 0
            const owner = root.screenList.find(has)
            if (owner && !root.panes.some((p) => p.type === request.pane))
                Screens.sendTo(owner.index, "show", request.pane)
            else
                root.showPane(request.pane)
        } else if (request.action === "home") {
            root.zoomOut()
            Screens.broadcast(root, "home", null)
        } else if (request.action === "screens") {
            root.elect()
            screensDialog.open()
        } else if (request.action === "screenMode") {
            // {"action":"screenMode","screen":1,"mode":"off"}: what the dialog does, for scripts
            const m = root.screenList.find(x => x.index === request.screen)
            if (m && Screens.MODES.indexOf(request.mode) >= 0) root.setScreenMode(m.index, m.key, request.mode)
        } else if (request.action === "moveWidget") {
            // {"action":"moveWidget","pane":"media","screen":1}: from the leader's screen
            const i = root.panes.findIndex(x => x.type === request.pane)
            if (i >= 0 && root.moveTargets().some(x => x.index === request.screen)) root.moveToScreen(i, request.screen)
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
    }

    // Event-driven: one inotifywait sleeps in the kernel until the file is written, so nothing
    // polls. If inotifywait is missing or fails at once, retry slowly instead of spinning.
    P5Support.DataSource {
        id: reqWatch
        engine: "executable"
        property double armedAt: 0
        function arm() {
            armedAt = Date.now()
            // the leader returns at once when requests are already waiting (written between its take and this arm)
            const f = "/tmp/samurai-desktop-request.json"
            connectSource("sh -c '[ -e " + f + " ] || : > " + f + "; " + (root.leader ? "[ -s " + f + " ] || " : "") + "inotifywait -qq -e close_write -e delete_self -e move_self " + f + "' #" + Tag.next())
        }
        onNewData: (source, data) => {
            disconnectSource(source)
            // inotifywait exits 0 on an event; anything else means it could not run: retry slowly
            if (data["exit code"] !== undefined && data["exit code"] !== 0) { reqRetry.start(); return }
            // the leader re-arms after its take has finished (reqTake), anyone else at once
            if (!root.takeRequests()) arm()
        }
        Component.onCompleted: arm()
    }
    Timer { id: reqRetry; interval: 3000; onTriggered: reqWatch.arm() }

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
        if (!root.leader) return
        const state = {
            at: "@iso@",
            width: Math.round(root.width),
            height: Math.round(root.height),
            panes: root.panes.length,
            paneTypes: root.panes.map((p) => p.type),
            expanded: root.expanded,
            sessions: root.sessions.length,
            activeSession: root.activeSessionId,
            editMode: root.editMode
        }
        // written only when something changed (and once a minute as a liveness mark):
        // every write is a process, and this ran every two seconds for nothing
        const key = JSON.stringify(Object.assign({}, state, { at: 0 }))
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

    // ---------------------------------------------------------------- screens
    // One Dashboard per screen (docs/MULTI-DISPLAY.md): code/screens.js holds what they share.
    property int screenIndex: 0         // Plasma's screen number, 0 = primary, -1 = not on a screen
    readonly property string screenKey: Screens.screenKey(Screen.name, Screen.model, Screen.serialNumber)
    readonly property string monitorSet: {
        const keys = []
        const all = Qt.application.screens
        for (let i = 0; i < all.length; ++i)
            keys.push(Screens.screenKey(all[i].name, all[i].model, all[i].serialNumber))
        return Screens.setKey(keys)
    }
    property string screenMode: "main"  // "main" | "own" | "off"
    property bool leader: true          // this instance does the once-only work
    property var screenList: []         // every screen's {index, key, mode, types}, for the dialog
    property var mainPanes: []
    property bool fromPeer: false
    readonly property string screensStore: ".config/samurai/displays.json"

    onScreenIndexChanged: Qt.callLater(root.refreshScreen)
    onScreenKeyChanged: Qt.callLater(root.refreshScreen)
    onMonitorSetChanged: Qt.callLater(root.refreshScreen)

    function ownDefaults() {
        return [ { type: "clock", title: "Clock" }, { type: "monitor", title: "Monitor" }, { type: "media", title: "Media" } ]
    }
    function announce() {
        Screens.update(root, { index: root.screenIndex, key: root.screenKey, mode: root.screenMode,
                               types: root.panes.map(x => x.type) })
    }
    function elect() {
        root.screenList = Screens.members().filter(m => m.index >= 0).sort((a, b) => a.index - b.index)
        root.leader = Screens.leaderIndex(root.screenList) === root.screenIndex
        titleTimer.restart()   // also replaces a title file left by the previous shell
    }
    function refreshScreen() {
        const cfg = Screens.config()
        // a screen being unplugged keeps what it has: Plasma removes or reassigns the containment
        if (cfg === null || root.screenIndex < 0) { root.announce(); root.elect(); return }
        const e = Screens.entry(cfg, root.monitorSet, root.screenKey, root.screenIndex === 0)
        const wanted = e.mode === "off" ? [] : (e.mode === "own" ? (e.panes || root.ownDefaults()) : root.mainPanes)
        root.screenMode = e.mode
        if (e.mode === "off") root.editMode = false
        // only a real change rebuilds the widgets (a rebuild restarts every terminal view)
        if (JSON.stringify(wanted) !== JSON.stringify(root.panes)) {
            root.expanded = -1
            root.panes = wanted
        }
        root.announce()
        root.elect()
    }
    function onStore(kind, payload) {
        if (kind === "config") root.refreshScreen()
        else if (kind === "members") root.elect()
        else if (kind === "main") { root.mainPanes = payload; if (root.screenMode === "main") root.refreshScreen() }
        else if (kind === "sessions") {
            root.fromPeer = true
            root.sessions = payload
            if (!payload.some(t => t.id === root.activeSessionId))
                root.activeSessionId = payload.length > 0 ? payload[0].id : ""
            root.fromPeer = false
        }
        else if (kind === "add") { root.panes = root.panes.concat([payload]); root.save(); root.announce() }
        else if (kind === "show") root.showPane(payload)
        else if (kind === "home") root.zoomOut()
    }
    function writeScreens(cfg) {
        root.writeState("~/" + root.screensStore, cfg)
        Screens.setConfig(root, cfg)
    }
    function setScreenMode(index, key, mode) {
        root.writeScreens(Screens.withEntry(Screens.config(), root.monitorSet, key, index === 0, { mode: mode }))
    }
    // screens a widget of this one can move to (two "main" screens already show the same widgets)
    function moveTargets() {
        return root.screenList.filter(m => m.index !== root.screenIndex && m.mode !== "off"
                                      && !(m.mode === "main" && root.screenMode === "main"))
    }
    function moveToScreen(paneIndex, target) {
        const pane = root.panes[paneIndex]
        if (!pane) return
        // send first, then remove by identity: the list may have changed since the index was taken
        Screens.sendTo(target, "add", pane)
        const at = root.panes.indexOf(pane)
        if (at >= 0) root.removePane(at)
    }

    // --------------------------------------------------------------- persistence
    function save() {
        if (root.screenMode === "own") {
            root.writeScreens(Screens.withEntry(Screens.config(), root.monitorSet, root.screenKey,
                                                root.screenIndex === 0, { panes: root.panes }))
        } else if (root.screenMode === "main") {
            root.mainPanes = root.panes
            root.writeState("~/" + root.store, { panes: root.panes })
            Screens.broadcast(root, "main", root.panes)
        }
        root.announce()
    }

    function load(text) {
        try {
            const data = JSON.parse(text)
            // unknown types (a pane from a newer release, or the blank pane an unquoted
            // "*" used to create) are dropped instead of drawn empty
            const known = (p) => p && (p.type === "ai" || root.baseCatalog.some((e) => e.type === p.type))
            const panes = root.mergeConsole(Array.isArray(data.panes) ? data.panes.filter(known) : [])
            if (panes.length > 0)
                root.mainPanes = panes
        } catch (e) {
            // first run: defaults stay
        }
    }

    // layouts from before the merge: separate SSH and AI widgets become part of the console
    function mergeConsole(panes) {
        const old = (p) => p.type === "ssh" || p.type === "ai"
        if (!panes.some(old)) return panes
        let have = panes.some(p => p.type === "console")
        const out = []
        for (const p of panes) {
            if (!old(p)) out.push(p)
            else if (!have) { out.push({ type: "console", title: "Console", settings: p.settings && p.settings.span ? { span: p.settings.span } : {} }); have = true }
        }
        return out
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

    // an index that pointed past the removed widget moves down one; the removed one's own goes
    function shiftedAfterRemoval(i, removed) {
        return i === removed ? -1 : (i > removed ? i - 1 : i)
    }

    function removePane(index) {
        if (index < 0 || index >= root.panes.length)
            return
        const next = root.panes.slice()
        next.splice(index, 1)
        root.panes = next
        root.expanded = root.shiftedAfterRemoval(root.expanded, index)
        root.lastExpanded = root.shiftedAfterRemoval(root.lastExpanded, index)
        root.settingsIndex = root.shiftedAfterRemoval(root.settingsIndex, index)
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
        root.lastExpanded = -1
        root.save()
    }



    // who a scroll gesture belongs to: see WheelGate.qml
    WheelGate {
        id: wheelGate
        anchors.fill: parent
        z: 10
        enabled: root.expanded < 0 && !root.zooming
        desktop: gridFlick
        content: gridArea
        focusItem: widgetFocus.item
    }

    // which widget is focused (click, hover, Esc): see WidgetFocus.qml
    WidgetFocus {
        id: widgetFocus
        anchors.fill: parent
        z: 11
        content: gridArea
        viewport: gridFlick
        panes: root.panes
        blocked: root.editMode || root.expanded >= 0 || root.zooming || root.dialogOpen
    }
    readonly property bool dialogOpen: lookDialog.shown || screensDialog.shown || settingsDialog.shown || chooser.shown

    // ---------------------------------------------------------------- Konsole drag events
    // /usr/lib/samurai/dock-watch keeps the latest event of the KWin script in a file; read it a few
    // times a second (a file read, not a process) so the console widget can light up under a dragged
    // Konsole window and take it in on the drop.
    property var dock: ({ ev: "", pid: 0, x: 0, y: 0, seq: 0 })
    function readDock() {
        const xhr = new XMLHttpRequest()
        try {
            xhr.open("GET", "file:///tmp/samurai-dock.json", false)
            xhr.send()
            const body = (xhr.responseText || "").trim()
            if (body === "") return
            const e = JSON.parse(body)
            // a file left from before (or a missed 'end') must never light the widget
            if (e.seq !== root.dock.seq && Math.abs(Date.now() - (e.at || 0)) < 3000) root.dock = e
            else if (e.seq !== root.dock.seq) root.dock = Object.assign({}, root.dock, { seq: e.seq, ev: "" })
        } catch (err) { }
    }
    // woken by the kernel when dock-watch writes an event: no timer, nothing runs while no window is dragged
    P5Support.DataSource {
        id: dockWatch
        engine: "executable"
        function arm() {
            connectSource("sh -c '[ -e /tmp/samurai-dock.json ] || touch /tmp/samurai-dock.json; inotifywait -qq -e close_write -e moved_to -e delete_self -e move_self /tmp/samurai-dock.json' #" + Tag.next())
        }
        onNewData: (source, data) => {
            disconnectSource(source)
            if (data["exit code"] !== undefined && data["exit code"] !== 0) { dockRetry.start(); return }
            arm()
            root.readDock()
        }
        Component.onCompleted: arm()
    }
    Timer { id: dockRetry; interval: 3000; onTriggered: dockWatch.arm() }

    // ---------------------------------------------------------------- layout
    // Every widget's rectangle, from an order (pane indices) and the room available.
    // Rows are as tall as their tallest widget asks for; spare height is shared by weight.
    property int dragIndex: -1          // the widget being held, -1 when none
    property var dragOrder: []          // preview order while held and until the drop is committed
    property point dragPointer: Qt.point(0, 0)   // viewport coordinates
    property bool animateLayout: true
    // live resize: the widget being stretched and the size it would have, so the grid reflows as you drag
    property int resizeIndex: -1
    property int resizeSpan: 1
    property int resizeRows: 1
    readonly property var layoutInfo: root.computeLayout(
        root.dragOrder.length === root.panes.length ? root.dragOrder : root.panes.map((_, i) => i),
        gridFlick.width - 24, gridFlick.height - 24)

    function computeLayout(order, W, H) {
        const gap = 12
        const list = order.map(i => {
            const pn = root.panes[i]
            if (i === root.resizeIndex)
                return Object.assign({}, pn, { settings: Object.assign({}, pn.settings || {}, { span: root.resizeSpan, rows: root.resizeRows, solo: false }) })
            if (i === root.soloIndex)
                return Object.assign({}, pn, { settings: Object.assign({}, pn.settings || {}, { solo: root.soloValue }) })
            return pn
        })
        const rows = root.rowsFor(list)
        const colW = Math.max(0, (W - (root.columns - 1) * gap) / root.columns)
        const pref = rows.map(r => Math.max(r.weight * pal.gw(110), r.minPx))
        let sum = gap * Math.max(0, rows.length - 1)
        let weights = 0
        for (let r = 0; r < rows.length; r++) { sum += pref[r]; weights += rows[r].weight }
        const extra = Math.max(0, H - sum)
        const rects = []
        let y = 0
        for (let r = 0; r < rows.length; r++) {
            const h = pref[r] + (weights > 0 ? extra * rows[r].weight / weights : 0)
            let x = 0
            for (let c = 0; c < rows[r].cells.length; c++) {
                const cl = rows[r].cells[c]
                const w = cl.span * colW + (cl.span - 1) * gap
                rects[order[cl.index]] = { x: x, y: y, w: w, h: h, span: cl.span, weight: rows[r].weight }
                x += w + gap
            }
            y += h + gap
        }
        return { rects: rects, total: rows.length > 0 ? y - gap : 0 }
    }

    // while a widget is held: whether it will be alone on its row
    property int soloIndex: -1
    property bool soloValue: false

    function beginDrag(index) {
        root.soloIndex = index
        root.soloValue = (root.panes[index].settings || {}).solo === true
        root.dragOrder = root.panes.map((_, i) => i)
        root.dragIndex = index
    }

    // Follow the pointer, and when it is over another widget's middle, take that widget's place.
    function updateDrag(grab) {
        if (root.dragIndex < 0) return
        if (grab) root.dragGrab = grab
        const cellItem = root.findCell(gridArea, "cell-" + root.dragIndex)
        const p = gridArea.mapFromItem(gridFlick, root.dragPointer.x, root.dragPointer.y)
        if (cellItem) {
            cellItem.dragX = p.x - root.dragGrab.x
            cellItem.dragY = p.y - root.dragGrab.y
        }
        if (swapCooldown.running) return
        const L = root.layoutInfo
        const order = root.dragOrder
        const from = order.indexOf(root.dragIndex)
        // Held over the line between two rows (or the top, or below everything): a new full-width
        // row there. The band is narrower than the edge margin of the swap zone below.
        const others = order.filter(i => i !== root.dragIndex && L.rects[i])
        let line = -1
        if (p.y > L.total) line = others.length
        else
            for (let k = 0; k < others.length; k++) {
                const top = L.rects[others[k]].y
                if (Math.abs(p.y - Math.max(0, top - 6)) <= 18) { line = k; break }
            }
        if (line >= 0) {
            const moved = others.slice()
            moved.splice(line, 0, root.dragIndex)
            if (root.soloValue && moved.join() === order.join()) return
            root.soloValue = true
            root.dragOrder = moved
            swapCooldown.restart()
            return
        }
        let to = -1
        for (let k = 0; k < order.length; k++) {
            const pi = order[k]
            if (pi === root.dragIndex || !L.rects[pi]) continue
            const r = L.rects[pi]
            const mx = r.w * 0.2, my = r.h * 0.2
            if (p.x >= r.x + mx && p.x <= r.x + r.w - mx && p.y >= r.y + my && p.y <= r.y + r.h - my) { to = k; break }
        }
        if (to < 0 || to === from) return
        root.soloValue = false
        const next = order.slice()
        next.splice(from, 1)
        next.splice(to, 0, root.dragIndex)
        root.dragOrder = next
        swapCooldown.restart()
    }
    property point dragGrab: Qt.point(0, 0)

    // Let go: the held widget glides into its slot, then the new order is saved.
    function endDrag() {
        if (root.dragIndex < 0) return
        root.dragIndex = -1
        commitTimer.restart()
    }
    function commitDrag() {
        const order = root.dragOrder
        let changed = false
        for (let i = 0; i < order.length; i++) if (order[i] !== i) changed = true
        root.animateLayout = false
        const held = root.soloIndex
        const soloChanged = held >= 0 && held < root.panes.length
            && ((root.panes[held].settings || {}).solo === true) !== root.soloValue
        if ((changed || soloChanged) && order.length === root.panes.length) {
            const next = order.map(i => i !== held || !soloChanged ? root.panes[i]
                : Object.assign({}, root.panes[i], { settings: Object.assign({}, root.panes[i].settings || {}, { solo: root.soloValue }) }))
            root.panes = next
            root.expanded = -1
            root.save()
        }
        root.soloIndex = -1
        root.dragOrder = []
        reanimate.restart()
    }
    Timer { id: swapCooldown; interval: 170 }
    Timer { id: commitTimer; interval: 230; onTriggered: root.commitDrag() }
    Timer { id: reanimate; interval: 60; onTriggered: root.animateLayout = true }

    // ---------------------------------------------------------------- sessions
    // ---- persistent console tabs: the list (id, label, command, kind, order) is written
    // on every change; samurai-desktopd keeps each tab's directory and scrollback, and
    // console.sh restores them without running anything again (see console.sh).
    readonly property string tabsStore: ".local/state/samurai/console/tabs.json"
    property bool tabsLoaded: false
    property var reopenPopped: []
    function saveTabs() {
        if (!root.tabsLoaded) return
        if (root.fromPeer) return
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
        // popped tabs come back in their own windows (once: by the primary screen's instance)
        for (const id of (root.screenIndex === 0 ? root.reopenPopped : [])) {
            const t = root.sessions.find(x => x.id === id)
            if (t) root.launchPopout(t, true)
        }
    }
    onSessionsChanged: {
        root.saveTabs()
        if (root.tabsLoaded && !root.fromPeer) Screens.broadcast(root, "sessions", root.sessions)
    }
    property var recentSessions: []     // most recently shown last: closing a tab goes back
    onActiveSessionIdChanged: {
        root.recentSessions = root.recentSessions.filter(x => x !== root.activeSessionId).concat([root.activeSessionId])
        root.saveTabs()
    }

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
        if (root.activeSessionId === id) {
            const back = root.recentSessions.filter(x => next.some(t => t.id === x)).pop()
            root.activeSessionId = back !== undefined ? back : next.length > 0 ? next[Math.max(0, index - 1)].id : ""
        }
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
        return pal.gw(({ monitor: 210, clock: 230, gaming: 270, sandbox: 210, messaging: 170,
                  media: 170, search: 140, console: 150, services: 200, logs: 200, ssh: 200,
                  shortcuts: 120, ai: 260, chess: 300 })[type] || 150)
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

    // Narrow screens (portrait, small outputs) get fewer columns; stored spans stay untouched.
    readonly property int columns: gridArea.width >= pal.gw(720) || gridArea.width <= 0 ? 3 : (gridArea.width >= pal.gw(416) ? 2 : 1)

    function rowsFor(list) {
        const rows = []
        let row = []
        let used = 0
        for (let i = 0; i < list.length; i++) {
            // "own row" widgets take a whole line: nothing before or after them shares it
            const solo = list[i].settings !== undefined && list[i].settings.solo === true
            const span = solo ? root.columns : Math.min(root.columns, root.spanOf(list[i]))
            if (used + span > root.columns && row.length > 0) {
                rows.push({ cells: row, used: used })
                row = []
                used = 0
            }
            row.push({ index: i, span: span })
            used += span
            if (solo) {
                rows.push({ cells: row, used: used })
                row = []
                used = 0
            }
        }
        if (row.length > 0)
            rows.push({ cells: row, used: used })

        // A short row used to leave a black column at the right edge. Grow its last
        // widget into the leftover columns instead; a row is always full width.
        for (let r = 0; r < rows.length; r++) {
            const left = root.columns - rows[r].used
            if (left > 0 && rows[r].cells.length > 0)
                rows[r].cells[rows[r].cells.length - 1].span += left
            let weight = 1
            for (let c = 0; c < rows[r].cells.length; c++)
                weight = Math.max(weight, root.rowsOf(list[rows[r].cells[c].index]))
            rows[r].weight = weight
            // 56 px = card header and padding around the body
            let need = 0
            for (let c = 0; c < rows[r].cells.length; c++) {
                const p = list[rows[r].cells[c].index]
                if (!(p.settings && p.settings.rows !== undefined))
                    need = Math.max(need, root.minBodyOf(p.type) + pal.gw(56))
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
            if (source.indexOf("cat ~/" + root.store) >= 0) {
                root.load((data["stdout"] || "{}").trim())
                root.refreshScreen()
            } else if (source.indexOf(root.screensStore) >= 0)
                Screens.setConfig(root, Screens.parse((data["stdout"] || "").trim()))
            else if (source.indexOf(root.tabsStore) >= 0)
                root.loadTabs((data["stdout"] || "").trim())
        }
    }

    P5Support.DataSource {
        id: runtimeDir
        engine: "executable"
        connectedSources: ["sh -c 'printf %s \"$XDG_RUNTIME_DIR\"'"]
        onNewData: (source, data) => {
            const d = (data["stdout"] || "").trim()
            if (d !== "") Tag.dir = d + "/samurai-desktop"
            disconnectSource(source)
        }
    }

    Component.onCompleted: {
        // A request file left over from the previous session must not replay (it used to switch
        // the desktop into arrange mode at login): handleRequests drops what is taken while priming.
        root.mainPanes = root.defaultPanes()
        root.panes = root.mainPanes
        Screens.join(root, root.onStore)
        root.announce()
        if (Screens.claimLoad())
            io.connectSource("sh -c 'cat ~/" + root.screensStore + " 2>/dev/null || true'")
        root.sessions = [{ id: "local", label: "Local", command: "fish", kind: "local" }]
        root.activeSessionId = "local"
        io.connectSource("sh -c 'cat ~/" + root.store + " 2>/dev/null || true'")
        io.connectSource("sh -c 'cat ~/" + root.tabsStore + " 2>/dev/null || true'")
        root.refreshAiTools()
    }

    Component.onDestruction: { snapTimer.stop(); Screens.leave(root) }

    Shortcut {
        sequences: ["Escape"]
        enabled: root.expanded >= 0
        onActivated: root.zoomOut()
    }
    Shortcut {
        sequences: ["Escape"]
        enabled: root.editMode && root.expanded < 0
        onActivated: root.editMode = false
    }

    // ------------------------------------------------------------------ surfaces
    Rectangle {
        anchors.fill: parent
        color: root.cBg
    }

    Item {
        anchors.fill: parent
        clip: true

            // ---- the grid
            // ---- widgets, laid out by span
            // The grid scrolls when the widgets ask for more height than the screen has,
            // instead of crushing every row to fit.
            Flickable {
                id: gridFlick
                anchors.fill: parent
                visible: root.expanded < 0 || root.zooming
                clip: true
                contentWidth: width
                contentHeight: Math.max(height, root.layoutInfo.total + 24) + (root.editMode ? 100 : 0)
                interactive: contentHeight > height + 1
                boundsBehavior: Flickable.StopAtBounds
                Controls.ScrollBar.vertical: SlimScrollBar {
                    policy: gridFlick.interactive ? Controls.ScrollBar.AsNeeded : Controls.ScrollBar.AlwaysOff
                }
            Item {
                id: gridArea
                x: 12
                y: 12
                width: gridFlick.width - 24
                height: root.layoutInfo.total

                // where the held widget will land: the others flow around this slot
                Rectangle {
                    visible: root.dragIndex >= 0 && !!root.layoutInfo.rects[root.dragIndex]
                    property var r: root.layoutInfo.rects[root.dragIndex] || ({ x: 0, y: 0, w: 0, h: 0 })
                    x: r.x; y: r.y; width: r.w; height: r.h
                    radius: pal.r(14)
                    color: Qt.rgba(pal.accent.r, pal.accent.g, pal.accent.b, 0.10)
                    border.width: 2
                    border.color: pal.accent
                    Behavior on x { NumberAnimation { duration: 180; easing.type: Easing.OutCubic } }
                    Behavior on y { NumberAnimation { duration: 180; easing.type: Easing.OutCubic } }
                    Behavior on width { NumberAnimation { duration: 180; easing.type: Easing.OutCubic } }
                    Behavior on height { NumberAnimation { duration: 180; easing.type: Easing.OutCubic } }
                }

                Repeater {
                    model: root.panes.length
                    delegate: Item {
                        id: cell
                        required property int index
                        objectName: "cell-" + index
                        readonly property var rect: root.layoutInfo.rects[index] || ({ x: 0, y: 0, w: 0, h: 0, span: 1, weight: 1 })
                        readonly property bool held: root.dragIndex === index
                        property real dragX: 0
                        property real dragY: 0
                        x: held ? dragX : rect.x
                        y: held ? dragY : rect.y
                        width: rect.w
                        height: rect.h
                        z: held ? 50 : 0
                        scale: held ? 1.02 : 1
                        opacity: held ? 0.94 : 1
                        Behavior on x { enabled: root.animateLayout && !cell.held; NumberAnimation { duration: 180; easing.type: Easing.OutCubic } }
                        Behavior on y { enabled: root.animateLayout && !cell.held; NumberAnimation { duration: 180; easing.type: Easing.OutCubic } }
                        Behavior on width { enabled: root.animateLayout; NumberAnimation { duration: 180; easing.type: Easing.OutCubic } }
                        Behavior on height { enabled: root.animateLayout; NumberAnimation { duration: 180; easing.type: Easing.OutCubic } }
                        Behavior on scale { NumberAnimation { duration: 120 } }

                        DashboardPane {
                            anchors.fill: parent
                            paneType: root.panes[cell.index] ? root.panes[cell.index].type : ""
                            title: root.panes[cell.index] ? root.panes[cell.index].title : ""
                            editMode: root.editMode
                            dock: root.dock
                            expanded: false
                            focused: widgetFocus.index === cell.index
                            hoverFocusMs: pal.hoverFocus && !widgetFocus.blocked && !wheelGate.busy
                                          && root.dragIndex < 0 ? Math.round(pal.hoverDelay * 1000) : 0
                            onFocusRequested: widgetFocus.give(cell.index)
                            settings: (root.panes[cell.index] && root.panes[cell.index].settings) || ({})
                            minBody: root.minBodyOf(root.panes[cell.index] ? root.panes[cell.index].type : "")
                            sessions: root.sessions
                            activeSessionId: root.activeSessionId
                            onSettingsRequested: root.openSettings(cell.index)
                            onExpandRequested: root.zoomIn(cell.index, cell)
                            onCloseRequested: root.removePane(cell.index)
                            onSessionOpened: (label, command, kind) => root.openSession(label, command, kind)
                            onSessionClosed: (id) => root.closeSession(id)
                            onSessionSelected: (id) => root.activeSessionId = id
                            onSessionPopped: (id, out) => root.setPopped(id, out)
                            onSessionPinned: (id, on) => root.setPinned(id, on)
                            onNewLocalSessionRequested: root.newLocalSession()
                            onSessionAdopted: (id, label) => root.adoptSession(id, label)
                            onSettingChanged: (key, value) => { const p = {}; p[key] = value; root.patchPane(cell.index, p) }
                            onContextRequested: desktopMenu.popup()
                        }

                        // ---- move: grab the title strip in edit mode and drag. The others
                        // flow around the held widget while it moves.
                        MouseArea {
                            id: dragHandle
                            visible: root.editMode
                            enabled: root.editMode
                            x: 0; y: 0
                            z: 15
                            width: parent.width - 100
                            height: pal.gw(40)
                            hoverEnabled: true
                            preventStealing: true
                            cursorShape: pressed ? Qt.ClosedHandCursor : Qt.OpenHandCursor
                            property point grab
                            onPressed: (mouse) => {
                                grab = Qt.point(mouse.x, mouse.y)
                                root.beginDrag(cell.index)
                                root.dragPointer = mapToItem(gridFlick, mouse.x, mouse.y)
                                root.updateDrag(grab)
                            }
                            onPositionChanged: (mouse) => {
                                if (!pressed) return
                                root.dragPointer = mapToItem(gridFlick, mouse.x, mouse.y)
                                root.updateDrag(grab)
                            }
                            onReleased: root.endDrag()
                            onCanceled: root.endDrag()
                        }

                                // ---- resize: drag the corner in arrange mode. Snaps to
                                // grid columns (width) and row units (height); the ghost
                                // shows where it will land before you let go.
                                // size read-out while resizing; the widget itself resizes live and the
                                // others flow around it
                                Rectangle {
                                    id: ghost
                                    visible: gripMouse.pressed
                                    anchors.centerIn: parent
                                    z: 20
                                    width: ghostLabel.implicitWidth + pal.gw(24)
                                    height: ghostLabel.implicitHeight + pal.gw(12)
                                    color: pal.surfaceHi
                                    border.width: 2
                                    border.color: pal.accent
                                    Controls.Label {
                                        id: ghostLabel
                                        anchors.centerIn: parent
                                        text: root.resizeSpan + " × " + root.resizeRows
                                        color: pal.accent
                                        font.pixelSize: pal.fw(18)
                                        font.bold: true
                                    }
                                }
                                Rectangle {
                                    id: grip
                                    visible: root.editMode
                                    z: 21
                                    width: pal.gw(22); height: pal.gw(22); radius: pal.r(6)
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
                                        font.pixelSize: pal.fw(13)
                                    }
                                    MouseArea {
                                        id: gripMouse
                                        anchors.fill: parent
                                        hoverEnabled: true
                                        cursorShape: Qt.SizeFDiagCursor
                                        preventStealing: true
                                        property point start
                                        property int startSpan: 1
                                        property int startRows: 1
                                        property real colW: 0
                                        property real rowU: 0
                                        onPressed: (mouse) => {
                                            start = mapToItem(gridFlick, mouse.x, mouse.y)
                                            startSpan = cell.rect.span
                                            startRows = root.rowsOf(root.panes[cell.index])
                                            colW = (gridArea.width - 12 * (root.columns - 1)) / root.columns
                                            rowU = cell.height / Math.max(1, cell.rect.weight)
                                            root.resizeIndex = cell.index
                                            root.resizeSpan = startSpan
                                            root.resizeRows = startRows
                                        }
                                        onPositionChanged: (mouse) => {
                                            if (!pressed) return
                                            const p = mapToItem(gridFlick, mouse.x, mouse.y)
                                            root.resizeSpan = Math.max(1, Math.min(root.columns, Math.round(
                                                (startSpan * (colW + 12) + (p.x - start.x)) / (colW + 12))))
                                            root.resizeRows = Math.max(1, Math.min(4, Math.round(
                                                (startRows * rowU + (p.y - start.y)) / rowU)))
                                        }
                                        onReleased: {
                                            root.patchPane(cell.index, { span: root.resizeSpan, rows: root.resizeRows, solo: false })
                                            root.resizeIndex = -1
                                        }
                                        onCanceled: root.resizeIndex = -1
                                    }
                                }
                    }
                }
            }

            // ---- edit mode: room past the last widget, with the add button
            Rectangle {
                visible: root.editMode
                x: 12
                y: 12 + root.layoutInfo.total + 12
                width: gridFlick.width - 24
                height: pal.gw(76)
                radius: pal.r(14)
                color: addArea.containsMouse ? Qt.rgba(pal.accent.r, pal.accent.g, pal.accent.b, 0.14) : "transparent"
                border.width: 2
                border.color: addArea.containsMouse ? pal.accent : pal.edge
                Controls.Label {
                    anchors.centerIn: parent
                    text: "+  Add a widget"
                    color: addArea.containsMouse ? pal.accent : pal.dim
                    font.pixelSize: pal.fw(16)
                    font.weight: Font.DemiBold
                }
                MouseArea {
                    id: addArea
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: addMenu.popup()
                }
            }
            // keep the autoscroll while dragging near the top or bottom edge
            Timer {
                interval: 30
                repeat: true
                running: root.dragIndex >= 0
                onTriggered: {
                    const y = root.dragPointer.y
                    const edge = 60
                    let d = 0
                    if (y < edge) d = -Math.ceil((edge - y) / 4)
                    else if (y > gridFlick.height - edge) d = Math.ceil((y - (gridFlick.height - edge)) / 4)
                    if (d !== 0) {
                        const max = Math.max(0, gridFlick.contentHeight - gridFlick.height)
                        gridFlick.contentY = Math.max(0, Math.min(max, gridFlick.contentY + d))
                        root.updateDrag(null)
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
                // 0: the animation resized the whole widget every frame (~17 relayouts, and for the console a terminal
                // resize + tmux redraw each time = ~0.5 s of CPU per switch). Instant is the lightweight choice.
                readonly property int ms: 0
                NumberAnimation { target: enlarged; property: "x"; to: zoomLayer.x; duration: zoomInAnim.ms; easing.type: Easing.OutCubic }
                NumberAnimation { target: enlarged; property: "y"; to: zoomLayer.y; duration: zoomInAnim.ms; easing.type: Easing.OutCubic }
                NumberAnimation { target: enlarged; property: "width"; to: zoomLayer.width; duration: zoomInAnim.ms; easing.type: Easing.OutCubic }
                NumberAnimation { target: enlarged; property: "height"; to: zoomLayer.height; duration: zoomInAnim.ms; easing.type: Easing.OutCubic }
                onFinished: root.zooming = false
            }
            ParallelAnimation {
                id: zoomOutAnim
                readonly property int ms: 0
                NumberAnimation { target: enlarged; property: "x"; to: zoomLayer.x + root.zoomFrom.x; duration: zoomOutAnim.ms; easing.type: Easing.InOutCubic }
                NumberAnimation { target: enlarged; property: "y"; to: zoomLayer.y + root.zoomFrom.y; duration: zoomOutAnim.ms; easing.type: Easing.InOutCubic }
                NumberAnimation { target: enlarged; property: "width"; to: root.zoomFrom.width; duration: zoomOutAnim.ms; easing.type: Easing.InOutCubic }
                NumberAnimation { target: enlarged; property: "height"; to: root.zoomFrom.height; duration: zoomOutAnim.ms; easing.type: Easing.InOutCubic }
                onFinished: { root.expanded = -1; root.zooming = false }
            }

            DashboardPane {
                id: enlarged
                compositor: root.appCompositor
                onCompositorWanted: root.ensureCompositor()
                z: 5
                visible: root.expanded >= 0 && root.expanded < root.panes.length
                paneType: visible ? root.panes[root.expanded].type : (root.lastEnlargedType === "console" ? "console" : "")
                title: visible ? root.panes[root.expanded].title : ""
                expanded: true
                editMode: false
                settings: root.expanded >= 0 ? (root.panes[root.expanded].settings || ({})) : ({})
                sessions: root.sessions
                activeSessionId: root.activeSessionId
                onSettingsRequested: root.openSettings(root.expanded)
                onSessionOpened: (label, command, kind) => root.openSession(label, command, kind)
                onSessionClosed: (id) => root.closeSession(id)
                onSessionSelected: (id) => root.activeSessionId = id
                onSessionPopped: (id, out) => root.setPopped(id, out)
                onSessionPinned: (id, on) => root.setPinned(id, on)
                onNewLocalSessionRequested: root.newLocalSession()
                                    onSessionAdopted: (id, label) => root.adoptSession(id, label)
                                    onSettingChanged: (key, value) => { const p = {}; p[key] = value; root.patchPane(root.expanded, p) }
                                    onContextRequested: desktopMenu.popup()
                onExpandRequested: root.zoomOut()
                onCloseRequested: { const i = root.expanded; root.expanded = -1; root.removePane(i) }
            }

            // ---- empty state, only when every pane was removed
            Column {
                anchors.centerIn: parent
                spacing: Kirigami.Units.smallSpacing
                visible: root.panes.length === 0 && root.screenMode !== "off"
                Controls.Label {
                    anchors.horizontalCenter: parent.horizontalCenter
                    text: "This desktop is empty"
                    color: root.cText
                    font.pixelSize: pal.fw(18)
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
    SmartMenu {
        id: addMenu
                Controls.MenuItem { text: "Search";    icon.name: "edit-find";                onTriggered: root.addPane("search") }
                Controls.MenuItem { text: "Monitor";   icon.name: "utilities-system-monitor"; onTriggered: root.addPane("monitor") }
        Controls.MenuItem { text: "Console";   icon.name: "utilities-terminal";       onTriggered: root.addPane("console") }
                Controls.MenuItem { text: "Services";  icon.name: "system-run";               onTriggered: root.addPane("services") }
                Controls.MenuItem { text: "Gaming";    icon.name: "applications-games";       onTriggered: root.addPane("gaming") }
                Controls.MenuItem { text: "Sandbox";   icon.name: "security-high";            onTriggered: root.addPane("sandbox") }
                Controls.MenuItem { text: "Messaging"; icon.name: "internet-chat";            onTriggered: root.addPane("messaging") }
        Controls.MenuItem { text: "Logs";      icon.name: "text-x-generic";           onTriggered: root.addPane("logs") }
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

    SmartMenu {
        id: desktopMenu
        Controls.MenuItem {
            enabled: root.screenMode !== "off"
            text: root.editMode ? "Done editing" : "Edit the desktop"
            icon.name: "configure"
            onTriggered: root.editMode = !root.editMode
        }
        Controls.MenuItem {
            visible: root.editMode
            height: root.editMode ? implicitHeight : 0
            text: "Add a widget…"
            icon.name: "list-add"
            onTriggered: { root.refreshAiTools(); chooser.open() }
        }
        Controls.MenuSeparator { }
        Controls.MenuItem { text: "Appearance (colours, corners, text size)…"; icon.name: "preferences-desktop-theme"; onTriggered: lookDialog.open() }
        Controls.MenuItem { text: "Screens (which widgets where)…"; icon.name: "video-display"; onTriggered: { root.elect(); screensDialog.open() } }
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

    readonly property string setColorsSh: Qt.resolvedUrl("../code/set-colors.sh").toString().replace(/^file:\/\//, "")
    function run(command) {
        runner.connectSource("sh -c " + JSON.stringify("setsid " + command + " >/dev/null 2>&1 &"))
    }

    // ------------------------------------------------------------------ dialogs
    // Appearance: corners and text size, saved to ~/.config/samurai/ui.json. Every palette in the
    // desktop and both panels re-reads it within a few seconds; this window follows at once.
    function saveLook(corners, bar, widget) {
        pal.rounded = (corners === "rounded")
        pal.barScale = bar
        pal.widgetScale = widget
        root.writeLook()
    }
    function saveHoverFocus(on, seconds) {
        pal.hoverFocus = on
        pal.hoverDelay = seconds
        root.writeLook()
    }
    function writeLook() {
        root.writeState("~/.config/samurai/ui.json", { corners: pal.rounded ? "rounded" : "sharp",
            barScale: pal.barScale, widgetScale: pal.widgetScale,
            hoverFocus: pal.hoverFocus, hoverDelay: pal.hoverDelay })
    }
    OverlayCard {
        id: lookDialog
        title: "Appearance"
        cardHeight: pal.gw(560)
        subtitle: "Applies to the desktop, the top bar, the bottom bar and the start menu"
        function accept() { lookDialog.close() }
        ColumnLayout {
            anchors.fill: parent
            spacing: 10
            Controls.Label { text: "Colours"; color: root.cDim; font.pixelSize: pal.fw(11) }
            RowLayout {
                Layout.fillWidth: true
                spacing: 8
                Repeater {
                    model: [ { id: "dark", label: "Dark (default)" }, { id: "light", label: "Light" } ]
                    delegate: Controls.Button {
                        required property var modelData
                        Layout.fillWidth: true
                        text: modelData.label
                        // the mark follows the scheme in use (also after a switch that failed or one made
                        // in System Settings), so a click must not leave its own check state behind
                        checkable: true
                        readonly property bool current: (modelData.id === "dark") === pal.dark
                        checked: current
                        onClicked: {
                            checked = Qt.binding(() => current)
                            root.run("sh " + JSON.stringify(root.setColorsSh) + " " + modelData.id)
                        }
                    }
                }
            }
            Controls.Label { text: "Corners"; color: root.cDim; font.pixelSize: pal.fw(11) }
            RowLayout {
                Layout.fillWidth: true
                spacing: 8
                Repeater {
                    model: [ { id: "sharp", label: "Sharp (default)" }, { id: "rounded", label: "Rounded" } ]
                    delegate: Controls.Button {
                        required property var modelData
                        Layout.fillWidth: true
                        text: modelData.label
                        checkable: true
                        checked: (modelData.id === "rounded") === pal.rounded
                        onClicked: root.saveLook(modelData.id, pal.barScale, pal.widgetScale)
                    }
                }
            }
            Controls.Label { text: "Text size in the top bar, bottom bar and start menu: " + Math.round(pal.barScale * 100) + "%"; color: root.cDim; font.pixelSize: pal.fw(11) }
            Controls.Slider {
                Layout.fillWidth: true
                from: 0.8; to: 1.8; stepSize: 0.05
                value: pal.barScale
                onMoved: root.saveLook(pal.rounded ? "rounded" : "sharp", Math.round(value * 100) / 100, pal.widgetScale)
            }
            Controls.Label { text: "Text size in the desktop widgets: " + Math.round(pal.widgetScale * 100) + "%"; color: root.cDim; font.pixelSize: pal.fw(11) }
            Controls.Slider {
                Layout.fillWidth: true
                from: 0.8; to: 1.8; stepSize: 0.05
                value: pal.widgetScale
                onMoved: root.saveLook(pal.rounded ? "rounded" : "sharp", pal.barScale, Math.round(value * 100) / 100)
            }
            Controls.Label { text: "Focus a widget by hovering over it (the wheel then scrolls inside it)"; color: root.cDim; font.pixelSize: pal.fw(11); Layout.fillWidth: true; wrapMode: Text.Wrap }
            RowLayout {
                Layout.fillWidth: true
                spacing: 8
                Repeater {
                    model: [ { on: true, label: "On (default)" }, { on: false, label: "Off (click only)" } ]
                    delegate: Controls.Button {
                        required property var modelData
                        Layout.fillWidth: true
                        text: modelData.label
                        checkable: true
                        readonly property bool current: modelData.on === pal.hoverFocus
                        checked: current
                        onClicked: {
                            checked = Qt.binding(() => current)
                            root.saveHoverFocus(modelData.on, pal.hoverDelay)
                        }
                    }
                }
            }
            Controls.Label { text: "Hover time before focus: " + pal.hoverDelay.toFixed(1) + " s"; enabled: pal.hoverFocus; color: root.cDim; font.pixelSize: pal.fw(11) }
            Controls.Slider {
                Layout.fillWidth: true
                enabled: pal.hoverFocus
                from: 0.5; to: 10; stepSize: 0.5
                value: pal.hoverDelay
                onMoved: root.saveHoverFocus(pal.hoverFocus, Math.round(value * 2) / 2)
            }
            Controls.Button {
                text: "Back to the defaults"
                onClicked: { pal.hoverFocus = true; pal.hoverDelay = 3; root.saveLook("sharp", 1.0, 1.0) }
            }
            Item { Layout.fillHeight: true }
        }
    }
    // Which widgets each screen shows; remembered for this set of monitors.
    OverlayCard {
        id: screensDialog
        title: "Screens"
        subtitle: "Remembered for this set of monitors"
        function accept() { screensDialog.close() }
        ColumnLayout {
            anchors.fill: parent
            anchors.margins: 4
            spacing: 10
            Repeater {
                model: root.screenList
                delegate: ColumnLayout {
                    id: screenRow
                    required property var modelData
                    Layout.fillWidth: true
                    spacing: 4
                    Controls.Label {
                        Layout.fillWidth: true
                        elide: Text.ElideRight
                        color: root.cDim
                        font.pixelSize: pal.fw(11)
                        text: "Screen " + (screenRow.modelData.index + 1) + (screenRow.modelData.index === 0 ? " (primary)" : "")
                              + (screenRow.modelData.index === root.screenIndex ? " (this one)" : "") + ": " + screenRow.modelData.key
                    }
                    Controls.ComboBox {
                        Layout.fillWidth: true
                        readonly property var modes: ["main", "own", "off"]
                        model: ["Main widgets (same on every screen set to this)", "Its own widgets", "No widgets"]
                        currentIndex: modes.indexOf(screenRow.modelData.mode)
                        onActivated: (i) => root.setScreenMode(screenRow.modelData.index, screenRow.modelData.key, modes[i])
                    }
                }
            }
            Item { Layout.fillHeight: true }
        }
    }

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

            Controls.CheckBox {
                Layout.fillWidth: true
                text: "On its own row, full width"
                checked: root.settingsDraft.solo === true
                onToggled: root.settingsDraft.solo = checked
            }
            Controls.Label {
                Layout.fillWidth: true
                text: "Width in the grid (columns)"
                color: root.cDim
                font.pixelSize: pal.fw(11)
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
                font.pixelSize: pal.fw(11)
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
                text: "Show in the taskbar: click its entry to open this widget expanded"
                checked: root.settingsDraft.taskbar === true
                onToggled: root.settingsDraft.taskbar = checked
            }
            Controls.CheckBox {
                Layout.fillWidth: true
                text: "Scroll inside: lay the widget out at full size and scroll it"
                checked: root.settingsDraft.scroll === true
                onToggled: root.settingsDraft.scroll = checked
            }

            Controls.Label {
                Layout.fillWidth: true
                text: "Terminal font size (drawn at " + pal.fw(root.settingsDraft.fontPx !== undefined ? root.settingsDraft.fontPx : 12) + " px)"
                color: root.cDim
                font.pixelSize: pal.fw(11)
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
                font.pixelSize: pal.fw(11)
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
                font.pixelSize: pal.fw(11)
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
                font.pixelSize: pal.fw(11)
                wrapMode: Text.WordWrap
            }

            Flow {
                Layout.fillWidth: true
                spacing: 8
                Repeater {
                    model: settingsDialog.shown ? root.moveTargets() : []
                    delegate: Controls.Button {
                        required property var modelData
                        text: "Move to screen " + (modelData.index + 1)
                        onClicked: { const i = root.settingsIndex; settingsDialog.close(); root.moveToScreen(i, modelData.index) }
                    }
                }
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
            leftPadding: 2     // air inside the clip, or a 125% screen eats the left border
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
                    implicitHeight: pal.gw(48)
                    onClicked: {
                        root.addWidget(entry.modelData)
                        chooser.close()
                    }
                    background: Rectangle {
                        radius: pal.r(8)
                        color: entry.hovered ? root.cSurfaceHi : root.cSurface
                        border.width: 1
                        border.color: entry.hovered ? root.cLineHot : root.cLine
                    }
                    contentItem: ColumnLayout {
                        spacing: 1
                        Controls.Label {
                            text: entry.modelData.name
                            color: root.cText
                            font.pixelSize: pal.fw(12)
                            font.bold: true
                        }
                        Controls.Label {
                            text: entry.modelData.hint
                            color: root.cDim
                            font.pixelSize: pal.fw(10)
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
