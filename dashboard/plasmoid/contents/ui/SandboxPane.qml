/*
SPDX-FileCopyrightText: 2026 Samurai OS contributors
SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

Console profiles for agentic tools, as a widget.

Each profile is a real bubblewrap jail (code/sandbox.sh): its own empty home, only the
project directory mounted, no session bus, and for the offline profile no network. The
"check" button runs the isolation proof on this machine instead of asking you to trust
the description.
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

    property var profiles: []
    property string checkText: ""
    property bool checking: false

    signal runRequested(string command, string label)

    readonly property string sandboxSh: Qt.resolvedUrl("../code/sandbox.sh").toString().replace(/^file:\/\//, "")

    P5Support.DataSource {
        id: list
        engine: "executable"
        onNewData: (source, data) => {
            disconnectSource(source)  // one-shot: a source left connected never runs the same command again
            const lines = (data["stdout"] || "").split("\n")
            const found = []
            for (let i = 0; i < lines.length; i++) {
                const f = lines[i].split("|")
                if (f.length < 5 || f[0] === "") continue
                found.push({ id: f[0], label: f[1], network: f[2] === "yes", writable: f[3] === "rw", hint: f[4] })
            }
            root.profiles = found
        }
    }

    P5Support.DataSource {
        id: checker
        engine: "executable"
        onNewData: (source, data) => {
            disconnectSource(source)  // one-shot: a source left connected never runs the same command again
            root.checking = false
            const text = (data["stdout"] || "").trim()
            root.checkText = text !== "" ? text : ((data["stderr"] || "").trim() || "the check produced no output")
        }
    }

    Component.onCompleted: list.connectSource("sh " + JSON.stringify(root.sandboxSh) + " list")

    function open(profile) {
        root.runRequested(JSON.stringify(root.sandboxSh) + " open " + profile + " fish",
                          profile === "offline" ? "Agent (offline)" : "Agent sandbox")
    }

    function check() {
        root.checking = true
        root.checkText = ""
        checker.connectSource("sh " + JSON.stringify(root.sandboxSh) + " check")
    }

    Controls.Label {
        Layout.fillWidth: true
        text: "A bubblewrap jail with its own empty home: your real files, SSH keys and session bus are not mounted."
        color: pal.dim
        font.pixelSize: pal.fw(9)
        wrapMode: Text.WordWrap
    }

    Controls.ScrollView {
        rightPadding: 10   // a gutter for the bar: it never sits on the content
        Controls.ScrollBar.vertical: SlimScrollBar {}
        Layout.fillWidth: true
        Layout.fillHeight: true
        clip: true

        ColumnLayout {
            width: root.width - 12
            spacing: 4

            Repeater {
                model: root.profiles
                delegate: Rectangle {
                    id: card
                    required property var modelData
                    Layout.fillWidth: true
                    implicitHeight: pal.gw(50)
                    radius: pal.r(8)
                    color: cardMouse.containsMouse ? pal.surfaceHi : pal.surface
                    border.width: 1
                    border.color: cardMouse.containsMouse ? pal.lineHot : pal.line

                    RowLayout {
                        anchors.fill: parent
                        anchors.leftMargin: 10
                        anchors.rightMargin: 6
                        spacing: 8

                        ColumnLayout {
                            Layout.fillWidth: true
                            spacing: 1
                            RowLayout {
                                spacing: 6
                                Controls.Label {
                                    text: card.modelData.label
                                    color: pal.text
                                    font.pixelSize: pal.fw(11)
                                    font.weight: Font.DemiBold
                                }
                                Controls.Label {
                                    text: card.modelData.network ? "network" : "no network"
                                    color: card.modelData.network ? pal.positive : pal.neutral
                                    font.pixelSize: pal.fw(8)
                                }
                                Controls.Label {
                                    text: card.modelData.writable ? "writable" : "read-only"
                                    color: pal.faint
                                    font.pixelSize: pal.fw(8)
                                }
                            }
                            Controls.Label {
                                Layout.fillWidth: true
                                text: card.modelData.hint
                                color: pal.dim
                                font.pixelSize: pal.fw(9)
                                elide: Text.ElideRight
                            }
                        }

                        Controls.Button {
                            implicitHeight: pal.gw(26)
                            font.pixelSize: pal.fw(9)
                            text: "Open"
                            icon.name: "utilities-terminal"
                            onClicked: root.open(card.modelData.id)
                        }
                    }

                    MouseArea {
                        id: cardMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        acceptedButtons: Qt.NoButton
                    }
                }
            }

        }
    }

    // pinned, so the check is one click even when the profile list scrolls
    RowLayout {
        Layout.fillWidth: true
        spacing: 6
        Controls.Button {
            implicitHeight: pal.gw(26)
            font.pixelSize: pal.fw(9)
            text: root.checking ? "Checking…" : "Run isolation check"
            enabled: !root.checking
            onClicked: root.check()
        }
        Item { Layout.fillWidth: true }
    }

    Controls.Label {
        Layout.fillWidth: true
        visible: root.checkText !== ""
        text: root.checkText
        color: root.checkText.indexOf("FAIL") >= 0 ? pal.negative : pal.positive
        font.family: "monospace"
        font.pixelSize: pal.fw(8)
        wrapMode: Text.WordWrap
    }
}
