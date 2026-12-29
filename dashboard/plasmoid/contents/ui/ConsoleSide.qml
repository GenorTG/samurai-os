/*
SPDX-FileCopyrightText: 2026 Samurai OS contributors
SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

The console's side panel: saved launches, SSH hosts, AI tools and terminal settings in one place.
Everything here ends in one signal: open a tab that runs a command.
*/
import QtQuick
import QtQuick.Controls as Controls
import QtQuick.Layouts
import org.kde.plasma.plasma5support as P5Support
import "../code/launch.js" as Launch
import "../code/tag.js" as Tag

Rectangle {
    id: root

    property bool wheelStop: true   // the terminal behind the panel is out of reach (WheelGate.qml)
    DesktopPalette { id: pal }

    property string page: "launch"        // launch | hosts | ai | settings
    property int fontPx: 12
    property string scheme: "BreezeModified"
    signal launchRequested(string label, string command, string kind)
    signal settingRequested(string key, var value)
    signal closeRequested()
    property var scripts: []             // recorded scripts, services and timers
    signal scriptRequested(var script)

    color: pal.bg
    border.width: 1
    border.color: pal.lineHot
    radius: pal.r(8)
    MouseArea { anchors.fill: parent; onWheel: (w) => w.accepted = true }   // nothing reaches the terminal below

    readonly property string store: ".config/samurai/launches.json"
    readonly property string statePath: Qt.resolvedUrl("../code/state.sh").toString().replace(/^file:\/\//, "")
    readonly property string aiSh: Qt.resolvedUrl("../code/ai.sh").toString().replace(/^file:\/\//, "")
    property var launches: []
    property var hosts: []               // saved SSH connections, for the form's picker
    property var tools: []               // installed AI tools: {id, name, bin}
    property string aiTool: ""
    property var draft: null             // the launch being added or edited
    property string removing: ""

    P5Support.DataSource {
        id: io
        engine: "executable"
        onNewData: (source, data) => {
            disconnectSource(source)
            const out = (data["stdout"] || "").trim()
            if (source.indexOf("cat ~/" + root.store) >= 0) {
                try { root.launches = JSON.parse(out).launches || [] } catch (e) { root.launches = [] }
            } else if (source.indexOf("connections.json") >= 0) {
                try { root.hosts = JSON.parse(out).connections || [] } catch (e) { root.hosts = [] }
            } else if (/ai\.sh"? list$/.test(source)) {
                root.tools = out.split("\n").map(l => l.split("|")).filter(f => f.length >= 4 && f[0] !== "")
                                .map(f => ({ id: f[0], name: f[1], bin: f[2] }))
                if (root.aiTool === "" && root.tools.length > 0) root.aiTool = root.tools[0].id
            }
        }
    }
    Component.onCompleted: {
        io.connectSource("sh -c 'cat ~/" + root.store + " 2>/dev/null || true'")
        io.connectSource("sh -c 'cat ~/.config/samurai/connections.json 2>/dev/null || true'")
        io.connectSource("sh " + JSON.stringify(root.aiSh) + " list")
    }

    function save(list) {
        root.launches = list
        const text = JSON.stringify({ launches: list })
        if (Tag.stage("~/" + root.store, text)) {
            io.connectSource("sh " + JSON.stringify(root.statePath) + " commit " + JSON.stringify("~/" + root.store)
                             + " " + Tag.slotOf("~/" + root.store) + " #" + Tag.next())
            return
        }
        io.connectSource("sh " + JSON.stringify(root.statePath) + " write " + JSON.stringify("~/" + root.store)
                         + " " + shq(JSON.stringify({ launches: list })))
    }
    function shq(s) { return "'" + String(s).replace(/'/g, "'\\''") + "'" }
    function open(l) {
        const cmd = Launch.command(l)
        if (cmd !== "") root.launchRequested(l.name || l.run || l.host || "Local", cmd, l.host ? "ssh" : "local")
    }
    function edit(l) { root.draft = Object.assign({ id: "", name: "", host: "", dir: "", run: "" }, l || {}) }
    function commit() {
        const d = Object.assign({}, root.draft)
        d.name = d.name.trim() || Launch.summary(d)
        const list = root.launches.slice()
        const at = list.findIndex(x => x.id === d.id)
        if (at >= 0) list[at] = d
        else { d.id = "l" + Date.now().toString(36); list.push(d) }
        root.draft = null
        root.save(list)
    }

    component Field: ColumnLayout {
        property alias label: caption.text
        property alias text: input.text
        property alias hint: input.placeholderText
        signal edited(string value)
        spacing: 2
        Layout.fillWidth: true
        Controls.Label { id: caption; color: pal.dim; font.pixelSize: pal.fw(10) }
        Controls.TextField { id: input; Layout.fillWidth: true; font.pixelSize: pal.fw(11); onTextEdited: parent.edited(text) }
    }

    ColumnLayout {
        anchors.fill: parent
        anchors.margins: 10
        spacing: 10

        RowLayout {
            Layout.fillWidth: true
            spacing: 6
            Repeater {
                model: [["launch", "Saved"], ["hosts", "SSH"], ["ai", "AI agents"], ["settings", "Settings"]]
                delegate: HeaderButton {
                    required property var modelData
                    Layout.fillWidth: true
                    text: modelData[1]
                    pixelSize: pal.fw(11)
                    textColor: root.page === modelData[0] ? pal.accent : pal.text
                    onClicked: { root.page = modelData[0]; root.draft = null }
                }
            }
            HeaderButton { Layout.preferredWidth: pal.gw(28); text: "\u2715"; pixelSize: pal.fw(11); onClicked: root.closeRequested() }
        }

        // ---------------------------------------------------------------- saved launches
        ColumnLayout {
            visible: root.page === "launch" && root.draft === null
            Layout.fillWidth: true
            Layout.fillHeight: true
            spacing: 8
            Controls.Label { text: "PROFILES"; color: pal.faint; font.pixelSize: pal.fw(9); font.letterSpacing: 1 }
            HeaderButton { Layout.fillWidth: true; text: "+ New profile"; pixelSize: pal.fw(11); onClicked: root.edit(null) }
            Controls.Label {
                visible: root.launches.length === 0
                Layout.fillWidth: true
                wrapMode: Text.WordWrap
                color: pal.dim
                font.pixelSize: pal.fw(10)
                text: "A profile is a machine, a folder and a command, opened in a tab with one click. For example: ssh to a server, cd into a project, run claude."
            }
            ListView {
                Layout.fillWidth: true
                Layout.fillHeight: true
                Layout.leftMargin: -2
                Layout.rightMargin: -2
                clip: true
                spacing: 6
                model: root.launches
                delegate: Rectangle {
                    id: row
                    required property var modelData
                    x: 2
                    width: ListView.view.width - 4
                    height: rowBody.implicitHeight + pal.gw(16)
                    color: pal.surface
                    border.width: 1
                    border.color: pal.line
                    radius: pal.r(6)
                    ColumnLayout {
                        id: rowBody
                        anchors.fill: parent
                        anchors.margins: 8
                        spacing: 4
                        Controls.Label { Layout.fillWidth: true; text: row.modelData.name; color: pal.text; font.bold: true; font.pixelSize: pal.fw(12); elide: Text.ElideRight }
                        Controls.Label { Layout.fillWidth: true; text: Launch.summary(row.modelData); color: pal.dim; font.pixelSize: pal.fw(9); elide: Text.ElideMiddle }
                        RowLayout {
                            spacing: 6
                            HeaderButton { text: "Open"; pixelSize: pal.fw(10); textColor: pal.accent; onClicked: root.open(row.modelData) }
                            HeaderButton { text: "Edit"; pixelSize: pal.fw(10); onClicked: root.edit(row.modelData) }
                            HeaderButton {
                                text: root.removing === row.modelData.id ? "Really delete?" : "Delete"
                                pixelSize: pal.fw(10)
                                onClicked: {
                                    if (root.removing !== row.modelData.id) { root.removing = row.modelData.id; return }
                                    root.removing = ""
                                    root.save(root.launches.filter(x => x.id !== row.modelData.id))
                                }
                            }
                        }
                    }
                }
            }
        }

        ColumnLayout {
            visible: root.page === "launch" && root.draft === null
            Layout.fillWidth: true
            spacing: 6
            Rectangle { Layout.fillWidth: true; Layout.preferredHeight: 1; color: pal.line }
            Controls.Label { text: "SCRIPTS"; color: pal.faint; font.pixelSize: pal.fw(9); font.letterSpacing: 1 }
            Controls.Label {
                visible: root.scripts.length === 0
                Layout.fillWidth: true
                wrapMode: Text.WordWrap
                color: pal.dim
                font.pixelSize: pal.fw(10)
                text: "Press Record above a terminal, type the commands, then save them. They appear here."
            }
            Flow {
                Layout.fillWidth: true
                spacing: 6
                Repeater {
                    model: root.scripts
                    delegate: HeaderButton {
                        required property var modelData
                        text: "\u25B6 " + modelData.name + (modelData.kind === "script" ? "" : " (" + modelData.kind + ")")
                        pixelSize: pal.fw(10)
                        onClicked: root.scriptRequested(modelData)
                    }
                }
            }
        }

        // ---------------------------------------------------------------- the form
        ColumnLayout {
            visible: root.page === "launch" && root.draft !== null
            Layout.fillWidth: true
            Layout.fillHeight: true
            spacing: 8
            // the fields scroll in a short widget; the buttons stay where they are
            Flickable {
                id: formScroll
                Layout.fillWidth: true
                Layout.leftMargin: -2
                Layout.rightMargin: -2
                Layout.fillHeight: true
                clip: true
                contentWidth: width
                contentHeight: fields.implicitHeight
                boundsBehavior: Flickable.StopAtBounds
                Controls.ScrollBar.vertical: SlimScrollBar { }
            ColumnLayout {
            id: fields
            x: 2
            width: formScroll.width - 4 - (formScroll.contentHeight > formScroll.height ? 14 : 0)
            spacing: 8
            Field { label: "Name"; hint: "optional"; text: root.draft ? root.draft.name : ""; onEdited: (v) => root.draft.name = v }
            RowLayout {
                spacing: 6
                Field {
                    id: hostField
                    label: "Machine (empty = this computer)"; hint: "user@host or user@host:port"
                    text: root.draft ? root.draft.host : ""
                    onEdited: (v) => root.draft = Object.assign({}, root.draft, { host: v })
                }
                HeaderButton { Layout.alignment: Qt.AlignBottom; visible: root.hosts.length > 0; text: "Saved \u25BE"; pixelSize: pal.fw(10); onClicked: hostMenu.popup() }
                SmartMenu {
                    id: hostMenu
                    Repeater {
                        model: root.hosts
                        delegate: Controls.MenuItem {
                            required property var modelData
                            text: modelData.name
                            onTriggered: root.draft = Object.assign({}, root.draft, { host: (modelData.user ? modelData.user + "@" : "")
                                + modelData.host + (modelData.port && String(modelData.port) !== "22" ? ":" + modelData.port : "") })
                        }
                    }
                }
            }
            Controls.Label {
                visible: root.draft !== null && !Launch.validHost(root.draft.host)
                text: "That is not a machine name."
                color: pal.negative
                font.pixelSize: pal.fw(10)
            }
            Field { label: "Folder"; hint: "~/projects/thing"; text: root.draft ? root.draft.dir : ""; onEdited: (v) => root.draft.dir = v }
            Field { label: "Run"; hint: "claude"; text: root.draft ? root.draft.run : ""; onEdited: (v) => root.draft.run = v }
            Flow {
                Layout.fillWidth: true
                spacing: 6
                Repeater {
                    model: root.tools
                    delegate: HeaderButton {
                        required property var modelData
                        text: modelData.bin.replace(/^.*\//, "")
                        pixelSize: pal.fw(10)
                        onClicked: root.draft = Object.assign({}, root.draft, { run: text })
                    }
                }
            }
            }
            }
            RowLayout {
                spacing: 6
                HeaderButton { text: "Save"; pixelSize: pal.fw(11); textColor: pal.accent; enabled: root.draft !== null && Launch.validHost(root.draft.host); onClicked: root.commit() }
                HeaderButton { text: "Open once"; pixelSize: pal.fw(11); onClicked: root.open(root.draft) }
                HeaderButton { text: "Cancel"; pixelSize: pal.fw(11); onClicked: root.draft = null }
            }
        }

        // ---------------------------------------------------------------- hosts
        Loader {
            visible: root.page === "hosts"
            active: visible
            Layout.fillWidth: true
            Layout.fillHeight: true
            sourceComponent: SshPane {
                onConnectRequested: (command, label) => root.launchRequested(label, command, "ssh")
            }
        }

        // ---------------------------------------------------------------- AI tools
        ColumnLayout {
            visible: root.page === "ai"
            Layout.fillWidth: true
            Layout.fillHeight: true
            spacing: 8
            Controls.Label {
                visible: root.tools.length === 0
                Layout.fillWidth: true
                wrapMode: Text.WordWrap
                color: pal.dim
                font.pixelSize: pal.fw(10)
                text: "No AI command-line tool is installed. Add one in the toolbox (Claude Code, Codex or OpenCode)."
            }
            Flow {
                Layout.fillWidth: true
                spacing: 6
                Repeater {
                    model: root.tools
                    delegate: HeaderButton {
                        required property var modelData
                        text: modelData.name
                        pixelSize: pal.fw(10)
                        textColor: root.aiTool === modelData.id ? pal.accent : pal.text
                        onClicked: root.aiTool = modelData.id
                    }
                }
            }
            Loader {
                Layout.fillWidth: true
                Layout.fillHeight: true
                active: root.page === "ai" && root.aiTool !== ""
                sourceComponent: AiPane {
                    tool: root.aiTool
                    binary: (root.tools.find(t => t.id === root.aiTool) || {}).bin || ""
                    onRunRequested: (command, label) => root.launchRequested(label, command, "ai")
                }
            }
        }

        // ---------------------------------------------------------------- settings
        ColumnLayout {
            visible: root.page === "settings"
            Layout.fillWidth: true
            Layout.fillHeight: true
            spacing: 8
            Controls.Label { text: "Text size"; color: pal.dim; font.pixelSize: pal.fw(10) }
            RowLayout {
                spacing: 6
                HeaderButton { Layout.preferredWidth: pal.gw(34); text: "\u2212"; pixelSize: pal.fw(13); enabled: root.fontPx > 9; onClicked: root.settingRequested("fontPx", root.fontPx - 1) }
                Controls.Label { text: pal.fw(root.fontPx) + " px"; color: pal.text; font.pixelSize: pal.fw(12); Layout.preferredWidth: pal.gw(44); horizontalAlignment: Text.AlignHCenter }
                HeaderButton { Layout.preferredWidth: pal.gw(34); text: "+"; pixelSize: pal.fw(13); enabled: root.fontPx < 20; onClicked: root.settingRequested("fontPx", root.fontPx + 1) }
            }
            Controls.Label { text: "Colours"; color: pal.dim; font.pixelSize: pal.fw(10) }
            Flow {
                Layout.fillWidth: true
                spacing: 6
                Repeater {
                    model: [["BreezeModified", "Samurai dark"], ["WhiteOnBlack", "Black"], ["DarkPastels", "Pastels"], ["Solarized", "Solarized"],
                            ["Tango", "Tango"], ["GreenOnBlack", "Green"], ["BlackOnWhite", "Light"], ["SolarizedLight", "Solarized light"]]
                    delegate: HeaderButton {
                        required property var modelData
                        text: modelData[1]
                        pixelSize: pal.fw(10)
                        textColor: root.scheme === modelData[0] ? pal.accent : pal.text
                        onClicked: root.settingRequested("scheme", modelData[0])
                    }
                }
            }
            Item { Layout.fillHeight: true }
        }
    }
}
