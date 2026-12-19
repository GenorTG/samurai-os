/*
SPDX-FileCopyrightText: 2026 Samurai OS contributors
SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

Logs, by category.

The categories come from the machine (code/logs.sh): the system journal, your session,
failed services, the boot, the desktop, security, packages, and — only when they are
installed — Docker, Python and the AI tools. A category that would read nothing is not
offered, so the row always matches what this system actually runs.
*/
import QtQuick
import QtQuick.Controls
import QtQuick.Controls as Controls
import QtQuick.Layouts
import org.kde.kirigami as Kirigami
import org.kde.plasma.plasma5support as P5Support

ColumnLayout {
    id: root
    spacing: 6

    DesktopPalette { id: pal }

    property string category: "system"
    property int windowMinutes: 10
    property var sources: []
    property string text: ""

    readonly property string logsSh: Qt.resolvedUrl("../code/logs.sh").toString().replace(/^file:\/\//, "")
    readonly property string currentName: {
        for (let i = 0; i < root.sources.length; i++)
            if (root.sources[i].id === root.category)
                return root.sources[i].name
        return root.category
    }

    function readCategory() {
        reader.connectSource("sh " + JSON.stringify(root.logsSh) + " read "
                             + root.category + " " + root.windowMinutes)
    }

    P5Support.DataSource {
        id: list
        engine: "executable"
        onNewData: (source, data) => {
            disconnectSource(source)  // one-shot: a source left connected never runs the same command again
            const lines = (data["stdout"] || "").split("\n")
            const found = []
            for (let i = 0; i < lines.length; i++) {
                const f = lines[i].split("|")
                if (f.length < 3 || f[0] === "") continue
                found.push({ id: f[0], name: f[1], hint: f[2] })
            }
            root.sources = found
            let known = false
            for (let i = 0; i < found.length; i++)
                if (found[i].id === root.category)
                    known = true
            if (!known && found.length > 0)
                root.category = found[0].id
            root.readCategory()
        }
    }

    P5Support.DataSource {
        id: reader
        engine: "executable"
        onNewData: (source, data) => {
            disconnectSource(source)  // one-shot: a source left connected never runs the same command again
            // journalctl's own "-- No entries --" is an empty result, not a line to show
            const body = (data["stdout"] || "").split("\n").filter(l => l.trim() !== "-- No entries --")
                                                 .join("\n").replace(/\s+$/g, "")
            // newest lines are at the bottom: follow them unless the reader scrolled up
            const bar = logScroll.Controls.ScrollBar.vertical
            const follow = root.text === "" || bar.position + bar.size >= 0.98
            root.text = body
            if (follow)
                Qt.callLater(() => { bar.position = Math.max(0, 1 - bar.size) })
        }
    }

    Timer {
        interval: root.category === "boot" ? 60000 : 10000   // boot reads the whole kernel log (~1 s)
        running: root.visible
        repeat: true
        onTriggered: root.readCategory()
    }

    Component.onCompleted: list.connectSource("sh " + JSON.stringify(root.logsSh) + " sources")

    // --------------------------------------------------------------- categories
    ListView {
        Layout.fillWidth: true
        Layout.preferredHeight: pal.gw(24)
        orientation: ListView.Horizontal
        clip: true
        spacing: 4
        model: root.sources
        boundsBehavior: Flickable.StopAtBounds

        delegate: Rectangle {
            id: chip
            required property var modelData
            height: pal.gw(24)
            width: chipLabel.implicitWidth + pal.gw(18)
            radius: pal.r(12)
            color: root.category === chip.modelData.id
                   ? pal.accent
                   : (chipMouse.containsMouse ? pal.surfaceHi : "transparent")
            border.width: 1
            border.color: root.category === chip.modelData.id ? pal.accent : pal.line

            Controls.Label {
                id: chipLabel
                anchors.centerIn: parent
                text: chip.modelData.name
                color: root.category === chip.modelData.id ? pal.textOnAccent : pal.dim
                font.pixelSize: pal.fw(9)
                font.weight: Font.DemiBold
            }

            MouseArea {
                id: chipMouse
                anchors.fill: parent
                hoverEnabled: true
                onClicked: {
                    root.category = chip.modelData.id
                    root.text = ""
                    root.readCategory()
                }
            }

            Tip { shown: chipMouse.containsMouse; text: chip.modelData.hint }
        }
    }

    // -------------------------------------------------------------------- body
    Controls.ScrollView {
        rightPadding: 10   // a gutter for the bar: it never sits on the content
        Controls.ScrollBar.vertical: SlimScrollBar {}
        id: logScroll
        Layout.fillWidth: true
        Layout.fillHeight: true
        clip: true

        // one empty state for every category, centred in the body (some showed journalctl's
        // "-- No entries --", others a blank box with a footer line)
        Controls.Label {
            parent: logScroll
            anchors.centerIn: parent
            z: 2
            visible: root.text === ""
            text: root.sources.length === 0 ? "Reading the journal…" : "Nothing in " + root.currentName.toLowerCase()
            color: pal.dim
            font.pixelSize: pal.fw(11)
        }

        Controls.TextArea {
            text: root.text
            readOnly: true
            wrapMode: Controls.TextArea.Wrap
            color: pal.text
            selectionColor: pal.accent
            selectedTextColor: pal.textOnAccent
            font.family: "monospace"
            font.pixelSize: pal.fw(10)
            leftPadding: 8
            topPadding: 6
            background: Rectangle { color: pal.sunken; radius: pal.r(6) }
        }
    }


}
