/*
SPDX-FileCopyrightText: 2026 Samurai OS contributors
SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

Shortcuts: pinned applications, launched the way Plasma launches them.

The pins are the user's, not the programmer's: they live in
~/.config/samurai/shortcuts.json, a right-click unpins, and the last tile opens a picker
that lists what is actually installed. On a fresh account the picker's absence would leave
an empty widget, so the defaults below are used until the file exists.

The picker is drawn inside the pane rather than opened as a dialog: a dialog is its own
window, and this pane lives in the desktop window, which KWin keeps at the bottom -- the
dialog would open behind it and the button would look dead.
*/
import QtQuick
import QtQuick.Window
import QtQuick.Controls
import QtQuick.Controls as Controls
import QtQuick.Layouts
import org.kde.kirigami as Kirigami
import org.kde.plasma.plasma5support as P5Support

ColumnLayout {
    id: root
    spacing: Kirigami.Units.smallSpacing

    DesktopPalette { id: pal }

    readonly property var defaults: [
        { name: "Konsole",  desktop: "org.kde.konsole.desktop",   icon: "utilities-terminal" },
        { name: "Dolphin",  desktop: "org.kde.dolphin.desktop",   icon: "system-file-manager" },
        { name: "Kate",     desktop: "org.kde.kate.desktop",      icon: "kate" },
        { name: "Firefox",  desktop: "firefox.desktop",           icon: "firefox" },
        { name: "Toolbox",  desktop: "samurai-toolbox.desktop",   icon: "applications-system" },
        { name: "Settings", desktop: "systemsettings.desktop",    icon: "preferences-system" }
    ]

    property var apps: []
    property bool picking: false
    property var available: []
    property string filter: ""

    readonly property var shown: {
        const needle = root.filter.toLowerCase()
        return root.available.filter((a) => needle === "" || a.name.toLowerCase().indexOf(needle) >= 0)
    }

    readonly property string statePath: Qt.resolvedUrl("../code/state.sh").toString().replace(/^file:\/\//, "")
    readonly property string scriptPath: Qt.resolvedUrl("../code/shortcuts.sh").toString().replace(/^file:\/\//, "")
    readonly property string actionsPath: Qt.resolvedUrl("../code/actions.sh").toString().replace(/^file:\/\//, "")
    readonly property string store: ".config/samurai/shortcuts.json"

    // One source per job: matching on the command text is a trap, because the helper path
    // is quoted and "state.sh read" never appears in the string it was checking.
    P5Support.DataSource {
        id: reader
        engine: "executable"
        onNewData: (source, data) => { disconnectSource(source); root.load((data["stdout"] || "").trim()) }
    }

    P5Support.DataSource {
        id: scanner
        engine: "executable"
        onNewData: (source, data) => {
            disconnectSource(source)  // one-shot: a source left connected never runs the same command again
            const lines = (data["stdout"] || "").split("\n").filter((l) => l.trim() !== "")
            root.available = lines.map((line) => {
                const parts = line.split("|")
                return { desktop: parts[0], name: parts[1], icon: parts[2] }
            }).filter((a) => a.desktop)
        }
    }

    P5Support.DataSource {
        id: writer
        engine: "executable"
        onNewData: (source, data) => disconnectSource(source)  // one-shot: a source left connected never runs the same command again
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

    Component.onCompleted: reader.connectSource("sh " + JSON.stringify(root.statePath) + " read ~/" + root.store)

    function load(text) {
        if (text === "") {
            root.apps = root.defaults.slice()
            return
        }
        try {
            const data = JSON.parse(text)
            root.apps = Array.isArray(data.apps) && data.apps.length > 0 ? data.apps : root.defaults.slice()
        } catch (e) {
            root.apps = root.defaults.slice()
        }
    }

    function save() {
        writer.connectSource("sh " + JSON.stringify(root.statePath) + " write " +
                             JSON.stringify("~/" + root.store) + " " +
                             JSON.stringify(JSON.stringify({ apps: root.apps })))
    }

    function pin(entry) {
        if (root.apps.some((a) => a.desktop === entry.desktop))
            return
        const next = root.apps.slice()
        next.push({ name: entry.name, desktop: entry.desktop, icon: entry.icon })
        root.apps = next
        root.save()
        root.picking = false
        root.filter = ""
    }

    function unpin(desktop) {
        root.apps = root.apps.filter((a) => a.desktop !== desktop)
        root.save()
    }

    // by desktop id through search.sh (gtk-launch, own app scope): the old path was always
    // /usr/share/applications/<file>, so apps from ~/.local or Flatpak never started
    readonly property string searchSh: Qt.resolvedUrl("../code/search.sh").toString().replace(/^file:\/\//, "")
    function launch(desktopFile) {
        writer.connectSource("sh " + JSON.stringify(root.searchSh) + " launch "
                             + JSON.stringify(desktopFile.replace(/\.desktop$/, "")))
    }

    // the picker lists samurai-desktopd's app index (apps.json, the same as Search):
    // no shell scan; shortcuts.sh only without the daemon
    DesktopState { id: daemon; interval: 10000; awake: root.visible }
    function openPicker() {
        root.picking = true
        root.filter = ""
        Qt.callLater(() => { if (filterField.Window.window) filterField.Window.window.requestActivate(); filterField.forceActiveFocus() })
        if (daemon.live) {
            const xhr = new XMLHttpRequest()
            xhr.onreadystatechange = function () {
                if (xhr.readyState !== XMLHttpRequest.DONE) return
                try {
                    root.available = JSON.parse(xhr.responseText)
                        .map((a) => ({ desktop: a.id + ".desktop", name: a.name, icon: a.icon }))
                } catch (e) { }
            }
            xhr.open("GET", "file://" + daemon.runtimeDir + "/samurai-desktop/apps.json")
            xhr.send()
            return
        }
        scanner.connectSource("sh " + JSON.stringify(root.scriptPath) + " list")
    }

    // ------------------------------------------------------------------ picker
    ColumnLayout {
        Layout.fillWidth: true
        Layout.fillHeight: true
        visible: root.picking
        spacing: 6

        RowLayout {
            Layout.fillWidth: true
            spacing: 6
            Controls.Label {
                text: "Pin an application"
                color: pal.text
                font.pixelSize: pal.fw(12)
                font.bold: true
            }
            Item { Layout.fillWidth: true }
            Controls.ToolButton {
                text: "\u2715"
                font.pixelSize: pal.fw(11)
                onClicked: {
                    root.picking = false
                    root.filter = ""
                }
            }
        }

        Controls.TextField {
            id: filterField
            Layout.fillWidth: true
            placeholderText: "Filter"
            font.pixelSize: pal.fw(11)
            text: root.filter
            onTextChanged: root.filter = text
            Component.onCompleted: if (root.picking) { if (Window.window) Window.window.requestActivate(); forceActiveFocus() }
        }

        ListView {
            Layout.fillWidth: true
            Layout.fillHeight: true
            clip: true
            spacing: 2
            model: root.shown

            delegate: Controls.ItemDelegate {
                required property var modelData
                width: ListView.view.width
                implicitHeight: pal.gw(34)
                onClicked: root.pin(modelData)
                background: Rectangle {
                    radius: pal.r(7)
                    color: parent.hovered ? pal.surfaceHi : "transparent"
                }
                contentItem: RowLayout {
                    spacing: 8
                    Kirigami.Icon {
                        implicitWidth: pal.gw(16)
                        implicitHeight: pal.gw(16)
                        source: modelData.icon || "application-x-executable"
                    }
                    Controls.Label {
                        Layout.fillWidth: true
                        text: modelData.name
                        color: pal.text
                        font.pixelSize: pal.fw(11)
                        elide: Text.ElideRight
                    }
                }
            }
        }

        Controls.Label {
            Layout.fillWidth: true
            visible: root.shown.length === 0
            text: root.available.length === 0 ? "Reading installed applications…" : "Nothing matches"
            color: pal.dim
            font.pixelSize: pal.fw(10)
        }
    }

    // -------------------------------------------------------------------- tiles
    // more room (full screen, a tall cell) = more columns and bigger tiles: at full
    // screen three thin strips with 26 px icons ran across the whole width (QA 2026-12-06)
    readonly property bool roomy: root.height > pal.gw(320)
    GridLayout {
        Layout.fillWidth: true
        columns: Math.max(3, Math.min(8, Math.floor(root.width / pal.gw(root.roomy ? 152 : 96))))
        columnSpacing: 10
        rowSpacing: 10
        visible: !root.picking

        Repeater {
            model: root.apps
            delegate: Rectangle {
                id: tile
                required property var modelData
                Layout.fillWidth: true
                Layout.preferredHeight: pal.gw(root.roomy ? 130 : 68)
                Layout.maximumHeight: pal.gw(root.roomy ? 130 : 68)
                radius: pal.r(12)
                color: tileMouse.containsMouse ? pal.surfaceHi : pal.sunken
                border.width: 0

                ColumnLayout {
                    anchors.centerIn: parent
                    spacing: 4
                    Kirigami.Icon {
                        Layout.alignment: Qt.AlignHCenter
                        implicitWidth: pal.gw(root.roomy ? 56 : 26)
                        implicitHeight: implicitWidth
                        source: tile.modelData.icon || "application-x-executable"
                    }
                    Controls.Label {
                        Layout.alignment: Qt.AlignHCenter
                        text: tile.modelData.name
                        color: pal.text
                        font.pixelSize: pal.fw(root.roomy ? 12 : 9)
                        elide: Text.ElideRight
                        Layout.maximumWidth: tile.width - 12
                    }
                }

                MouseArea {
                    id: tileMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    acceptedButtons: Qt.LeftButton | Qt.RightButton
                    onClicked: (mouse) => {
                        if (mouse.button === Qt.RightButton)
                            root.unpin(tile.modelData.desktop)
                        else
                            root.launch(tile.modelData.desktop)
                    }
                }

                Tip { shown: tileMouse.containsMouse; text: "Click to launch, right-click to unpin" }
            }
        }

        // the last tile is the way in
        Rectangle {
            id: addTile
            Layout.fillWidth: true
            Layout.preferredHeight: pal.gw(root.roomy ? 130 : 68)
            Layout.maximumHeight: pal.gw(root.roomy ? 130 : 68)
            radius: pal.r(12)
            color: addMouse.containsMouse ? pal.surfaceHi : "transparent"
            border.width: 1
            border.color: addMouse.containsMouse ? pal.lineHot : pal.line

            Controls.Label {
                anchors.centerIn: parent
                text: "+"
                color: addMouse.containsMouse ? pal.text : pal.faint
                font.pixelSize: pal.fw(22)
            }

            MouseArea {
                id: addMouse
                anchors.fill: parent
                hoverEnabled: true
                onClicked: root.openPicker()
            }
        }
    }

    Item { Layout.fillHeight: true }
}
