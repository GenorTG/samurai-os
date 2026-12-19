/*
SPDX-FileCopyrightText: 2026 Samurai OS contributors
SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

Search: one field over results that launch as you pick them.

The backend (code/search.sh) reads installed desktop entries and a few desktop actions,
so this is not a hardcoded list of nouns: install an application and it is here. Arrows
move, Return launches, Escape clears; the mouse does the same thing.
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
    spacing: 8

    DesktopPalette { id: pal }

    property string query: ""
    property var results: []
    property int current: 0

    readonly property string searchSh: Qt.resolvedUrl("../code/search.sh").toString().replace(/^file:\/\//, "")

    // ---- in-process search over samurai-desktopd's index (apps.json): typing starts no
    // process. search.sh is the fallback when the daemon is not running (~800 ms/query).
    DesktopState {
        id: daemon
        interval: 3000
        onSnapshotChanged: {
            if (daemon.live && daemon.snapshot.apps_rev !== root.appsRev)
                root.loadApps(daemon.snapshot.apps_rev)
        }
    }
    property var apps: []
    property int appsRev: -1
    readonly property var actions: [
        { id: "@toolbox",  name: "Samurai Toolbox", icon: "applications-system", kind: "Action", comment: "Updates, health, apps and cleanup" },
        { id: "@settings", name: "System Settings", icon: "preferences-system",  kind: "Action", comment: "Change how this machine behaves" },
        { id: "@terminal", name: "Konsole",         icon: "utilities-terminal",  kind: "Action", comment: "A terminal window" },
        { id: "@lock",     name: "Lock screen",     icon: "system-lock-screen",  kind: "Action", comment: "Step away for a moment" }
    ]
    function loadApps(rev) {
        const xhr = new XMLHttpRequest()
        xhr.onreadystatechange = function () {
            if (xhr.readyState !== XMLHttpRequest.DONE) return
            try {
                root.apps = JSON.parse(xhr.responseText)
                root.appsRev = rev
                root.request(root.query)
            } catch (e) { }
        }
        xhr.open("GET", "file://" + daemon.runtimeDir + "/samurai-desktop/apps.json")
        xhr.send()
    }
    function filterLocal(text) {
        const q = text.trim().toLowerCase()
        const out = []
        for (let i = 0; i < root.apps.length; i++) {
            const a = root.apps[i]
            if (q !== "" && a.hay.indexOf(q) < 0) continue
            // name starts with it, then name contains it, then any other field: "calc"
            // must find KCalc before a spreadsheet that only lists calc as a keyword
            const at = q === "" ? 0 : a.name.toLowerCase().indexOf(q)
            out.push({ rank: at === 0 ? 0 : at > 0 ? 1 : 2,
                       id: a.id, name: a.name, icon: a.icon, kind: "Application", comment: a.comment })
        }
        for (let i = 0; i < root.actions.length; i++) {
            const a = root.actions[i]
            const hay = (a.id + " " + a.name + " " + a.icon + " " + a.comment).toLowerCase()
            if (hay.indexOf(q) >= 0) out.push(Object.assign({ rank: 0 }, a))
        }
        out.sort((x, y) => (q !== "" ? x.rank - y.rank : 0) || x.name.localeCompare(y.name))
        root.results = out.slice(0, q === "" ? 10 : 30)
        root.current = root.results.length > 0 ? 0 : -1
    }

    function request(text) {
        if (root.appsRev >= 0) {
            root.filterLocal(text)
            return
        }
        if (text.trim() === "") {
            backend.connectSource("sh " + JSON.stringify(root.searchSh) + " query ''")
            return
        }
        backend.connectSource("sh " + JSON.stringify(root.searchSh) + " query " + JSON.stringify(text))
    }

    function launch(index) {
        if (index < 0 || index >= root.results.length)
            return
        const entry = root.results[index]
        runner.connectSource("sh " + JSON.stringify(root.searchSh) + " launch " + JSON.stringify(entry.id))
        // No "Launched X" footer (Genor 2026-12-06: ugly, says nothing): the window
        // appearing in the taskbar is the feedback. Reset the field for the next search.
        field.text = ""
    }

    function move(step) {
        if (root.results.length === 0)
            return
        root.current = Math.max(0, Math.min(root.results.length - 1, root.current + step))
        list.positionViewAtIndex(root.current, ListView.Contain)
    }


    P5Support.DataSource {
        id: backend
        engine: "executable"
        onNewData: (source, data) => {
            // an executable source that stays connected never runs again: clearing the
            // field asked for "query ''" a second time and got nothing back (QA 2026-12-06)
            disconnectSource(source)
            const lines = (data["stdout"] || "").split("\n")
            const found = []
            for (let i = 0; i < lines.length; i++) {
                const f = lines[i].split("|")
                if (f.length < 6 || f[1] === "") continue
                found.push({ id: f[1], name: f[2], icon: f[3], kind: f[4], comment: f[5] })
            }
            root.results = found
            root.current = found.length > 0 ? 0 : -1
        }
    }

    P5Support.DataSource {
        id: runner
        engine: "executable"
        onNewData: (source, data) => disconnectSource(source)  // one-shot: a source left connected never runs the same command again
    }

    Timer {
        id: debounce
        interval: 150
        repeat: false
        onTriggered: root.request(root.query)
    }


    Component.onCompleted: root.request("")

    // ------------------------------------------------------------------ the field
    Rectangle {
        Layout.fillWidth: true
        Layout.preferredHeight: pal.gw(40)
        // a fractional x/width made the 1 px border land between pixels and vanish on the left; keep a
        // pixel of room around it and draw it without anti-aliasing
        Layout.leftMargin: 1
        Layout.rightMargin: 1
        Layout.topMargin: 1
        Layout.bottomMargin: 1
        antialiasing: false
        radius: pal.r(10)
        color: pal.sunken
        border.width: pal.borderWidth
        border.color: field.activeFocus ? pal.accent : pal.line

        Behavior on border.color { ColorAnimation { duration: 120 } }

        RowLayout {
            anchors.fill: parent
            anchors.leftMargin: 10
            anchors.rightMargin: 6
            spacing: 8

            Kirigami.Icon {
                implicitWidth: pal.gw(16)
                implicitHeight: pal.gw(16)
                source: "edit-find"
            }

            Controls.TextField {
                id: field
                Layout.fillWidth: true
                placeholderText: "Search applications and actions"
                text: root.query
                color: pal.text
                placeholderTextColor: pal.dim
                background: null
                leftPadding: 0
                rightPadding: 0
                selectByMouse: true
                onTextChanged: {
                    root.query = text
                    // in-process: no debounce needed; the shell fallback keeps it
                    if (root.appsRev >= 0) root.filterLocal(text); else debounce.restart()
                }
                onAccepted: root.launch(root.current)
                Keys.onDownPressed: root.move(1)
                Keys.onUpPressed: root.move(-1)
                Keys.onEscapePressed: {
                    field.text = ""
                    root.query = ""
                    debounce.stop()
                    root.request("")
                }
            }

            Controls.ToolButton {
                visible: root.query !== ""
                implicitWidth: pal.gw(24)
                implicitHeight: pal.gw(24)
                text: "\u2715"
                font.pixelSize: pal.fw(10)
                Tip { shown: parent.hovered; text: "Clear" }
                onClicked: {
                    field.text = ""
                    if (field.Window.window) field.Window.window.requestActivate()
                    field.forceActiveFocus()
                }
            }
        }
    }

    // ----------------------------------------------------------------- results
    Controls.ScrollView {
        rightPadding: 10   // a gutter for the bar: it never sits on the content
        Controls.ScrollBar.vertical: SlimScrollBar {}
        Layout.fillWidth: true
        Layout.fillHeight: true
        clip: true
        visible: root.results.length > 0

        ListView {
            id: list
            model: root.results
            currentIndex: root.current
            boundsBehavior: Flickable.StopAtBounds
            spacing: 1

            delegate: Rectangle {
                id: row
                required property var modelData
                required property int index
                width: ListView.view.width
                height: pal.gw(38)
                radius: pal.r(8)
                color: index === root.current ? pal.accentSoft : (hover.containsMouse ? pal.surfaceHi : "transparent")

                RowLayout {
                    anchors.fill: parent
                    anchors.leftMargin: 8
                    anchors.rightMargin: 10
                    spacing: 10

                    Kirigami.Icon {
                        implicitWidth: pal.gw(22)
                        implicitHeight: pal.gw(22)
                        source: row.modelData.icon || "application-x-executable"
                    }

                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: 0
                        Controls.Label {
                            Layout.fillWidth: true
                            text: row.modelData.name
                            color: pal.text
                            font.pixelSize: pal.fw(12)
                            font.weight: Font.DemiBold
                            elide: Text.ElideRight
                        }
                        Controls.Label {
                            Layout.fillWidth: true
                            text: row.modelData.comment
                            color: pal.dim
                            font.pixelSize: pal.fw(9)
                            elide: Text.ElideRight
                        }
                    }

                    Controls.Label {
                        text: row.modelData.kind
                        color: pal.faint
                        font.pixelSize: pal.fw(8)
                        font.letterSpacing: 0.5
                    }
                }

                MouseArea {
                    id: hover
                    anchors.fill: parent
                    hoverEnabled: true
                    acceptedButtons: Qt.LeftButton
                    onClicked: {
                        root.current = row.index
                        root.launch(row.index)
                    }
                }
            }
        }
    }

    // ------------------------------------------------------------ empty states
    ColumnLayout {
        Layout.fillWidth: true
        Layout.fillHeight: true
        visible: root.results.length === 0
        spacing: 4
        // centred across the whole widget (the labels sat in a narrow strip at the left)
        Layout.alignment: Qt.AlignHCenter

        Item { Layout.fillHeight: true }

        Controls.Label {
            Layout.fillWidth: true
            horizontalAlignment: Text.AlignHCenter
            text: root.query === "" ? "Nothing to launch" : "Nothing matches \u201c" + root.query + "\u201d"
            color: pal.dim
            font.pixelSize: pal.fw(11)
        }
        Controls.Label {
            Layout.fillWidth: true
            horizontalAlignment: Text.AlignHCenter
            text: "Application names, descriptions and commands are searched."
            color: pal.faint
            font.pixelSize: pal.fw(9)
        }

        Item { Layout.fillHeight: true }
    }

}
