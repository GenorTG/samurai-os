/*
SPDX-FileCopyrightText: 2026 Samurai OS contributors
SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

Messengers, as a widget.

The list is what samurai-desktopd found installed (WhatsApp through Whatsie, Signal,
Telegram, Discord, Vesktop, Element, Messenger, Slack, Thunderbird); a newly installed
one appears within a minute. Unread counts are what each app publishes on its tray item;
an app that only paints the number into its icon shows a dot when it asks for attention
and "—" otherwise, never an invented 0. Clicking a row raises the app (they are
single-instance) or starts it. Do Not Disturb is Plasma's own notification inhibition.
*/
import QtQuick
import QtQuick.Controls as Controls
import QtQuick.Layouts
import org.kde.kirigami as Kirigami
import org.kde.plasma.plasma5support as P5Support

ColumnLayout {
    id: root
    spacing: 8

    DesktopPalette { id: pal }
    DesktopState { id: daemon; interval: 1500; awake: root.visible }

    readonly property var apps: daemon.messaging ? daemon.messaging.apps : []
    // the notification server's own state, not the daemon's sample (which lagged a click by seconds)
    LiveSwitch { id: dndState; what: "dnd" }
    readonly property bool dnd: dndState.value === "true"
    property string note: ""
    property string busy: ""
    // full size: the apps become tabs and the chosen one's window is held over this widget
    property bool embed: false
    property string current: ""
    signal chosen(string id)
    signal enlargeRequested()
    readonly property string embedSh: Qt.resolvedUrl("../code/embed.sh").toString().replace(/^file:\/\//, "")
    property int tries: 0
    property bool gaveUp: false     // done trying: the label must not say "Opening" for ever

    function place() {
        if (!root.embed || !root.visible || root.current === "" || host.width < 200) return
        const p = host.mapToGlobal(0, 0)
        ctl.connectSource("sh " + JSON.stringify(root.embedSh) + " show " + root.current + " " + Math.round(p.x) + " "
                          + Math.round(p.y) + " " + Math.round(host.width) + " " + Math.round(host.height) + " #" + Date.now())
    }
    // the window appears some seconds after a cold start, and the zoom animation moves the host
    Timer {
        id: placeTimer
        interval: 700
        repeat: true
        onTriggered: { root.place(); if (++root.tries >= 2) { placeTimer.stop(); root.gaveUp = true } }
    }
    function dock() {
        if (!root.embed || root.current === "") return
        const app = root.apps.find(a => a.id === root.current)
        // also for a running app: one that sits in the tray has no window until asked
        if (app) root.run("activate " + root.current)
        root.tries = 0
        root.gaveUp = false
        placeTimer.restart()
    }
    onEmbedChanged: root.dock()
    onCurrentChanged: root.dock()
    Component.onCompleted: root.dock()

    readonly property int totalUnread: {
        let n = 0
        for (let i = 0; i < root.apps.length; i++)
            n += root.apps[i].unread || 0
        return n
    }

    P5Support.DataSource {
        id: ctl
        engine: "executable"
        onNewData: (source, data) => {
            disconnectSource(source)
            const err = (data["stderr"] || "").trim()
            root.note = err === "" ? "" : err.split("\n")[0]
            root.busy = ""
        }
    }

    function run(args) {
        // ~/.local/bin last: a development build there never shadows the packaged one
        ctl.connectSource("sh -c " + JSON.stringify("PATH=\"$PATH:$HOME/.local/bin\" exec samurai-desktopd ctl " + args))
    }
    function open(app) {
        root.chosen(app.id)
        if (!root.embed) { root.enlargeRequested(); return }
        if (app.id === root.current) { root.dock(); return }
        return
    }
    function activate(app) {
        root.busy = app.id
        root.note = ""
        root.run("activate " + app.id)
        clearBusy.restart()
    }
    Timer { id: clearBusy; interval: 2500; onTriggered: root.busy = "" }

    // ---------------------------------------------------------------- header row
    RowLayout {
        Layout.fillWidth: true
        spacing: 8
        Controls.Label {
            Layout.fillWidth: true
            text: !daemon.live ? (daemon.settled ? "samurai-desktopd is not running" : "")
                 : root.apps.length === 0 ? ""
                 : root.totalUnread > 0 ? root.totalUnread + " unread" : "Nothing unread"
            color: root.totalUnread > 0 ? pal.text : pal.dim
            font.pixelSize: pal.fw(11)
            font.bold: root.totalUnread > 0
            elide: Text.ElideRight
        }
        Rectangle {        // Do Not Disturb
            id: dndBox
            implicitHeight: pal.gw(26)
            implicitWidth: dndRow.implicitWidth + pal.gw(20)
            radius: pal.r(8)
            color: root.dnd ? pal.alpha(pal.accent, 0.18) : (dndMouse.containsMouse ? pal.surfaceHi : "transparent")
            border.width: 1
            border.color: root.dnd ? pal.accent : pal.line
            opacity: daemon.live ? 1 : 0.45
            RowLayout {
                id: dndRow
                anchors.centerIn: parent
                spacing: 8
                Kirigami.Icon {
                    source: root.dnd ? "notifications-disabled" : "notifications"
                    implicitWidth: pal.gw(14); implicitHeight: pal.gw(14)
                    color: pal.text
                }
                Controls.Label { text: "Do not disturb"; color: pal.text; font.pixelSize: pal.fw(10) }
                Rectangle {
                    implicitWidth: pal.gw(28); implicitHeight: pal.gw(15); radius: height / 2.5
                    color: root.dnd ? pal.accent : pal.alpha(pal.text, 0.18)
                    Rectangle {
                        width: pal.gw(11); height: pal.gw(11); radius: height / 2; y: 2
                        x: root.dnd ? parent.width - width - 2 : 2
                        color: root.dnd ? pal.textOnAccent : pal.text
                        Behavior on x { NumberAnimation { duration: 120 } }
                    }
                }
            }
            MouseArea {
                id: dndMouse
                anchors.fill: parent
                hoverEnabled: true
                enabled: daemon.live
                onClicked: {
                    const on = !root.dnd
                    dndState.expect(on ? "true" : "false")
                    root.run("dnd " + (on ? "on" : "off"))
                }
            }
        }
    }

    // ---------------------------------------------------------------- tabs and the docked window
    Flow {
        visible: root.embed
        Layout.fillWidth: true
        spacing: 6
        Repeater {
            model: root.apps
            delegate: HeaderButton {
                required property var modelData
                text: modelData.name + (modelData.unread > 0 ? "  (" + modelData.unread + ")" : modelData.attention ? "  \u2022" : "")
                pixelSize: pal.fw(11)
                textColor: root.current === modelData.id ? pal.accent : pal.text
                onClicked: root.open(modelData)
            }
        }
    }
    Item {
        id: host
        visible: root.embed
        onWidthChanged: if (root.embed && root.current !== "") { root.tries = 1; placeTimer.restart() }
        onHeightChanged: if (root.embed && root.current !== "") { root.tries = 1; placeTimer.restart() }
        Layout.fillWidth: true
        Layout.fillHeight: true
        Controls.Label {
            anchors.centerIn: parent
            text: root.current === "" ? "Pick an app above to use it here" : !root.gaveUp ? "Opening \u2026" : "Its window is not here? Click the tab again."
            color: pal.dim
            font.pixelSize: pal.fw(11)
        }
    }

    // ---------------------------------------------------------------- the apps
    Controls.ScrollView {
        visible: !root.embed
        rightPadding: 10   // a gutter for the bar: it never sits on the content
        Controls.ScrollBar.vertical: SlimScrollBar {}
        Layout.fillWidth: true
        Layout.fillHeight: true
        clip: true
        contentWidth: availableWidth

        ColumnLayout {
            width: parent.width
            spacing: 6

            Repeater {
                model: root.apps
                delegate: Rectangle {
                    id: row
                    required property var modelData
                    Layout.fillWidth: true
                    implicitHeight: pal.gw(44)
                    radius: pal.r(8)
                    color: rowMouse.pressed ? pal.alpha(pal.accent, 0.25)
                         : rowMouse.containsMouse ? pal.surfaceHi : pal.surface
                    border.width: 1
                    border.color: rowMouse.containsMouse ? pal.accent : pal.line

                    RowLayout {
                        anchors.fill: parent
                        anchors.leftMargin: 10
                        anchors.rightMargin: 10
                        spacing: 10
                        Item {
                            implicitWidth: pal.gw(26); implicitHeight: pal.gw(26)
                            Kirigami.Icon {
                                anchors.fill: parent
                                source: row.modelData.icon || "internet-chat"
                                opacity: row.modelData.running ? 1 : 0.55
                            }
                            Rectangle {      // running mark
                                visible: row.modelData.running
                                width: pal.gw(8); height: pal.gw(8); radius: height / 2
                                anchors.right: parent.right; anchors.bottom: parent.bottom
                                color: pal.positive
                                border.width: 1; border.color: pal.surface
                            }
                        }
                        ColumnLayout {
                            Layout.fillWidth: true
                            spacing: 0
                            Controls.Label {
                                Layout.fillWidth: true
                                text: row.modelData.name
                                color: pal.text; font.pixelSize: pal.fw(12); font.bold: true
                                elide: Text.ElideRight
                            }
                            Controls.Label {
                                Layout.fillWidth: true
                                text: root.busy === row.modelData.id ? (row.modelData.running ? "Bringing it up…" : "Starting…")
                                     : row.modelData.running ? "Running · click to open" : "Not running · click to start"
                                color: pal.dim; font.pixelSize: pal.fw(9)
                                elide: Text.ElideRight
                            }
                        }
                        Rectangle {      // unread badge
                            readonly property bool counted: row.modelData.unread !== null && row.modelData.unread !== undefined
                            readonly property bool hot: (counted && row.modelData.unread > 0) || row.modelData.attention
                            visible: row.modelData.running
                            implicitHeight: pal.gw(20)
                            implicitWidth: Math.max(pal.gw(20), badge.implicitWidth + pal.gw(12))
                            radius: pal.r(10)
                            color: hot ? pal.accent : "transparent"
                            border.width: hot ? 0 : 1
                            border.color: pal.line
                            Controls.Label {
                                id: badge
                                anchors.centerIn: parent
                                text: parent.parent.counted ? (row.modelData.unread > 99 ? "99+" : String(row.modelData.unread))
                                     : row.modelData.attention ? "•" : "—"
                                color: parent.hot ? pal.textOnAccent : pal.dim
                                font.pixelSize: pal.fw(10); font.bold: parent.hot
                            }
                            Tip { shown: badgeMouse.containsMouse; text: parent.parent.counted ? "Unread, as the app reports it" : "This app does not publish a count" }
                            MouseArea { id: badgeMouse; anchors.fill: parent; hoverEnabled: true; acceptedButtons: Qt.NoButton }
                        }
                    }
                    MouseArea {
                        id: rowMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: root.open(row.modelData)
                    }
                }
            }

            ColumnLayout {      // nothing installed
                visible: daemon.live && root.apps.length === 0
                Layout.fillWidth: true
                Layout.topMargin: 12
                spacing: 4
                Controls.Label {
                    Layout.alignment: Qt.AlignHCenter
                    text: "No messenger installed"
                    color: pal.text; font.pixelSize: pal.fw(12); font.bold: true
                }
                Controls.Label {
                    Layout.fillWidth: true
                    horizontalAlignment: Text.AlignHCenter
                    wrapMode: Text.WordWrap
                    text: "Install WhatsApp (Whatsie), Signal, Telegram, Discord or Element from the toolbox; it shows up here by itself."
                    color: pal.dim; font.pixelSize: pal.fw(9)
                }
            }
        }
    }

    Controls.Label {
        visible: root.note !== ""
        Layout.fillWidth: true
        text: root.note
        color: pal.negative
        font.pixelSize: pal.fw(9)
        elide: Text.ElideRight
    }
}
