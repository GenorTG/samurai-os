/*
SPDX-FileCopyrightText: 2026 Samurai OS contributors
SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

The terminal pane: a tab per session, one live Terminal per tab.

Sessions come from the desktop, so the SSH manager can open a host here and the local
fish console lives in the same strip. Closing a tab kills its tmux session; switching
tabs only toggles which Terminal is active, so background sessions keep running.
*/
import QtQuick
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

    property var sessions: []          // [{id, label, command, kind}]
    property string activeId: ""
    property int fontPx: 12
    property string scheme: "BreezeModified"
    property bool sideOpen: false
    property string sidePage: "launch"
    signal launchRequested(string label, string command, string kind)
    signal settingRequested(string key, var value)
    property var profiles: []

    readonly property string sandboxSh: Qt.resolvedUrl("../code/sandbox.sh").toString().replace(/^file:\/\//, "")

    P5Support.DataSource {
        id: profilesIo
        engine: "executable"
        onNewData: (source, data) => {
            disconnectSource(source)  // one-shot: a source left connected never runs the same command again
            const lines = (data["stdout"] || "").split("\n")
            const found = []
            for (let i = 0; i < lines.length; i++) {
                const f = lines[i].split("|")
                if (f.length < 5 || f[0] === "") continue
                found.push({ id: f[0], label: f[1], network: f[2] === "yes" })
            }
            root.profiles = found
        }
    }

    Component.onCompleted: { root.rec("list"); profilesIo.connectSource("sh " + JSON.stringify(root.sandboxSh) + " list") }

    // never assign activeId here: that cuts its binding to the desktop's active tab, and every
    // later new tab was then opened without being shown (2026-12-19)
    signal selectRequested(string id)
    function select(id) {
        root.selectRequested(id)
    }
    function revealActive() {
        const i = root.sessions.findIndex(t => t.id === root.activeId)
        if (i >= 0) tabs.positionViewAtIndex(i, ListView.Contain)
    }
    onActiveIdChanged: Qt.callLater(root.revealActive)
    onSessionsChanged: Qt.callLater(root.revealActive)

    // ---------------------------------------------------------------- tab strip
    RowLayout {
        Layout.fillWidth: true
        spacing: 4

        HeaderButton {
            Layout.alignment: Qt.AlignVCenter
            Layout.leftMargin: 2     // its left border sat on the widget's clip edge
            text: "\u2630 Open"
            pixelSize: pal.fw(10)
            textColor: root.sideOpen ? pal.accent : pal.text
            Tip { shown: parent.hovered; text: "Saved profiles and scripts, SSH hosts, AI agents, terminal settings" }
            onClicked: root.sideOpen = !root.sideOpen
        }

        ListView {
            id: tabs
            Layout.fillWidth: true
            Layout.minimumWidth: pal.gw(60)
            leftMargin: 2      // the first tab's border sat on the clip edge and was cut
            rightMargin: 2
            Layout.preferredHeight: pal.gw(28)
            orientation: ListView.Horizontal
            spacing: 4
            clip: true
            model: root.sessions

            delegate: Rectangle {
                id: tab
                required property var modelData
                readonly property bool current: modelData.id === root.activeId

                width: tabRow.implicitWidth + pal.gw(22)
                height: pal.gw(28)
                radius: pal.r(7)
                color: tab.current ? pal.surfaceHi
                     : tabMouse.containsMouse ? pal.surface : "transparent"
                border.width: 1
                border.color: tab.current ? pal.lineHot : "transparent"

                RowLayout {
                    id: tabRow
                    anchors.centerIn: parent
                    spacing: 6
                    Rectangle {
                        width: pal.gw(6)
                        height: pal.gw(6)
                        radius: 3
                        color: tab.modelData.kind === "ssh" ? pal.accent
                             : tab.modelData.kind === "media" ? pal.neutral : pal.positive
                    }
                    Controls.Label {
                        visible: tab.modelData.pinned === true
                        text: "\uD83D\uDCCC"
                        font.pixelSize: pal.fw(9)
                    }
                    Controls.Label {
                        text: tab.modelData.label
                        color: tab.current ? pal.text : pal.dim
                        font.pixelSize: pal.fw(11)
                        font.bold: tab.current
                    }
                    Controls.Label {
                        // always takes its room (just invisible): showing it only on hover made every tab
                        // change width as the pointer moved across them
                        visible: tab.modelData.pinned !== true
                        opacity: (tab.current || tabMouse.containsMouse) ? 1 : 0
                        text: "\u2715"
                        color: tabMouse.containsMouse ? pal.text : pal.faint
                        font.pixelSize: pal.fw(10)
                        MouseArea {
                            anchors.fill: parent
                            anchors.margins: -8
                            enabled: parent.opacity > 0
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: root.askClose(tab.modelData.id)
                        }
                    }
                }

                // under the close mark: declared last it sat on top and swallowed every
                // click on ✕ (QA 2026-12-06, tabs could not be closed)
                MouseArea {
                    id: tabMouse
                    z: -1
                    anchors.fill: parent
                    hoverEnabled: true
                    acceptedButtons: Qt.LeftButton | Qt.RightButton | Qt.MiddleButton
                    onClicked: (mouse) => {
                        if (mouse.button === Qt.MiddleButton && tab.modelData.pinned !== true) { root.askClose(tab.modelData.id); return }
                        root.select(tab.modelData.id)
                        if (mouse.button === Qt.RightButton) { tabMenu.tabId = tab.modelData.id; tabMenu.pinned = tab.modelData.pinned === true; tabMenu.popup() }
                    }
                    Tip { shown: parent.containsMouse && tab.modelData.pinned !== true && !tab.current; text: "Right-click: pin this tab" }
                }
            }
        }

        HeaderButton {
            Layout.preferredWidth: pal.gw(28)
            Layout.alignment: Qt.AlignVCenter
            text: "\u2315"
            pixelSize: pal.fw(13)
            Tip { shown: parent.hovered; text: "Switch tab (Ctrl+Shift+K)" }
            onClicked: switcher.open()
        }
        HeaderButton {
            Layout.alignment: Qt.AlignVCenter
            text: "\u2197 Pop out"
            pixelSize: pal.fw(10)
            visible: root.activeTab !== null && !root.activeTab.popped
            Tip { shown: parent.hovered; text: "Open this tab in its own window (same session, nothing restarts)" }
            onClicked: root.popOut(root.activeTab)
        }
        HeaderButton {
            Layout.alignment: Qt.AlignVCenter
            text: root.recording === "" ? "\u23FA Record" : "\u25A0 Stop recording"
            pixelSize: pal.fw(10)
            textColor: root.recording === "" ? pal.text : pal.negative
            Tip { shown: parent.hovered; text: root.recording === "" ? "Record the commands typed in this tab, then save them as a script, service or timer" : "Stop and review what was recorded" }
            enabled: root.activeId !== ""
            onClicked: {
                if (root.recording === "") { root.recording = root.activeId; root.rec("start " + root.recording) }
                else root.rec("stop " + root.recording)
            }
        }
        // ssh tabs: the remote folder (OSC 7 from the remote shell, kept by samurai-desktopd);
        // the tab reconnects into it. The hook that reports it is opt-in, per host.
        HeaderButton {
            id: remoteButton
            Layout.alignment: Qt.AlignVCenter
            Layout.maximumWidth: pal.gw(260)
            Layout.minimumWidth: pal.gw(96)
            visible: root.activeTab !== null && root.activeTab.kind === "ssh"
            readonly property var remote: root.activeTab ? (root.terminalState[root.activeTab.id] || {}).remote : undefined
            text: remote ? "\uD83D\uDCC1 " + remote.host + ":" + remote.path : "\uD83D\uDCC1 Remote folder"
            pixelSize: pal.fw(10)
            Tip { shown: parent.hovered; text: remoteButton.remote ? "The folder the remote shell is in; reconnecting opens it again" : "The remote shell does not report its folder yet" }
            onClicked: { root.hookResult = ""; root.remoteHook("status"); remoteMenu.popup() }
        }
        SmartMenu {
            id: remoteMenu
            Controls.MenuItem {
                enabled: false
                text: root.hookResult === "" ? "Checking the remote machine..." : root.hookResult
            }
            Controls.MenuSeparator {}
            Controls.MenuItem {
                text: "Report the folder from this host (adds a hook to its shell startup files)"
                onTriggered: root.remoteHook("install")
            }
            Controls.MenuItem {
                text: "Remove the hook from this host"
                onTriggered: root.remoteHook("remove")
            }
        }

        HeaderButton {
            Layout.preferredWidth: pal.gw(28)
            Layout.alignment: Qt.AlignVCenter
            text: "+"
            pixelSize: pal.fw(14)
            Tip { shown: parent.hovered; text: "New console: local, or in a sandbox" }
            onClicked: newMenu.popup()
        }

        SmartMenu {
            id: newMenu
            onAboutToShow: konsoleProbe.connectSource("sh " + JSON.stringify(root.consoleSh) + " konsole-list #" + Tag.next())
            Controls.MenuItem {
                text: "Local console"
                icon.name: "utilities-terminal"
                onTriggered: root.newLocalRequested()
            }
            Repeater {
                model: root.shells
                delegate: Controls.MenuItem {
                    required property var modelData
                    text: "Local console: " + modelData
                    icon.name: "utilities-terminal"
                    onTriggered: root.newShellRequested("Local " + modelData, modelData)
                }
            }
            Controls.MenuSeparator { visible: root.profiles.length > 0 }
            Repeater {
                model: root.profiles
                delegate: Controls.MenuItem {
                    required property var modelData
                    text: "Sandbox: " + modelData.label
                    icon.name: modelData.network ? "security-high" : "security-medium"
                    onTriggered: root.openRequested("Agent sandbox",
                                                    JSON.stringify(root.sandboxSh) + " open " + modelData.id + " fish")
                }
            }
            Controls.MenuSeparator {}
            Controls.MenuItem {
                enabled: false
                visible: root.konsoleTabs.length === 0
                text: "No Konsole tab open"
            }
            Repeater {
                model: root.konsoleTabs
                delegate: Controls.MenuItem {
                    required property var modelData
                    enabled: !modelData.plain
                    text: modelData.plain ? "Cannot move (not started in the console's session): " + modelData.cmd + "  (" + modelData.cwd + ")"
                                          : "Move Konsole tab here: " + modelData.cmd + "  (" + modelData.cwd + ")"
                    icon.name: "utilities-terminal"
                    onTriggered: root.adopt(modelData)
                }
            }
        }
    }

    // ---- record -> script / service / timer (samurai-desktopd rec; fish postexec hook)
    readonly property string statePath: Qt.resolvedUrl("../code/state.sh").toString().replace(/^file:\/\//, "")
    property string recording: ""        // tab id being recorded
    property var recSteps: []            // [{cmd, cwd, status, keep}]
    property string recResult: ""
    property var recSaved: null
    property var recordings: []
    function rec(args) {
        recIo.connectSource("sh -c " + JSON.stringify("PATH=\"$PATH:$HOME/.local/bin\" exec samurai-desktopd rec " + args))
    }
    P5Support.DataSource {
        id: recIo
        engine: "executable"
        onNewData: (source, data) => {
            disconnectSource(source)
            const out = (data["stdout"] || "").trim()
            const err = (data["stderr"] || "").trim()
            if (/ rec stop /.test(source)) {
                try { root.recSteps = JSON.parse(out).map(s => Object.assign({ keep: s.status === 0 }, s)) } catch (e) { root.recSteps = [] }
                root.recResult = ""
                root.recSaved = null
                recDialog.visible = true
            } else if (/ rec save /.test(source)) {
                if (err !== "") { root.recResult = err; return }
                try { root.recSaved = JSON.parse(out); root.recResult = root.recSaved.check } catch (e) { root.recResult = out }
                root.rec("list")
            } else if (/ rec list/.test(source)) {
                try { root.recordings = JSON.parse(out) } catch (e) { }
            }
        }
    }
    P5Support.DataSource {
        id: recRun
        engine: "executable"
        onNewData: (source, data) => {
            disconnectSource(source)
            if (source.indexOf("write") >= 0 && root.pendingSave !== "") { root.rec(root.pendingSave); root.pendingSave = "" }
            else if ((data["stderr"] || "").trim() !== "") root.recResult = (data["stderr"] || "").trim()
        }
    }
    property string pendingSave: ""
    // a script with {{params}} asks for each value before it runs
    function runWithParams(script) {
        const names = []
        root.recSteps.filter(st => st.keep).forEach(st => {
            const re = /\{\{\s*([A-Za-z0-9_]+)\s*\}\}/g
            let m
            while ((m = re.exec(st.cmd)) !== null) if (names.indexOf(m[1]) < 0) names.push(m[1])
        })
        if (names.length === 0) return script
        return names.map((n, i) => "printf '%s: ' " + n + "; read -r p" + i).join("; ")
               + "; " + script + " " + names.map((n, i) => "\"$p" + i + "\"").join(" ")
    }
    function saveRecording(name, kind, schedule) {
        const steps = root.recSteps.filter(s => s.keep).map(s => ({ cmd: s.cmd, cwd: s.cwd, status: s.status }))
        const f = "/tmp/samurai-rec-" + root.recording + ".json"
        root.pendingSave = "save " + root.recording + " " + JSON.stringify(name) + " " + kind + " " + JSON.stringify(schedule || "-") + " - --file " + f
        recRun.connectSource("sh " + JSON.stringify(root.statePath) + " write " + JSON.stringify(f) + " " + JSON.stringify(JSON.stringify(steps)))
    }
    // ---- shells besides the login shell, and the remote folder of ssh tabs
    signal newShellRequested(string label, string shell)
    property var shells: []
    property var terminalState: ({})
    property string hookResult: ""
    readonly property string consoleSh: Qt.resolvedUrl("../code/console.sh").toString().replace(/^file:\/\//, "")
    DesktopState { id: dstate }
    function remoteHook(action) {
        if (!root.activeTab) return
        hookIo.connectSource("sh " + JSON.stringify(root.consoleSh) + " remote-hook " + action + " "
                             + JSON.stringify(root.activeTab.command) + " 2>&1 #" + Tag.next())
    }
    P5Support.DataSource {
        id: hookIo
        engine: "executable"
        onNewData: (source, data) => {
            disconnectSource(source)
            const out = ((data["stdout"] || "") + (data["stderr"] || "")).trim()
            const line = out.split("\n").pop() || ""
            if (/Permission denied|BatchMode|password|publickey/i.test(out))
                root.hookResult = "Needs key login (ssh-copy-id) for this host: " + line
            else root.hookResult = line === "" ? "No answer (exit " + data["exit code"] + ")" : "Remote: " + line
            if (/ remote-hook (install|remove) /.test(source)) remoteMenu.popup()
        }
    }
    P5Support.DataSource {
        id: shellProbe
        engine: "executable"
        connectedSources: ["sh -c 'for s in bash zsh; do [ \"${SHELL##*/}\" = $s ] || command -v $s >/dev/null && echo $s; done'"]
        onNewData: (source, data) => {
            disconnectSource(source)
            root.shells = (data["stdout"] || "").split("\n").filter(x => x !== "")
        }
    }
    Timer {
        interval: 3000
        repeat: true
        triggeredOnStart: true
        running: root.visible && dstate.homeDir !== "" && root.sessions.some(t => t.kind === "ssh")
        onTriggered: root.refreshTerminalState()
    }
    function refreshTerminalState() {
        if (dstate.homeDir === "") return
        const x = new XMLHttpRequest()
        x.onreadystatechange = () => {
            if (x.readyState === XMLHttpRequest.DONE && x.responseText !== "")
                try { root.terminalState = JSON.parse(x.responseText) } catch (e) { }
        }
        x.open("GET", "file://" + dstate.homeDir + "/.local/state/samurai/console/terminals.json")
        x.send()
    }
    // ---- pinned tabs and the quick switcher
    signal pinRequested(string id, bool on)
    SmartMenu {
        id: tabMenu
        property string tabId: ""
        property bool pinned: false
        Controls.MenuItem {
            text: tabMenu.pinned ? "Unpin" : "Pin (keeps it first; it cannot be closed until unpinned)"
            onTriggered: root.pinRequested(tabMenu.tabId, !tabMenu.pinned)
        }
    }
    Shortcut {
        sequence: "Ctrl+Shift+K"
        enabled: root.visible && root.sessions.length > 0
        onActivated: switcher.open()
    }
    function tabMatches(t, q) {
        if (q === "") return true
        const rs = (root.terminalState[t.id] || {})
        const hay = (t.label + " " + (t.command || "") + " " + (rs.cwd || "") + " " + (rs.remote ? rs.remote.host + ":" + rs.remote.path : "")).toLowerCase()
        // every typed word somewhere, in any order
        return q.toLowerCase().split(/\s+/).every(w => hay.indexOf(w) >= 0)
    }
    Controls.Popup {
        id: switcher
        parent: Controls.Overlay.overlay
        x: Math.round((parent ? parent.width : 600) / 2 - width / 2)
        y: 60
        width: Math.min(pal.gw(460), parent ? parent.width - 24 : pal.gw(460))
        height: Math.min(pal.gw(380), pal.gw(64) + switchList.contentHeight)
        modal: true
        focus: true
        padding: 8
        background: Rectangle { color: pal.surfaceHi; radius: pal.r(10); border.width: 1; border.color: pal.lineHot }
        property var hits: root.sessions.filter(t => root.tabMatches(t, switchField.text))
        onOpened: { switchField.text = ""; switchList.currentIndex = 0; switchField.forceActiveFocus(); root.refreshTerminalState() }
        onClosed: root.focusActive()
        ColumnLayout {
            anchors.fill: parent
            spacing: 6
            Controls.TextField {
                id: switchField
                Layout.fillWidth: true
                placeholderText: "Tab name, command or folder..."
                color: pal.text
                background: Rectangle { color: pal.surface; radius: pal.r(6); border.width: 1; border.color: pal.line }
                onTextChanged: switchList.currentIndex = 0
                Keys.onDownPressed: switchList.currentIndex = Math.min(switchList.count - 1, switchList.currentIndex + 1)
                Keys.onUpPressed: switchList.currentIndex = Math.max(0, switchList.currentIndex - 1)
                Keys.onReturnPressed: root.pickSwitch(switchList.currentIndex)
                Keys.onEnterPressed: root.pickSwitch(switchList.currentIndex)
                Keys.onEscapePressed: switcher.close()
            }
            ListView {
                id: switchList
                Layout.fillWidth: true
                Layout.fillHeight: true
                clip: true
                spacing: 3
                model: switcher.hits
                delegate: Rectangle {
                    required property var modelData
                    required property int index
                    width: switchList.width
                    height: pal.gw(36)
                    radius: pal.r(6)
                    color: index === switchList.currentIndex ? pal.surface : "transparent"
                    border.width: index === switchList.currentIndex ? 1 : 0
                    border.color: pal.line
                    readonly property var rs: root.terminalState[modelData.id] || {}
                    Column {
                        anchors.verticalCenter: parent.verticalCenter
                        x: 10
                        Controls.Label {
                            text: (modelData.pinned ? "\uD83D\uDCCC " : "") + modelData.label + (modelData.id === root.activeId ? "  (open)" : "")
                            color: pal.text
                            font.pixelSize: pal.fw(12)
                        }
                        Controls.Label {
                            text: rs.remote ? rs.remote.host + ":" + rs.remote.path : (rs.cwd || modelData.command || "")
                            color: pal.faint
                            font.pixelSize: pal.fw(10)
                            elide: Text.ElideMiddle
                            width: switchList.width - 20
                        }
                    }
                    MouseArea {
                        anchors.fill: parent
                        hoverEnabled: true
                        onEntered: switchList.currentIndex = index
                        onClicked: root.pickSwitch(index)
                    }
                }
            }
        }
    }
    function pickSwitch(i) {
        const t = switcher.hits[i]
        if (!t) return
        switcher.close()
        root.select(t.id)
    }
    function focusActive() { }
    // Closing a tab ends what runs in it (an ssh login, a build, an editor): ask first when something
    // does, close at once when the tab only sits at a prompt.
    property string closeId: ""
    property string closeBusy: ""
    function askClose(id) {
        closeId = id
        closeProbe.connectSource("sh " + JSON.stringify(root.consoleSh) + " busy " + id + " #" + Tag.next())
    }
    function tabLabel(id) {
        for (let i = 0; i < root.sessions.length; ++i)
            if (root.sessions[i].id === id) return root.sessions[i].label
        return id
    }
    P5Support.DataSource {
        id: closeProbe
        engine: "executable"
        onNewData: (source, data) => {
            disconnectSource(source)
            const busy = (data["stdout"] || "").trim()
            if (busy === "") { root.closeRequested(root.closeId); root.closeId = ""; return }
            root.closeBusy = busy
            closeDialog.visible = true
        }
    }
    signal closeRequested(string id)
    signal popRequested(string id, bool out)
    readonly property var activeTab: root.sessions.find(t => t.id === root.activeId) || null
    // a popped-out tab is a real Konsole window attached to the same tmux session: its own
    // taskbar entry and KWin rules, the same process (nothing restarts)
    P5Support.DataSource {
        id: konsoleProbe
        engine: "executable"
        onNewData: (source, data) => {
            disconnectSource(source)
            root.konsoleTabs = (data["stdout"] || "").trim().split("\n").filter(l => l !== "").map(l => {
                const f = l.split("|")
                return { name: f[0], cwd: (f[1] || "").replace(/^\/home\/[^/]+/, "~"), rawCwd: f[1] || "",
                         cmd: f[2] || "shell", ssh: (f[3] || "").trim(), plain: f[0].indexOf("plain:") === 0 }
            })
        }
    }
    P5Support.DataSource {
        id: adoptRun
        engine: "executable"
        property var pending: ({})
        onNewData: (source, data) => {
            disconnectSource(source)
            const p = adoptRun.pending[source]
            if (p && data["exit code"] === 0) root.adopted(p.id, p.label)
        }
    }
    function adopt(tab) {
        if (tab.plain) { root.showNote("That Konsole tab was not started in the console's session, so it cannot be moved in as it is (a running program cannot change terminals). Tabs opened from now on can."); return }
        const id = "k" + tab.name.replace(/^konsole-/, "")
        const cmd = "sh " + JSON.stringify(root.consoleSh) + " adopt " + tab.name + " " + id
        const pend = adoptRun.pending
        pend[cmd] = { id: id, label: "Konsole " + tab.cmd }
        adoptRun.pending = pend
        adoptRun.connectSource(cmd)
    }
    // a short message over the widget (why a drop did nothing)
    property string note: ""
    function showNote(text) { root.note = text; noteTimer.restart() }
    Timer { id: noteTimer; interval: 7000; onTriggered: root.note = "" }
    Rectangle {
        parent: bodyArea   // an overlay, not a row of the layout
        visible: root.note !== ""
        z: 50
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.bottom: parent.bottom
        anchors.bottomMargin: 12
        width: Math.min(parent.width - 24, pal.gw(520))
        height: noteLabel.implicitHeight + pal.gw(20)
        color: pal.surfaceHi
        border.width: pal.borderWidth
        border.color: pal.accent
        Controls.Label {
            id: noteLabel
            anchors.fill: parent
            anchors.margins: 10
            wrapMode: Text.WordWrap
            text: root.note
            color: pal.text
            font.pixelSize: pal.fw(12)
        }
    }
    function popOut(t) { root.popRequested(t.id, true) }
    function dockBack(t) { root.popRequested(t.id, false) }
    function q(s) { return "'" + String(s).replace(/'/g, "'\\''") + "'" }
    signal newLocalRequested()
    signal openRequested(string label, string command)
    signal adopted(string id, string label)
    property var konsoleTabs: []

    // ---- a Konsole window dragged onto this widget (events from the KWin script, see
    // kwin/samurai-dock): the widget lights up while the pointer is over it, and the window's
    // tab moves in when it is dropped.
    property var dock: ({ ev: "", pid: 0, x: 0, y: 0, seq: 0 })
    property bool dockHot: false
    function pointerInside(gx, gy) {
        const p = root.mapFromGlobal(gx, gy)
        return p.x >= 0 && p.y >= 0 && p.x <= root.width && p.y <= root.height
    }
    // no movement for a moment: the highlight goes away (a drop still checks the pointer itself)
    Timer { id: dockExpire; interval: 1500; onTriggered: root.dockHot = false }
    onDockChanged: {
        const e = root.dock
        if (e.ev === "start" || e.ev === "move") {
            root.dockHot = root.pointerInside(e.x, e.y)
            dockExpire.restart()
        } else if (e.ev === "end") {
            const hit = root.pointerInside(e.x, e.y)
            root.dockHot = false
            dockExpire.stop()
            if (hit) windowInfo.connectSource("sh " + JSON.stringify(root.consoleSh) + " window-info " + e.pid + " #" + Tag.next())
        }
    }
    P5Support.DataSource {
        id: windowInfo
        engine: "executable"
        onNewData: (source, data) => {
            disconnectSource(source)
            const l = (data["stdout"] || "").trim().split("\n")[0]
            if (l === "") return
            const f = l.split("|")
            root.adopt({ name: f[0], cwd: (f[1] || ""), rawCwd: f[1] || "", cmd: f[2] || "shell", ssh: (f[3] || "").trim(),
                         plain: f[0].indexOf("plain:") === 0 })
        }
    }
    // The drop frame lives inside the widget (it follows the desktop's scroll and never covers other
    // windows); a separate always-on-top window was mispositioned on Wayland and stayed on screen.
    Rectangle {
        parent: bodyArea   // an overlay, not a row of the layout
        visible: root.dockHot
        z: 60
        anchors.fill: parent
        color: Qt.rgba(pal.accent.r, pal.accent.g, pal.accent.b, 0.22)
        border.width: 4
        border.color: pal.accent
        Controls.Label {
            anchors.centerIn: parent
            text: "Release to move this terminal into the console"
            color: pal.text
            font.pixelSize: pal.fw(16)
            font.bold: true
            padding: 12
            background: Rectangle { color: pal.surfaceHi; border.width: 2; border.color: pal.accent }
        }
    }

    // ------------------------------------------------------------------- bodies
    Item {
        id: bodyArea

        // the side panel lies over the terminal's right part (all of it in a narrow widget)
        Loader {
            z: 9
            anchors { top: parent.top; bottom: parent.bottom; right: parent.right }
            width: Math.min(parent.width, pal.gw(420))
            active: root.sideOpen
            sourceComponent: ConsoleSide {
                page: root.sidePage
                fontPx: root.fontPx
                scheme: root.scheme
                scripts: root.recordings
                onScriptRequested: (s) => {
                    root.sideOpen = false
                    root.openRequested(s.name, s.kind === "script" ? s.script
                        : "systemctl --user start " + s.name + ".service && journalctl --user -u " + s.name + " -n 30 --no-pager")
                }
                onPageChanged: root.sidePage = page
                onCloseRequested: root.sideOpen = false
                onSettingRequested: (key, value) => root.settingRequested(key, value)
                onLaunchRequested: (label, command, kind) => { root.sideOpen = false; root.launchRequested(label, command, kind) }
            }
        }
        Layout.fillWidth: true
        Layout.fillHeight: true

        Repeater {
            model: root.sessions
            delegate: Terminal {
                id: term
                required property var modelData
                readonly property bool current: modelData.id === root.activeId
                anchors.fill: parent
                visible: term.current && !modelData.popped
                // only while this pane is on screen: the hidden full-size copy used to start its own tmux client
                // for every tab you switched to (two clients per switch, 284x55 beside 187x20)
                active: term.current && !modelData.popped && root.visible && !root.sideOpen
                session: modelData.id
                command: modelData.command
                fontPx: root.fontPx
                scheme: root.scheme
                onExited: if (term.modelData.pinned !== true) root.closeRequested(term.modelData.id)
            }
        }

        // ---- a popped-out tab: where it went and the way back
        ColumnLayout {
            anchors.centerIn: parent
            visible: root.activeTab !== null && root.activeTab.popped === true
            spacing: 8
            Controls.Label { Layout.alignment: Qt.AlignHCenter; text: "This tab is open in its own window"; color: pal.text; font.pixelSize: pal.fw(13); font.bold: true }
            Controls.Label { Layout.alignment: Qt.AlignHCenter; text: "Same session: what runs there keeps running."; color: pal.dim; font.pixelSize: pal.fw(10) }
            RowLayout {
                Layout.alignment: Qt.AlignHCenter
                Controls.Button { text: "Bring it back here"; highlighted: true; onClicked: root.dockBack(root.activeTab) }
                Controls.Button { text: "Show the window again"; onClicked: root.popOut(root.activeTab) }
            }
        }

        // ---- confirm closing a tab that is still running something
        Rectangle {
            id: closeDialog
            visible: false
            z: 11
            anchors.centerIn: parent
            width: Math.min(parent.width - 24, pal.gw(420))
            height: closeCol.implicitHeight + pal.gw(24)
            color: pal.bg
            border.width: 1; border.color: pal.accent; radius: pal.r(8)
            MouseArea { anchors.fill: parent }
            ColumnLayout {
                id: closeCol
                anchors.fill: parent; anchors.margins: 12
                spacing: 8
                Controls.Label { text: "Close \u201c" + root.tabLabel(root.closeId) + "\u201d?"; color: pal.text; font.bold: true; font.pixelSize: pal.fw(13) }
                Controls.Label {
                    Layout.fillWidth: true; wrapMode: Text.WordWrap; color: pal.dim; font.pixelSize: pal.fw(10)
                    text: "Still running in this tab: " + root.closeBusy + ". Closing the tab ends it."
                }
                RowLayout {
                    Layout.fillWidth: true
                    spacing: 8
                    Item { Layout.fillWidth: true }
                    Controls.Button { text: "Keep it open"; onClicked: { closeDialog.visible = false; root.closeId = "" } }
                    Controls.Button { text: "Close the tab"; onClicked: { closeDialog.visible = false; root.closeRequested(root.closeId); root.closeId = "" } }
                }
            }
        }

        // ---- review a recording and save it
        Rectangle {
            id: recDialog
            visible: false
            z: 10
            anchors.fill: parent
            color: pal.bg
            border.width: 1; border.color: pal.accent; radius: pal.r(8)
            MouseArea { anchors.fill: parent }        // keep clicks off the terminal below
            ColumnLayout {
                anchors.fill: parent; anchors.margins: 12
                spacing: 6
                Controls.Label { text: "Save the recording"; color: pal.text; font.bold: true; font.pixelSize: pal.fw(13) }
                Controls.Label {
                    Layout.fillWidth: true; wrapMode: Text.WordWrap; color: pal.dim; font.pixelSize: pal.fw(9)
                    text: root.recSteps.length === 0 ? "Nothing was recorded (a command typed with a leading space is private and never recorded)."
                        : "Untick what should not run; edit a command and write {{name}} where a value should be an argument."
                }
                ListView {
                    Layout.fillWidth: true; Layout.fillHeight: true
                    clip: true; spacing: 3
                    model: root.recSteps.length
                    delegate: RowLayout {
                        required property int index
                        width: ListView.view.width
                        Controls.CheckBox {
                            checked: root.recSteps[index].keep
                            onToggled: { const n = root.recSteps.slice(); n[index] = Object.assign({}, n[index], { keep: checked }); root.recSteps = n }
                        }
                        Controls.TextField {
                            Layout.fillWidth: true
                            text: root.recSteps[index].cmd
                            font.family: "monospace"; font.pixelSize: pal.fw(10)
                            onEditingFinished: { const n = root.recSteps.slice(); n[index] = Object.assign({}, n[index], { cmd: text }); root.recSteps = n }
                        }
                        Controls.Label {
                            text: (root.recSteps[index].status === 0 ? "ok" : "exit " + root.recSteps[index].status) + "  " + root.recSteps[index].cwd.replace(/^\/home\/[^/]+/, "~")
                            color: root.recSteps[index].status === 0 ? pal.dim : pal.negative; font.pixelSize: pal.fw(9)
                        }
                    }
                }
                RowLayout {
                    Layout.fillWidth: true
                    Controls.TextField { id: recName; Layout.preferredWidth: pal.gw(180); placeholderText: "name (e.g. backup-home)"; font.pixelSize: pal.fw(10) }
                    Controls.ComboBox { id: recKind; model: ["script", "service", "timer"]; font.pixelSize: pal.fw(10) }
                    Controls.ComboBox {
                        id: recSchedule
                        visible: recKind.currentText === "timer"
                        model: ["hourly", "daily", "weekly", "monthly"]
                        currentIndex: 1
                        font.pixelSize: pal.fw(10)
                    }
                    Item { Layout.fillWidth: true }
                    Controls.Button { text: "Cancel"; onClicked: { recDialog.visible = false; root.recording = "" } }
                    Controls.Button {
                        text: "Save"
                        highlighted: true
                        enabled: /^[A-Za-z0-9_][A-Za-z0-9_-]*$/.test(recName.text) && root.recSteps.some(s => s.keep)
                        onClicked: root.saveRecording(recName.text, recKind.currentText, recKind.currentText === "timer" ? recSchedule.currentText : "")
                    }
                }
                Controls.Label {
                    visible: root.recResult !== ""
                    Layout.fillWidth: true; wrapMode: Text.WordWrap
                    text: root.recResult; font.family: "monospace"; font.pixelSize: pal.fw(9)
                    color: root.recSaved ? pal.text : pal.negative
                }
                RowLayout {
                    visible: root.recSaved !== null
                    Controls.Label { text: root.recSaved ? "Saved: " + root.recSaved.script : ""; color: pal.positive; font.pixelSize: pal.fw(10) }
                    Item { Layout.fillWidth: true }
                    Controls.Button {
                        text: "Run now"
                        onClicked: {
                            const s = root.recSaved
                            root.openRequested(s.name, s.kind === "script" ? root.runWithParams(s.script)
                                : "systemctl --user start " + s.name + ".service && journalctl --user -u " + s.name + " -n 30 --no-pager")
                            recDialog.visible = false; root.recording = ""
                        }
                    }
                    Controls.Button {
                        visible: root.recSaved !== null && root.recSaved.kind === "timer"
                        text: "Enable timer"
                        onClicked: recRun.connectSource("systemctl --user enable --now " + root.recSaved.name + ".timer")
                    }
                    Controls.Button { text: "Done"; onClicked: { recDialog.visible = false; root.recording = "" } }
                }
            }
        }

        Controls.Label {
            anchors.centerIn: parent
            visible: root.sessions.length === 0
            text: "No terminal session — press + for a local console"
            color: pal.dim
            font.pixelSize: pal.fw(11)
        }
    }
}
