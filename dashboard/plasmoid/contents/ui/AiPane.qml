/*
SPDX-FileCopyrightText: 2026 Samurai OS contributors
SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

One AI command-line tool, as a widget.

Which tools exist is decided by the machine (code/ai.sh), not by this file: install Claude
Code, Codex or OpenCode from the boot profile or the toolbox and its widget appears in the
picker. The pane shows what is installed, where it lives and whether its service is up,
and opens it in the console with one click.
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

    property string tool: ""
    property string binary: ""
    property string pretty: tool
    property string version: ""
    property string toolState: ""
    property string hint: ""

    signal runRequested(string command, string label)

    // ---- resumable sessions, indexed by samurai-desktopd from the tool's own store
    // (ai_sessions.json: title snippet, project dir, last activity, messages, model)
    readonly property string sessKey: ({ "claude-code": "claude", "claude": "claude", "codex": "codex",
                                         "opencode": "opencode" })[root.tool] || root.tool
    property var sessions: []
    property int aiRev: -1
    property bool loading: true
    property string filter: ""
    DesktopState {
        id: daemon
        interval: 3000
        onSnapshotChanged: if (daemon.live && daemon.snapshot.ai_rev !== root.aiRev) root.loadSessions(daemon.snapshot.ai_rev)
    }
    function loadSessions(rev) {
        const asked = root.tool     // not sessKey: its binding is not yet updated inside onToolChanged
        const xhr = new XMLHttpRequest()
        xhr.onreadystatechange = function () {
            if (xhr.readyState !== XMLHttpRequest.DONE) return
            if (asked !== root.tool) return     // the tool was switched meanwhile
            try {
                root.sessions = JSON.parse(xhr.responseText).filter(s => s.tool === root.sessKey)
                root.aiRev = rev
            } catch (e) { }
            root.loading = false
        }
        xhr.open("GET", "file://" + daemon.runtimeDir + "/samurai-desktop/ai_sessions.json")
        xhr.send()
    }
    readonly property var shown: {
        const q = root.filter.trim().toLowerCase()
        return q === "" ? root.sessions
             : root.sessions.filter(s => (s.title + " " + s.dir + " " + s.model).toLowerCase().indexOf(q) >= 0)
    }
    function q(s) { return "'" + String(s).replace(/'/g, "'\\''") + "'" }
    function shortDir(d) { return d.replace(/^\/home\/[^/]+/, "~") }
    function ago(ms) {
        const m = Math.floor((Date.now() - ms) / 60000)
        return m < 1 ? "now" : m < 60 ? m + " min ago" : m < 1440 ? Math.floor(m / 60) + " h ago" : Math.floor(m / 1440) + " d ago"
    }
    function resume(s) {
        root.runRequested("cd " + root.q(s.dir) + " && " + s.resume.map(root.q).join(" "), root.pretty + " · " + root.shortDir(s.dir))
    }
    function newIn(dir) {
        root.runRequested("cd " + root.q(dir) + " && " + root.q(root.binary), root.pretty + " · " + root.shortDir(dir))
    }

    readonly property string aiSh: Qt.resolvedUrl("../code/ai.sh").toString().replace(/^file:\/\//, "")
    readonly property string sandboxSh: Qt.resolvedUrl("../code/sandbox.sh").toString().replace(/^file:\/\//, "")
    readonly property bool present: root.toolState !== "" && root.toolState !== "missing"
    readonly property color stateColor: !root.present ? pal.negative
                                           : root.toolState === "running" ? pal.positive
                                           : pal.accent

    function refresh() {
        if (root.tool === "")
            return
        info.connectSource("sh " + JSON.stringify(root.aiSh) + " info " + JSON.stringify(root.tool))
    }

    P5Support.DataSource {
        id: info
        engine: "executable"
        onNewData: (source, data) => {
            disconnectSource(source)  // one-shot: a source left connected never runs the same command again
            const f = (data["stdout"] || "").trim().split("|")
            if (f.length < 5 || !source.endsWith("info " + JSON.stringify(root.tool)))
                return
            root.pretty = f[0]
            root.binary = f[1]
            root.version = f[2]
            root.toolState = f[3]
            root.hint = f[4]
        }
    }

    P5Support.DataSource {
        id: runner
        engine: "executable"
        onNewData: (source, data) => disconnectSource(source)  // one-shot: a source left connected never runs the same command again
    }

    Component.onCompleted: root.refresh()
    // nothing of the previous tool may stay on screen while the next one is read
    onToolChanged: {
        root.sessions = []
        root.filter = ""
        root.version = ""
        root.toolState = ""
        root.hint = ""
        root.pretty = root.tool
        root.reload()
        root.refresh()
    }
    function reload() {
        root.loading = true
        if (daemon.live) root.loadSessions(daemon.snapshot.ai_rev)
    }

    RowLayout {
        Layout.fillWidth: true
        spacing: 10

        Rectangle {
            implicitWidth: pal.gw(40)
            implicitHeight: pal.gw(40)
            radius: height / 2
            color: pal.accentSoft

            Kirigami.Icon {
                anchors.centerIn: parent
                implicitWidth: pal.gw(20)
                implicitHeight: pal.gw(20)
                source: "utilities-terminal"
            }
        }

        ColumnLayout {
            Layout.fillWidth: true
            spacing: 1
            Controls.Label {
                Layout.fillWidth: true
                text: root.pretty
                color: pal.text
                font.pixelSize: pal.fw(14)
                font.weight: Font.DemiBold
                elide: Text.ElideRight
            }
            Controls.Label {
                Layout.fillWidth: true
                text: root.hint
                color: pal.dim
                font.pixelSize: pal.fw(9)
                elide: Text.ElideRight
            }
        }

        Rectangle {
            implicitHeight: pal.gw(20)
            implicitWidth: stateLabel.implicitWidth + pal.gw(14)
            radius: pal.r(10)
            color: pal.alpha(root.stateColor, 0.16)
            border.width: 1
            border.color: pal.alpha(root.stateColor, 0.45)

            Controls.Label {
                id: stateLabel
                anchors.centerIn: parent
                text: root.toolState === "" ? "checking" : root.toolState
                color: root.stateColor
                font.pixelSize: pal.fw(8)
                font.weight: Font.DemiBold
            }
        }
    }

    Rectangle {
        Layout.fillWidth: true
        implicitHeight: pal.gw(26)
        radius: pal.r(7)
        color: pal.sunken

        RowLayout {
            anchors.fill: parent
            anchors.leftMargin: 8
            anchors.rightMargin: 8
            spacing: 6

            Controls.Label {
                text: root.binary !== "" ? root.binary : "not installed"
                color: root.present ? pal.text : pal.negative
                font.family: "monospace"
                font.pixelSize: pal.fw(9)
            }
            Item { Layout.fillWidth: true }
            Controls.Label {
                text: root.version !== "" ? root.version : ""
                color: pal.dim
                font.family: "monospace"
                font.pixelSize: pal.fw(8)
                elide: Text.ElideRight
                Layout.maximumWidth: pal.gw(150)
            }
        }
    }

    // ---- sessions
    RowLayout {
        Layout.fillWidth: true
        visible: root.present
        Controls.Label { text: "SESSIONS"; color: pal.faint; font.pixelSize: pal.fw(8); font.letterSpacing: 1 }
        Controls.Label { text: root.sessions.length > 0 ? root.sessions.length : ""; color: pal.faint; font.pixelSize: pal.fw(8) }
        Item { Layout.fillWidth: true }
    }
    Controls.TextField {
        Layout.fillWidth: true
        visible: root.present && root.sessions.length > 3
        placeholderText: "Filter sessions"
        font.pixelSize: pal.fw(10)
        text: root.filter
        onTextChanged: root.filter = text
    }
    ListView {
        id: sessList
        Layout.fillWidth: true
        Layout.fillHeight: true
        Layout.minimumHeight: pal.gw(40)
        visible: root.present
        clip: true
        spacing: 3
        model: root.shown
        boundsBehavior: Flickable.StopAtBounds
        Controls.ScrollBar.vertical: SlimScrollBar { policy: Controls.ScrollBar.AsNeeded }
        section.property: "dir"
        section.delegate: RowLayout {
            required property string section
            width: sessList.width
            Controls.Label {
                Layout.fillWidth: true
                text: root.shortDir(section)
                color: pal.dim; font.pixelSize: pal.fw(9); font.bold: true; elide: Text.ElideMiddle
            }
            Controls.ToolButton {
                text: "+"
                implicitHeight: pal.gw(18); implicitWidth: pal.gw(22)
                Tip { shown: parent.hovered; text: "New session in this project" }
                onClicked: root.newIn(section)
            }
        }
        delegate: Rectangle {
            id: srow
            required property var modelData
            width: sessList.width - 10
            implicitHeight: pal.gw(34)
            radius: pal.r(6)
            color: smouse.containsMouse ? pal.surfaceHi : pal.surface
            border.width: 1
            border.color: smouse.containsMouse ? pal.lineHot : pal.line
            ColumnLayout {
                anchors.fill: parent; anchors.leftMargin: 8; anchors.rightMargin: 8
                spacing: 0
                Controls.Label { Layout.fillWidth: true; text: srow.modelData.title; color: pal.text; font.pixelSize: pal.fw(10); elide: Text.ElideRight }
                Controls.Label {
                    Layout.fillWidth: true
                    text: root.ago(srow.modelData.updated) + "  ·  " + srow.modelData.messages + " messages" + (srow.modelData.model ? "  ·  " + srow.modelData.model : "")
                    color: pal.dim; font.pixelSize: pal.fw(8); elide: Text.ElideRight
                }
            }
            MouseArea { id: smouse; anchors.fill: parent; hoverEnabled: true; onClicked: root.resume(srow.modelData) }
            Tip { shown: smouse.containsMouse; text: "Resume in " + root.shortDir(srow.modelData.dir) }
        }
        Controls.Label {
            anchors.centerIn: parent
            visible: sessList.count === 0
            text: root.loading ? "Refreshing the session list \u2026" : root.sessions.length === 0 ? "No sessions yet" : "No session matches"
            color: pal.faint; font.pixelSize: pal.fw(9)
        }
    }

    RowLayout {
        Layout.fillWidth: true
        spacing: 6

        HeaderButton {
            Layout.fillWidth: true
            text: "Open"
            enabled: root.present
            onClicked: root.runRequested(root.binary, root.pretty)
        }
        HeaderButton {
            text: "Sandbox"
            enabled: root.present
            onClicked: root.runRequested(JSON.stringify(root.sandboxSh) + " open agent " + root.binary,
                                         root.pretty + " (sandbox)")
        }
        HeaderButton {
            text: "Refresh"
            onClicked: { root.reload(); root.refresh() }
        }
    }

    Controls.Label {
        Layout.fillWidth: true
        visible: !root.present
        text: "Install or remove it from the Samurai Toolbox."
        color: pal.dim
        font.pixelSize: pal.fw(9)
        wrapMode: Text.WordWrap
    }
}
