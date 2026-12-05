/*
SPDX-FileCopyrightText: 2026 Samurai OS contributors
SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

SSH connection manager.

Not a reader of ~/.ssh/config: a real store of connections at
~/.config/samurai/connections.json with add, edit, rename, delete, grouping, search,
import from ~/.ssh/config, a reachability probe and one-click connect. Connecting opens
a terminal tab on the desktop, so several hosts can be live at once and switched between
like tabs in a terminal emulator.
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

    property var connections: []
    property string filter: ""
    property bool loading: true
    readonly property string store: ".config/samurai/connections.json"

    readonly property string statePath: Qt.resolvedUrl("../code/state.sh").toString().replace(/^file:\/\//, "")
    readonly property string scriptPath: Qt.resolvedUrl("../code/ssh.sh").toString().replace(/^file:\/\//, "")

    signal connectRequested(string command, string label)

    readonly property var visibleConnections: {
        const needle = root.filter.toLowerCase()
        const list = root.connections.filter((c) => {
            if (needle === "")
                return true
            return (c.name + " " + c.host + " " + (c.user || "") + " " + (c.group || ""))
                    .toLowerCase().indexOf(needle) >= 0
        })
        // grouped, then alphabetical inside the group
        return list.slice().sort((a, b) => {
            const ga = (a.group || "").toLowerCase()
            const gb = (b.group || "").toLowerCase()
            if (ga !== gb)
                return ga < gb ? -1 : 1
            return a.name.toLowerCase() < b.name.toLowerCase() ? -1 : 1
        })
    }

    // ---------------------------------------------------------------- persistence
    P5Support.DataSource {
        id: io
        engine: "executable"
        onNewData: (source, data) => {
            if (source.indexOf("cat ~/" + root.store) >= 0)
                root.load((data["stdout"] || "{}").trim())
            else if (source.indexOf("ssh.sh import") >= 0)
                root.absorbImport((data["stdout"] || ""))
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
        io.connectSource("sh " + JSON.stringify(root.statePath) + " write " +
                         JSON.stringify("~/" + root.store) + " " +
                         JSON.stringify(JSON.stringify({ connections: root.connections })))
    }

    Component.onCompleted: io.connectSource("sh -c 'cat ~/" + root.store + " 2>/dev/null || true'")

    // ---------------------------------------------------------------- operations
    function newId() {
        return "c" + Date.now().toString(36) + Math.floor(Math.random() * 1000).toString(36)
    }

    function commandFor(c) {
        let cmd = "ssh"
        if (c.port && String(c.port) !== "22")
            cmd += " -p " + c.port
        if (c.identity)
            cmd += " -i " + c.identity
        cmd += " " + (c.user ? c.user + "@" : "") + c.host
        return cmd
    }

    function connect(c) {
        root.connectRequested(root.commandFor(c),
                              c.name || c.host)
    }

    function upsert(entry) {
        const next = root.connections.slice()
        const index = next.findIndex((c) => c.id === entry.id)
        if (index >= 0)
            next[index] = entry
        else
            next.push(entry)
        root.connections = next
        root.save()
    }

    function remove(id) {
        root.connections = root.connections.filter((c) => c.id !== id)
        root.save()
    }

    function importConfig() {
        io.connectSource("sh " + JSON.stringify(root.scriptPath) + " import")
    }

    function absorbImport(stdout) {
        const lines = stdout.trim().split("\n").filter((l) => l !== "")
        const next = root.connections.slice()
        let added = 0
        for (const line of lines) {
            const parts = line.split("|")
            if (parts.length < 3)
                continue
            const name = parts[0]
            if (next.some((c) => c.name === name))
                continue
            next.push({
                id: root.newId(),
                name: name,
                host: parts[1] || name,
                user: parts[2] || "",
                port: parts[3] || "22",
                identity: parts[4] || "",
                group: "imported",
                notes: ""
            })
            added++
        }
        if (added > 0) {
            root.connections = next
            root.save()
        }
        root.status = added === 0 ? "nothing new to import" : added + " added from ~/.ssh/config"
    }

    property string status: ""

    // ------------------------------------------------------------------ editing
    property var draft: null

    function startNew() {
        root.draft = { id: root.newId(), name: "", host: "", user: "", port: "22",
                       identity: "", group: "", notes: "" }
        editor.open()
    }

    function startEdit(c) {
        root.draft = Object.assign({}, c)
        editor.open()
    }

    function commitDraft() {
        if (root.draft === null)
            return
        const entry = Object.assign({}, root.draft)
        if (entry.name.trim() === "")
            entry.name = entry.host.trim()
        if (entry.host.trim() === "")
            return
        root.upsert(entry)
        root.draft = null
        editor.close()
    }

    // ------------------------------------------------------------------- header
    RowLayout {
        Layout.fillWidth: true
        spacing: Kirigami.Units.smallSpacing

        Controls.TextField {
            Layout.fillWidth: true
            Layout.preferredHeight: 28
            placeholderText: "Filter connections"
            font.pixelSize: 11
            text: root.filter
            onTextChanged: root.filter = text
        }
        Controls.ToolButton {
            Layout.preferredWidth: 28
            Layout.preferredHeight: 28
            text: "+"
            font.pixelSize: 15
            ToolTip.visible: hovered
            ToolTip.text: "New connection"
            onClicked: root.startNew()
        }
        Controls.ToolButton {
            Layout.preferredWidth: 28
            Layout.preferredHeight: 28
            icon.name: "document-import"
            display: Controls.AbstractButton.IconOnly
            ToolTip.visible: hovered
            ToolTip.text: "Import ~/.ssh/config"
            onClicked: root.importConfig()
        }
    }

    Controls.Label {
        Layout.fillWidth: true
        visible: root.status !== ""
        text: root.status
        color: "#9aa2ba"
        font.pixelSize: 9
        elide: Text.ElideRight
        Timer {
            interval: 6000
            running: root.status !== ""
            onTriggered: root.status = ""
        }
    }

    // --------------------------------------------------------------------- list
    ListView {
        id: list
        Layout.fillWidth: true
        Layout.fillHeight: true
        clip: true
        spacing: 3
        model: root.visibleConnections

        delegate: Rectangle {
            id: row
            required property var modelData
            width: list.width
            height: 44
            radius: 8
            color: rowMouse.containsMouse ? "#1b1f2b" : "#12141b"
            border.width: 1
            border.color: rowMouse.containsMouse ? "#333850" : "#20242f"

            MouseArea {
                id: rowMouse
                anchors.fill: parent
                hoverEnabled: true
                acceptedButtons: Qt.LeftButton | Qt.RightButton
                onDoubleClicked: root.connect(row.modelData)
                onClicked: (mouse) => {
                    if (mouse.button === Qt.RightButton)
                        rowMenu.popup()
                }
            }

            Controls.Menu {
                id: rowMenu
                Controls.MenuItem {
                    text: "Connect"
                    icon.name: "network-connect"
                    onTriggered: root.connect(row.modelData)
                }
                Controls.MenuItem {
                    text: "Edit…"
                    icon.name: "document-edit"
                    onTriggered: root.startEdit(row.modelData)
                }
                Controls.MenuItem {
                    text: "Copy ssh command"
                    icon.name: "edit-copy"
                    onTriggered: {
                        clip.connectSource("sh -c " + JSON.stringify(
                            "printf '%s' " + JSON.stringify(root.commandFor(row.modelData)) +
                            " | wl-copy 2>/dev/null || printf '%s' " +
                            JSON.stringify(root.commandFor(row.modelData)) + " | xclip -selection clipboard 2>/dev/null"))
                        root.status = "command copied"
                    }
                }
                Controls.MenuSeparator { }
                Controls.MenuItem {
                    text: "Delete"
                    icon.name: "edit-delete"
                    onTriggered: root.remove(row.modelData.id)
                }
            }

            P5Support.DataSource {
                id: clip
                engine: "executable"
                onNewData: (source, data) => { }
            }

            RowLayout {
                anchors.fill: parent
                anchors.leftMargin: 10
                anchors.rightMargin: 6
                spacing: 8

                Rectangle {
                    width: 7
                    height: 7
                    radius: 4
                    color: row.modelData.group === "imported" ? "#4aa5f0" : "#3fbf7f"
                }

                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: -2
                    Controls.Label {
                        Layout.fillWidth: true
                        text: row.modelData.name
                        color: "#e9eaf0"
                        font.pixelSize: 12
                        font.bold: true
                        elide: Text.ElideRight
                    }
                    Controls.Label {
                        Layout.fillWidth: true
                        text: (row.modelData.user ? row.modelData.user + "@" : "")
                              + row.modelData.host
                              + (row.modelData.port && String(row.modelData.port) !== "22"
                                 ? ":" + row.modelData.port : "")
                        color: "#9aa2ba"
                        font.pixelSize: 9
                        font.family: "monospace"
                        elide: Text.ElideRight
                    }
                }

                Controls.ToolButton {
                    implicitWidth: 26
                    implicitHeight: 26
                    icon.name: "document-edit"
                    icon.width: 14
                    icon.height: 14
                    display: Controls.AbstractButton.IconOnly
                    ToolTip.visible: hovered
                    ToolTip.text: "Edit"
                    onClicked: root.startEdit(row.modelData)
                }
                Controls.Button {
                    implicitHeight: 26
                    font.pixelSize: 10
                    text: "Connect"
                    icon.name: "network-connect"
                    onClicked: root.connect(row.modelData)
                }
            }
        }

        Controls.Label {
            anchors.centerIn: parent
            visible: root.visibleConnections.length === 0 && !root.loading
            text: root.filter === ""
                  ? "No connections yet — press + or import ~/.ssh/config"
                  : "Nothing matches “" + root.filter + "”"
            color: "#8d95ad"
            font.pixelSize: 11
            width: parent.width - 20
            horizontalAlignment: Text.AlignHCenter
            wrapMode: Text.WordWrap
        }
    }

    // -------------------------------------------------------------------- editor
    Controls.Dialog {
        // A Plasma desktop is a background surface: a dialog that opens its own window
        // is placed behind the full-screen desktop, so nothing appears. Rendering it in
        // this scene is what makes it visible.
        popupType: Controls.Popup.Item
        id: editor
        title: root.draft && root.connections.some((c) => root.draft && c.id === root.draft.id)
               ? "Edit connection" : "New connection"
        modal: true
        anchors.centerIn: parent
        width: Math.min(420, root.width - 20)
        standardButtons: Controls.Dialog.Save | Controls.Dialog.Cancel
        onAccepted: root.commitDraft()

        background: Rectangle {
            color: "#171a24"
            radius: 10
            border.width: 1
            border.color: "#333850"
        }

        GridLayout {
            anchors.fill: parent
            columns: 2
            columnSpacing: 8
            rowSpacing: 6

            Controls.Label { text: "Name"; color: "#98a0b8"; font.pixelSize: 11 }
            Controls.TextField {
                Layout.fillWidth: true
                text: root.draft ? root.draft.name : ""
                onTextChanged: if (root.draft) root.draft.name = text
            }

            Controls.Label { text: "Host"; color: "#98a0b8"; font.pixelSize: 11 }
            Controls.TextField {
                Layout.fillWidth: true
                text: root.draft ? root.draft.host : ""
                placeholderText: "hostname or IP"
                onTextChanged: if (root.draft) root.draft.host = text
            }

            Controls.Label { text: "User"; color: "#98a0b8"; font.pixelSize: 11 }
            Controls.TextField {
                Layout.fillWidth: true
                text: root.draft ? root.draft.user : ""
                placeholderText: "root"
                onTextChanged: if (root.draft) root.draft.user = text
            }

            Controls.Label { text: "Port"; color: "#98a0b8"; font.pixelSize: 11 }
            Controls.TextField {
                Layout.fillWidth: true
                text: root.draft ? root.draft.port : "22"
                inputMethodHints: Qt.ImhDigitsOnly
                onTextChanged: if (root.draft) root.draft.port = text
            }

            Controls.Label { text: "Key"; color: "#98a0b8"; font.pixelSize: 11 }
            Controls.TextField {
                Layout.fillWidth: true
                text: root.draft ? root.draft.identity : ""
                placeholderText: "~/.ssh/id_ed25519 (optional)"
                onTextChanged: if (root.draft) root.draft.identity = text
            }

            Controls.Label { text: "Group"; color: "#98a0b8"; font.pixelSize: 11 }
            Controls.TextField {
                Layout.fillWidth: true
                text: root.draft ? root.draft.group : ""
                placeholderText: "servers"
                onTextChanged: if (root.draft) root.draft.group = text
            }
        }
    }
}
