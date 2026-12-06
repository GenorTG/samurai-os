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
            if (f.length < 5)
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
    onToolChanged: root.refresh()

    RowLayout {
        Layout.fillWidth: true
        spacing: 10

        Rectangle {
            implicitWidth: 40
            implicitHeight: 40
            radius: 20
            color: pal.accentSoft

            Kirigami.Icon {
                anchors.centerIn: parent
                implicitWidth: 20
                implicitHeight: 20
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
                font.pixelSize: 14
                font.weight: Font.DemiBold
                elide: Text.ElideRight
            }
            Controls.Label {
                Layout.fillWidth: true
                text: root.hint
                color: pal.dim
                font.pixelSize: 9
                elide: Text.ElideRight
            }
        }

        Rectangle {
            implicitHeight: 20
            implicitWidth: stateLabel.implicitWidth + 14
            radius: 10
            color: pal.alpha(root.stateColor, 0.16)
            border.width: 1
            border.color: pal.alpha(root.stateColor, 0.45)

            Controls.Label {
                id: stateLabel
                anchors.centerIn: parent
                text: root.toolState === "" ? "checking" : root.toolState
                color: root.stateColor
                font.pixelSize: 8
                font.weight: Font.DemiBold
            }
        }
    }

    Rectangle {
        Layout.fillWidth: true
        implicitHeight: 26
        radius: 7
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
                font.pixelSize: 9
            }
            Item { Layout.fillWidth: true }
            Controls.Label {
                text: root.version !== "" ? root.version : ""
                color: pal.dim
                font.family: "monospace"
                font.pixelSize: 8
                elide: Text.ElideRight
                Layout.maximumWidth: 150
            }
        }
    }

    Item { Layout.fillHeight: true }

    RowLayout {
        Layout.fillWidth: true
        spacing: 6

        Controls.Button {
            Layout.fillWidth: true
            implicitHeight: 28
            text: "Open"
            icon.name: "utilities-terminal"
            enabled: root.present
            onClicked: root.runRequested(root.binary, root.pretty)
        }
        Controls.Button {
            implicitHeight: 28
            text: "Sandbox"
            icon.name: "security-high"
            enabled: root.present
            onClicked: root.runRequested(JSON.stringify(root.sandboxSh) + " open agent " + root.binary,
                                         root.pretty + " (sandbox)")
        }
        Controls.Button {
            implicitHeight: 28
            text: "Refresh"
            onClicked: root.refresh()
        }
    }

    Controls.Label {
        Layout.fillWidth: true
        visible: !root.present
        text: "Install or remove it from the Samurai Toolbox."
        color: pal.dim
        font.pixelSize: 9
        wrapMode: Text.WordWrap
    }
}
