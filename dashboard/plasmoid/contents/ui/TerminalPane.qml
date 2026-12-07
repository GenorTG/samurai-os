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

ColumnLayout {
    id: root
    spacing: Kirigami.Units.smallSpacing

    DesktopPalette { id: pal }

    property var sessions: []          // [{id, label, command, kind}]
    property string activeId: ""
    property int fontPx: 12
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

    function select(id) {
        root.activeId = id
    }

    // ---------------------------------------------------------------- tab strip
    RowLayout {
        Layout.fillWidth: true
        spacing: 4
        visible: root.sessions.length > 0

        ListView {
            id: tabs
            Layout.fillWidth: true
            Layout.preferredHeight: 28
            orientation: ListView.Horizontal
            spacing: 4
            clip: true
            model: root.sessions

            delegate: Rectangle {
                id: tab
                required property var modelData
                readonly property bool current: modelData.id === root.activeId

                width: tabRow.implicitWidth + 22
                height: 26
                radius: 7
                color: tab.current ? pal.surfaceHi
                     : tabMouse.containsMouse ? pal.surface : "transparent"
                border.width: 1
                border.color: tab.current ? pal.lineHot : "transparent"

                RowLayout {
                    id: tabRow
                    anchors.centerIn: parent
                    spacing: 6
                    Rectangle {
                        width: 6
                        height: 6
                        radius: 3
                        color: tab.modelData.kind === "ssh" ? pal.accent
                             : tab.modelData.kind === "media" ? pal.neutral : pal.positive
                    }
                    Controls.Label {
                        text: tab.modelData.label
                        color: tab.current ? pal.text : pal.dim
                        font.pixelSize: 11
                        font.bold: tab.current
                    }
                    Controls.Label {
                        visible: tab.current && root.sessions.length > 1
                        text: "\u2715"
                        color: tabMouse.containsMouse ? pal.text : pal.faint
                        font.pixelSize: 10
                        MouseArea {
                            anchors.fill: parent
                            anchors.margins: -4
                            onClicked: root.closeRequested(tab.modelData.id)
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
                    onClicked: root.select(tab.modelData.id)
                }
            }
        }

        Controls.ToolButton {
            Layout.preferredHeight: 26
            text: "\u2197 Pop out"
            font.pixelSize: 10
            visible: root.activeTab !== null && !root.activeTab.popped
            ToolTip.visible: hovered
            ToolTip.text: "Open this tab in its own window (same session, nothing restarts)"
            onClicked: root.popOut(root.activeTab)
        }
        Controls.ToolButton {
            Layout.preferredHeight: 26
            text: root.recording === "" ? "\u23FA Record" : "\u25A0 Stop recording"
            font.pixelSize: 10
            palette.buttonText: root.recording === "" ? pal.text : pal.negative
            ToolTip.visible: hovered
            ToolTip.text: root.recording === "" ? "Record the commands typed in this tab, then save them as a script, service or timer"
                                                : "Stop and review what was recorded"
            enabled: root.activeId !== ""
            onClicked: {
                if (root.recording === "") { root.recording = root.activeId; root.rec("start " + root.recording) }
                else root.rec("stop " + root.recording)
            }
        }
        Controls.ToolButton {
            Layout.preferredHeight: 26
            visible: root.recordings.length > 0
            text: "Recordings"
            font.pixelSize: 10
            onClicked: recMenu.popup()
        }
        Controls.Menu {
            id: recMenu
            Repeater {
                model: root.recordings
                delegate: Controls.MenuItem {
                    required property var modelData
                    text: modelData.name + "  (" + modelData.kind + (modelData.schedule ? ", " + modelData.schedule : "") + ")"
                    onTriggered: root.openRequested(modelData.name, modelData.kind === "script" ? modelData.script
                                                    : "systemctl --user start " + modelData.name + ".service && journalctl --user -u " + modelData.name + " -n 30 --no-pager")
                }
            }
        }

        Controls.ToolButton {
            Layout.preferredWidth: 26
            Layout.preferredHeight: 26
            text: "+"
            font.pixelSize: 14
            ToolTip.visible: hovered
            ToolTip.text: "New console: local, or in a sandbox"
            onClicked: newMenu.popup()
        }

        Controls.Menu {
            id: newMenu
            Controls.MenuItem {
                text: "Local console"
                icon.name: "utilities-terminal"
                onTriggered: root.newLocalRequested()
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
    signal closeRequested(string id)
    signal popRequested(string id, bool out)
    readonly property var activeTab: root.sessions.find(t => t.id === root.activeId) || null
    // a popped-out tab is a real Konsole window attached to the same tmux session: its own
    // taskbar entry and KWin rules, the same process (nothing restarts)
    function popOut(t) { root.popRequested(t.id, true) }
    function dockBack(t) { root.popRequested(t.id, false) }
    function q(s) { return "'" + String(s).replace(/'/g, "'\\''") + "'" }
    signal newLocalRequested()
    signal openRequested(string label, string command)

    // ------------------------------------------------------------------- bodies
    Item {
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
                active: term.current && !modelData.popped
                session: modelData.id
                command: modelData.command
                fontPx: root.fontPx
            }
        }

        // ---- a popped-out tab: where it went and the way back
        ColumnLayout {
            anchors.centerIn: parent
            visible: root.activeTab !== null && root.activeTab.popped === true
            spacing: 8
            Controls.Label { Layout.alignment: Qt.AlignHCenter; text: "This tab is open in its own window"; color: pal.text; font.pixelSize: 13; font.bold: true }
            Controls.Label { Layout.alignment: Qt.AlignHCenter; text: "Same session: what runs there keeps running."; color: pal.dim; font.pixelSize: 10 }
            RowLayout {
                Layout.alignment: Qt.AlignHCenter
                Controls.Button { text: "Bring it back here"; highlighted: true; onClicked: root.dockBack(root.activeTab) }
                Controls.Button { text: "Show the window again"; onClicked: root.popOut(root.activeTab) }
            }
        }

        // ---- review a recording and save it
        Rectangle {
            id: recDialog
            visible: false
            z: 10
            anchors.fill: parent
            color: pal.bg
            border.width: 1; border.color: pal.accent; radius: 8
            MouseArea { anchors.fill: parent }        // keep clicks off the terminal below
            ColumnLayout {
                anchors.fill: parent; anchors.margins: 12
                spacing: 6
                Controls.Label { text: "Save the recording"; color: pal.text; font.bold: true; font.pixelSize: 13 }
                Controls.Label {
                    Layout.fillWidth: true; wrapMode: Text.WordWrap; color: pal.dim; font.pixelSize: 9
                    text: root.recSteps.length === 0 ? "Nothing was recorded (only fish tabs record; a command with a leading space is private)."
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
                            font.family: "monospace"; font.pixelSize: 10
                            onEditingFinished: { const n = root.recSteps.slice(); n[index] = Object.assign({}, n[index], { cmd: text }); root.recSteps = n }
                        }
                        Controls.Label {
                            text: (root.recSteps[index].status === 0 ? "ok" : "exit " + root.recSteps[index].status) + "  " + root.recSteps[index].cwd.replace(/^\/home\/[^/]+/, "~")
                            color: root.recSteps[index].status === 0 ? pal.dim : pal.negative; font.pixelSize: 9
                        }
                    }
                }
                RowLayout {
                    Layout.fillWidth: true
                    Controls.TextField { id: recName; Layout.preferredWidth: 180; placeholderText: "name (e.g. backup-home)"; font.pixelSize: 10 }
                    Controls.ComboBox { id: recKind; model: ["script", "service", "timer"]; font.pixelSize: 10 }
                    Controls.ComboBox {
                        id: recSchedule
                        visible: recKind.currentText === "timer"
                        model: ["hourly", "daily", "weekly", "monthly"]
                        currentIndex: 1
                        font.pixelSize: 10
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
                    text: root.recResult; font.family: "monospace"; font.pixelSize: 9
                    color: root.recSaved ? pal.text : pal.negative
                }
                RowLayout {
                    visible: root.recSaved !== null
                    Controls.Label { text: root.recSaved ? "Saved: " + root.recSaved.script : ""; color: pal.positive; font.pixelSize: 10 }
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
            font.pixelSize: 11
        }
    }
}
