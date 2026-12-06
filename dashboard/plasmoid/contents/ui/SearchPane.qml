/*
SPDX-FileCopyrightText: 2026 Samurai OS contributors
SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

Search: one field over results that launch as you pick them.

The backend (code/search.sh) reads installed desktop entries and a few desktop actions,
so this is not a hardcoded list of nouns: install an application and it is here. Arrows
move, Return launches, Escape clears; the mouse does the same thing.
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

    property string query: ""
    property var results: []
    property int current: 0

    readonly property string searchSh: Qt.resolvedUrl("../code/search.sh").toString().replace(/^file:\/\//, "")

    function request(text) {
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
        root.lastLaunched = entry.name
        toast.restart()
    }

    function move(step) {
        if (root.results.length === 0)
            return
        root.current = Math.max(0, Math.min(root.results.length - 1, root.current + step))
        list.positionViewAtIndex(root.current, ListView.Contain)
    }

    property string lastLaunched: ""

    P5Support.DataSource {
        id: backend
        engine: "executable"
        onNewData: (source, data) => {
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
        onNewData: (source, data) => { }
    }

    Timer {
        id: debounce
        interval: 150
        repeat: false
        onTriggered: root.request(root.query)
    }

    Timer {
        id: toast
        interval: 1800
        repeat: false
    }

    Component.onCompleted: root.request("")

    // ------------------------------------------------------------------ the field
    Rectangle {
        Layout.fillWidth: true
        Layout.preferredHeight: 40
        radius: 10
        color: pal.sunken
        border.width: 1
        border.color: field.activeFocus ? pal.accent : pal.line

        Behavior on border.color { ColorAnimation { duration: 120 } }

        RowLayout {
            anchors.fill: parent
            anchors.leftMargin: 10
            anchors.rightMargin: 6
            spacing: 8

            Kirigami.Icon {
                implicitWidth: 16
                implicitHeight: 16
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
                    debounce.restart()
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
                implicitWidth: 24
                implicitHeight: 24
                text: "\u2715"
                font.pixelSize: 10
                ToolTip.visible: hovered
                ToolTip.text: "Clear"
                onClicked: {
                    field.text = ""
                    field.forceActiveFocus()
                }
            }
        }
    }

    // ----------------------------------------------------------------- results
    Controls.ScrollView {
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
                height: 38
                radius: 8
                color: index === root.current ? pal.accentSoft : (hover.containsMouse ? pal.surfaceHi : "transparent")

                RowLayout {
                    anchors.fill: parent
                    anchors.leftMargin: 8
                    anchors.rightMargin: 10
                    spacing: 10

                    Kirigami.Icon {
                        implicitWidth: 22
                        implicitHeight: 22
                        source: row.modelData.icon || "application-x-executable"
                    }

                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: 0
                        Controls.Label {
                            Layout.fillWidth: true
                            text: row.modelData.name
                            color: pal.text
                            font.pixelSize: 12
                            font.weight: Font.DemiBold
                            elide: Text.ElideRight
                        }
                        Controls.Label {
                            Layout.fillWidth: true
                            text: row.modelData.comment
                            color: pal.dim
                            font.pixelSize: 9
                            elide: Text.ElideRight
                        }
                    }

                    Controls.Label {
                        text: row.modelData.kind
                        color: pal.faint
                        font.pixelSize: 8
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

        Item { Layout.fillHeight: true }

        Controls.Label {
            Layout.alignment: Qt.AlignHCenter
            text: root.query === "" ? "Nothing to launch" : "Nothing matches \u201c" + root.query + "\u201d"
            color: pal.dim
            font.pixelSize: 11
        }
        Controls.Label {
            Layout.alignment: Qt.AlignHCenter
            text: "Application names, descriptions and commands are searched."
            color: pal.faint
            font.pixelSize: 9
        }

        Item { Layout.fillHeight: true }
    }

    Controls.Label {
        Layout.fillWidth: true
        visible: toast.running && root.lastLaunched !== ""
        text: "Launched " + root.lastLaunched
        color: pal.positive
        font.pixelSize: 9
        horizontalAlignment: Text.AlignRight
    }
}
