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
import QtWayland.Compositor
import "../code/tag.js" as Tag

ColumnLayout {
    id: root
    spacing: 8

    DesktopPalette { id: pal }
    DesktopState { id: daemon; interval: 1500; awake: root.visible }

    // apps switched off here are not listed, counted or started (Telegram is off unless turned on)
    property var off: ["telegram"]
    property bool choosing: false
    signal offEdited(var ids)
    readonly property var installed: daemon.messaging ? daemon.messaging.apps : []
    readonly property var apps: root.installed.filter(a => root.off.indexOf(a.id) < 0)
    function toggle(id) {
        const next = root.off.indexOf(id) < 0 ? root.off.concat([id]) : root.off.filter(x => x !== id)
        if (next.indexOf(id) >= 0) ctl.connectSource("sh " + JSON.stringify(root.embedRun) + " stop " + id + " #" + Tag.next())
        else if (root.compositor) ctl.connectSource("sh " + JSON.stringify(root.embedRun) + " autostart " + id + " #" + Tag.next())
        root.offEdited(next)
    }
    // the notification server's own state, not the daemon's sample (which lagged a click by seconds)
    LiveSwitch { id: dndState; what: "dnd" }
    readonly property bool dnd: dndState.value === "true"
    property string note: ""
    property string busy: ""
    // full size: the apps become tabs and the chosen one runs inside this widget
    property bool embed: false
    property string current: ""
    property var compositor: null   // ui/AppCompositor.qml, owned by the desktop
    signal chosen(string id)
    signal enlargeRequested()
    signal compositorWanted()
    readonly property string embedRun: Qt.resolvedUrl("../code/embed-run.sh").toString().replace(/^file:\/\//, "")
    property real dpr: 0            // the screen's real scale, asked once
    property bool outside: false    // the app runs as an ordinary window: offer to move it in
    // explicit launch state: the app id whose launch command is out (empty: none). A second
    // "start" for the same app while it is out is dropped; replies are matched by app id.
    property string launching: ""
    readonly property bool starting: root.launching !== "" && root.launching === root.current

    // Wayland app ids carry vendor prefixes (org.telegram.desktop, com.ktechpit.whatsie)
    function shows(toplevel, id) { return !!toplevel && id !== "" && String(toplevel.appId).toLowerCase().indexOf(id) >= 0 }
    readonly property int shown: {
        let n = 0
        const list = root.compositor ? root.compositor.surfaces : null
        for (let i = 0; list && i < list.count; i++)
            if (root.shows(list.get(i).toplevel, root.current)) n++
        return n
    }

    function launch(action) {
        if (!root.embed || root.current === "" || root.off.indexOf(root.current) >= 0 || !root.compositor || root.dpr === 0) return
        if (action === "start" && root.shown > 0) return
        if (action === "start" && root.launching === root.current) return
        root.outside = false
        root.launching = root.current
        root.note = ""
        ctl.connectSource("sh " + JSON.stringify(root.embedRun) + " " + action + " " + root.current + " #" + Tag.next())
        startWait.restart()
    }
    Timer { id: startWait; interval: 12000; onTriggered: root.launching = "" }
    function open_embedded() {
        if (!root.embed) return
        root.compositorWanted()
        if (root.compositor && root.dpr > 0) root.compositor.appScale = Math.ceil(root.dpr)
        if (root.dpr === 0) ctl.connectSource("sh " + JSON.stringify(root.embedRun) + " scale")
        else root.launch("start")
    }
    onEmbedChanged: root.open_embedded()
    onCurrentChanged: root.open_embedded()
    onCompositorChanged: root.open_embedded()
    Component.onCompleted: root.open_embedded()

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
            const code = data["exit code"]
            if (source.endsWith(" scale")) {
                root.dpr = Number((data["stdout"] || "").trim()) || 1
                root.open_embedded()
                return
            }
            // "sh <script> <action> <app> #<tag>": the reply belongs to that app, not to the current tab
            const words = source.replace(/ #[0-9]+$/, "").split(" ")
            const app = words[words.length - 1]
            const mine = app === root.current
            if (app === root.launching) { root.launching = ""; startWait.stop() }
            if (!mine) return
            if (code === 3) { root.outside = true; return }
            const err = (data["stderr"] || "").trim()
            root.note = err === "" ? "" : err.split("\n")[0]
            if (code !== 0) console.warn("messaging:", source, "exit", code, root.note)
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
        if (app.id === root.current) root.launch("start")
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
        HeaderButton {
            text: root.choosing ? "Done" : "Apps"
            pixelSize: pal.fw(10)
            textColor: root.choosing ? pal.accent : pal.text
            onClicked: root.choosing = !root.choosing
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

    Flow {          // which messengers this widget uses
        visible: root.choosing
        Layout.fillWidth: true
        spacing: 8
        Repeater {
            model: root.installed
            delegate: HeaderButton {
                required property var modelData
                readonly property bool on: root.off.indexOf(modelData.id) < 0
                text: (on ? "\u2713 " : "\u2715 ") + modelData.name
                pixelSize: pal.fw(11)
                textColor: on ? pal.accent : pal.dim
                onClicked: root.toggle(modelData.id)
            }
        }
    }

    // ---------------------------------------------------------------- tabs and the app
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
        // an app stuck on its own error screen never recovers by itself: quit it and start again
        HeaderButton {
            visible: root.current !== "" && root.shown > 0
            text: "\u21bb Restart app"
            pixelSize: pal.fw(11)
            textColor: pal.dim
            onClicked: root.launch("move")
        }
    }
    Item {
        id: host
        visible: root.embed
        Layout.fillWidth: true
        Layout.fillHeight: true
        clip: true
        Item {
            id: stage
            anchors.fill: parent
            Repeater {
                model: root.embed && root.compositor && root.dpr > 0 ? root.compositor.surfaces : null
                delegate: AppSurface {
                    id: view
                    required property var toplevel
                    required property var xdg
                    // a window that refuses the area's size (or has not redrawn yet) keeps its
                    // proportions: stretching it into the area squeezed it sideways
                    readonly property int areaWidth: Math.round(stage.width)
                    readonly property int areaHeight: Math.round(stage.height)
                    readonly property size natural: xdg && xdg.surface ? xdg.surface.destinationSize : Qt.size(0, 0)
                    readonly property bool fits: natural.width <= 0 || natural.height <= 0
                        || (Math.abs(natural.width - areaWidth) < 2 && Math.abs(natural.height - areaHeight) < 2)
                    readonly property real shrink: fits ? 1 : Math.min(1, areaWidth / natural.width, areaHeight / natural.height)
                    width: dialog ? xdg.windowGeometry.width : fits ? areaWidth : Math.round(natural.width * shrink)
                    height: dialog ? xdg.windowGeometry.height : fits ? areaHeight : Math.round(natural.height * shrink)
                    shellSurface: xdg
                    popups: root.compositor.popups
                    bounds: stage
                    onToplevelChanged: if (!toplevel && root.compositor) Qt.callLater(root.compositor.prune)
                    visible: root.shows(toplevel, root.current) && root.off.indexOf(root.current) < 0
                    // dialogs keep their own size, centred by the app; main windows fill the area
                    readonly property bool dialog: !!toplevel && toplevel.parentToplevel !== null
                    x: Math.max(0, Math.round((stage.width - width) / 2))
                    y: Math.max(0, Math.round((stage.height - height) / 2))
                    z: dialog ? 1 : 0
                    property int corrections: 0
                    function fit() {
                        if (toplevel && !dialog && areaWidth > 0 && areaHeight > 0) toplevel.sendMaximized(Qt.size(areaWidth, areaHeight))
                    }
                    // some apps map at their remembered size and ignore the first request: ask again
                    Timer {
                        interval: 600
                        repeat: true
                        running: view.visible && !view.dialog && view.corrections < 5
                        onTriggered: {
                            const g = view.xdg.windowGeometry
                            if (Math.abs(g.width - view.areaWidth) < 2 && Math.abs(g.height - view.areaHeight) < 2) return
                            view.corrections++
                            view.fit()
                        }
                    }
                    // the protocol wants an answer to these: a main window stays at the area's size
                    function answer(full) {
                        if (dialog) toplevel.sendUnmaximized()
                        else if (full && areaWidth > 0 && areaHeight > 0) toplevel.sendFullscreen(Qt.size(areaWidth, areaHeight))
                        else fit()
                    }
                    Connections {
                        target: view.toplevel
                        function onSetMaximized() { view.answer(false) }
                        function onUnsetMaximized() { view.answer(false) }
                        function onSetFullscreen() { view.answer(true) }
                        function onUnsetFullscreen() { view.answer(false) }
                    }
                    onAreaWidthChanged: { corrections = 0; if (!visible) stale = true; fit() }
                    onAreaHeightChanged: { corrections = 0; if (!visible) stale = true; fit() }
                    onVisibleChanged: {
                        if (visible) { if (stale) drop(); fit(); takeFocus() }
                        else if (repaint.running || reveal.running) { repaint.stop(); reveal.stop(); paintEnabled = true; stale = true }
                    }
                    Component.onCompleted: { fit(); if (visible) { drop(); takeFocus() } }
                    // Qt keeps a surface's scene graph node scaled for an earlier buffer when the
                    // size changed while hidden or during the first map: the app showed magnified,
                    // clicks landing elsewhere. Drop the node, build it anew. Only after such a
                    // change: on every tab switch it showed the app, blanked it and showed it again.
                    // A hidden app resizes only once it is shown, so it stays blank until it has the
                    // area's size (600 ms at most): drawn earlier, it appeared twice.
                    property bool stale: true
                    function drop() {
                        view.paintEnabled = false
                        reveal.interval = dialog || fits ? 50 : 600
                        reveal.restart()
                    }
                    function sizeChanged() {
                        if (!visible) stale = true
                        else if (view.paintEnabled) repaint.restart()
                        else if (dialog || fits) { reveal.interval = 120; reveal.restart() }
                    }
                    Timer { id: repaint; interval: 120; onTriggered: view.drop() }
                    Timer { id: reveal; onTriggered: { view.stale = false; view.paintEnabled = true } }
                    Connections {
                        target: view.xdg ? view.xdg.surface : null
                        function onDestinationSizeChanged() { view.sizeChanged() }
                        function onBufferSizeChanged() { view.sizeChanged() }
                    }
                }
            }
        }
        ColumnLayout {
            anchors.centerIn: parent
            visible: root.shown === 0
            spacing: 8
            Controls.Label {
                Layout.alignment: Qt.AlignHCenter
                text: root.current === "" ? "Pick an app above to use it here"
                    : root.outside ? "It is open in its own window. Moving it here closes that window first."
                    : root.starting ? "Opening \u2026" : "Not open here. Click its tab to start it."
                color: pal.dim
                font.pixelSize: pal.fw(11)
            }
            HeaderButton {
                Layout.alignment: Qt.AlignHCenter
                visible: root.outside
                text: "Move it here"
                pixelSize: pal.fw(11)
                textColor: pal.accent
                onClicked: root.launch("move")
            }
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
