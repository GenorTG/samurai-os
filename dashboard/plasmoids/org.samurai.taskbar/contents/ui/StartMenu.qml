/*
SPDX-FileCopyrightText: 2026 Samurai OS contributors
SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

The start menu: a Plasma dialog docked to the bottom bar's edge (like Kickoff), opened by the Super key
or the start button. Search and every installed application on the right (grouped, type to filter,
Enter starts the first hit); on the left the system entries (files, terminal, toolbox, settings, lock,
sleep, log out, restart, shut down) in two looks, chosen at the top and remembered: icons and text,
or icons only.
*/
import QtQuick
import QtQuick.Layouts
import QtQuick.Controls as Controls
import org.kde.kirigami as Kirigami
import org.kde.plasma.core as PlasmaCore
import org.kde.plasma.plasma5support as P5Support

import "pins.js" as Pins

PlasmaCore.Dialog {
    id: dlg

    property Item anchorItem: null
    property string look: "text"          // "text" | "icons"
    signal triggered(string action)
    signal launchRequested(string path)
    signal pinToggled(string path)        // right click: pin the app to / unpin it from the taskbar
    property var pinnedUrls: []
    property bool pinNames: false         // owned and saved by the taskbar (taskbar.json)
    signal pinNamesToggled(bool on)
    property var apps: []                 // [{path, name, icon, comment, group, keywords}]
    property string query: ""
    property string group: "All"
    // looks (Settings panel, saved): solid by default, no transparency at all
    property int transparency: 0          // percent, 0 = fully opaque
    readonly property int cornerRadius: 0   // square, flush against the bar and the screen edge
    property string accentName: "samurai"  // samurai | orange | blue | green | purple | pink
    property string size: "normal"         // compact | normal | large
    property bool showDescriptions: true
    property bool showSettings: false

    readonly property string stateSh: "sh " + JSON.stringify(decodeURIComponent(
        Qt.resolvedUrl("../code/state.sh").toString().replace(/^file:\/\//, "")))
    readonly property string confPath: "~/.config/samurai/startmenu.json"

    readonly property var entries: [
        { label: "Search apps and files", icon: "search",                action: "launcher" },
        { label: "Files",                 icon: "system-file-manager",    action: "files" },
        { label: "Terminal",              icon: "utilities-terminal",     action: "konsole" },
        { label: "Samurai Toolbox",       icon: "applications-system",    action: "toolbox" },
        { label: "System settings",       icon: "preferences-system",     action: "systemsettings" },
        { label: "Lock screen",           icon: "system-lock-screen",     action: "lock",     gap: true },
        { label: "Sleep",                 icon: "system-suspend",         action: "suspend" },
        { label: "Log out",               icon: "system-log-out",         action: "logout" },
        { label: "Restart",               icon: "system-reboot",          action: "reboot" },
        { label: "Shut down",             icon: "system-shutdown",        action: "shutdown" }
    ]

    visualParent: anchorItem
    location: PlasmaCore.Types.BottomEdge
    hideOnWindowDeactivate: true
    floating: 0
    type: PlasmaCore.Dialog.Dock
    backgroundHints: PlasmaCore.Types.NoBackground   // no Plasma frame at all: the one border is the surface below

    readonly property string appsScript: decodeURIComponent(
        Qt.resolvedUrl("../code/apps-list.py").toString().replace(/^file:\/\//, ""))
    readonly property var groups: {
        const order = ["Internet", "Office", "Development", "Graphics", "Media", "Games", "System", "Utilities", "Other"]
        const have = new Set(apps.map(a => a.group))
        return ["All"].concat(order.filter(g => have.has(g)))
    }
    readonly property var shown: {
        const q = query.trim().toLowerCase()
        if (q !== "") {
            const hit = (a) => a.name.toLowerCase().indexOf(q) >= 0 || a.comment.toLowerCase().indexOf(q) >= 0
                               || a.keywords.toLowerCase().indexOf(q) >= 0
            // names that start with the text first
            const all = apps.filter(hit)
            return all.filter(a => a.name.toLowerCase().indexOf(q) === 0)
                      .concat(all.filter(a => a.name.toLowerCase().indexOf(q) !== 0))
        }
        return group === "All" ? apps : apps.filter(a => a.group === group)
    }
    function toggle() {
        visible = !visible
    }
    onVisibleChanged: {
        if (!visible) showSettings = false
        if (visible) {
            query = ""
            group = "All"
            appsRunner.connectSource("python3 -I " + JSON.stringify(appsScript))
            requestActivate()
            search.forceActiveFocus()
        }
    }
    function launch(a) {
        visible = false
        launchRequested(a.path)
    }
    function saveState() {
        runner.connectSource(stateSh + " write " + dlg.confPath + " " + JSON.stringify(JSON.stringify({
            look: look, transparency: transparency, accentName: accentName,
            size: size, showDescriptions: showDescriptions })))
    }
    function setLook(value) {
        look = value
        saveState()
    }


    Component.onCompleted: runner.connectSource(stateSh + " read " + confPath)

    mainItem: Item {
        id: shell
        readonly property real listWidth: pal.gb(dlg.size === "compact" ? 320 : (dlg.size === "large" ? 460 : 380))
        implicitWidth: pal.gb(dlg.look === "icons" ? 56 : 188) + 12 + listWidth + 28
        // the dialog window ends a few px inside the bar; the surface is lifted by `lift` so its border rests on the bar
        readonly property real lift: 5.6
        implicitHeight: pal.gb(dlg.size === "compact" ? 420 : (dlg.size === "large" ? 580 : 490)) + lift

        DesktopPalette { id: pal }
        readonly property color accent: ({ samurai: pal.accent, orange: "#ff8a3d", blue: "#4c9aff",
                                           green: "#3ecf8e", purple: "#a77bff", pink: "#ff6fae" })[dlg.accentName] || pal.accent

        Rectangle {
            anchors.fill: parent
            anchors.bottomMargin: shell.lift
            radius: dlg.cornerRadius
            color: Qt.rgba(pal.surface.r, pal.surface.g, pal.surface.b, 1 - dlg.transparency / 100)
            border.width: pal.borderWidth
            border.color: shell.accent
        }

    RowLayout {
        id: body
        anchors.fill: parent
        anchors.margins: 14
        anchors.bottomMargin: 14 + shell.lift
        spacing: Kirigami.Units.largeSpacing
        // explicit colours: a panel's Qt palette resolves to black on the dark surface
        palette.windowText: pal.text
        palette.text: pal.text
        palette.buttonText: pal.text
        palette.button: pal.surfaceHi
        palette.base: pal.sunken
        palette.window: pal.surface
        palette.highlight: shell.accent
        palette.highlightedText: pal.text
        palette.placeholderText: pal.dim
        palette.mid: pal.line

        P5Support.DataSource {
            id: runner
            engine: "executable"
            onNewData: (source, data) => {
                disconnectSource(source)
                if (source.indexOf(" read ") > 0) {
                    try {
                        const c = JSON.parse(data.stdout)
                        if (c.look === "icons" || c.look === "text") dlg.look = c.look
                        if (c.transparency !== undefined) dlg.transparency = Math.max(0, Math.min(40, c.transparency))
                        if (c.accentName) dlg.accentName = c.accentName
                        if (c.size === "compact" || c.size === "normal" || c.size === "large") dlg.size = c.size
                        if (c.showDescriptions !== undefined) dlg.showDescriptions = c.showDescriptions === true
                    } catch (e) { /* no saved look yet */ }
                }
            }
        }
        P5Support.DataSource {
            id: appsRunner
            engine: "executable"
            onNewData: (source, data) => {
                disconnectSource(source)
                dlg.apps = (data["stdout"] || "").split("\n").filter(l => l !== "").map(l => {
                    const f = l.split("\t")
                    return { path: f[0], name: f[1] || "", icon: f[2] || "application-x-executable",
                             comment: f[3] || "", group: f[4] || "Other", keywords: f[5] || "" }
                })
            }
        }

        // ---- left: the system entries
        ColumnLayout {
            Layout.preferredWidth: pal.gb(dlg.look === "icons" ? 56 : 188)
            Layout.fillHeight: true
            spacing: Kirigami.Units.smallSpacing

            RowLayout {
                Layout.fillWidth: true
                spacing: Kirigami.Units.smallSpacing
                SqButton {
                    centered: true
                    icon.name: "view-list-details"
                    checkable: true
                    checked: dlg.look === "text"
                    display: Controls.AbstractButton.IconOnly
                    Controls.ToolTip { visible: parent.hovered; text: "Icons and text"; x: parent.width + 8; y: (parent.height - height) / 2 }
                    onClicked: dlg.setLook("text")
                }
                SqButton {
                    centered: true
                    icon.name: "view-list-icons"
                    checkable: true
                    checked: dlg.look === "icons"
                    display: Controls.AbstractButton.IconOnly
                    Controls.ToolTip { visible: parent.hovered; text: "Icons only"; x: parent.width + 8; y: (parent.height - height) / 2 }
                    onClicked: dlg.setLook("icons")
                }
                Item { Layout.fillWidth: true }
                SqButton {
                    centered: true
                    icon.name: "configure"
                    checkable: true
                    checked: dlg.showSettings
                    display: Controls.AbstractButton.IconOnly
                    Controls.ToolTip { visible: parent.hovered; text: "Style this menu"; x: parent.width + 8; y: (parent.height - height) / 2 }
                    onClicked: dlg.showSettings = !dlg.showSettings
                }
            }
            Repeater {
                model: dlg.entries
                delegate: ColumnLayout {
                    id: row
                    required property var modelData
                    Layout.fillWidth: true
                    spacing: Kirigami.Units.smallSpacing
                    Item { visible: row.modelData.gap === true; Layout.fillHeight: true }
                    Rectangle {
                        visible: row.modelData.gap === true
                        Layout.fillWidth: true
                        Layout.preferredHeight: 1
                        color: Kirigami.Theme.textColor
                        opacity: 0.2
                    }
                    SqButton {
                        Layout.fillWidth: true
                        icon.name: row.modelData.icon
                        icon.width: pal.gb(22)
                        icon.height: pal.gb(22)
                        text: row.modelData.label
                        font.pixelSize: pal.fb(11)
                        display: dlg.look === "icons" ? Controls.AbstractButton.IconOnly
                                                      : Controls.AbstractButton.TextBesideIcon
                        Controls.ToolTip { visible: dlg.look === "icons" && parent.hovered; text: row.modelData.label; x: parent.width + 8; y: (parent.height - height) / 2 }
                        onClicked: {
                            dlg.visible = false
                            dlg.triggered(row.modelData.action)
                        }
                    }
                }
            }
        }

        Rectangle { Layout.fillHeight: true; Layout.preferredWidth: 1; color: Kirigami.Theme.textColor; opacity: 0.15 }

        // ---- right: search and every application
        ColumnLayout {
            Layout.fillWidth: true
            Layout.fillHeight: true
            visible: !dlg.showSettings
            spacing: Kirigami.Units.smallSpacing

            Controls.TextField {
                background: Rectangle { radius: 0; color: pal.sunken; border.width: 1; border.color: parent.activeFocus ? shell.accent : pal.line }
                id: search
                Layout.fillWidth: true
                placeholderText: "Search applications…"
                text: dlg.query
                onTextChanged: dlg.query = text
                Keys.onReturnPressed: if (dlg.shown.length > 0) dlg.launch(dlg.shown[0])
                Keys.onEnterPressed: if (dlg.shown.length > 0) dlg.launch(dlg.shown[0])
                Keys.onDownPressed: { appList.forceActiveFocus(); appList.currentIndex = 0 }
                Keys.onEscapePressed: dlg.visible = false
            }
            Flow {
                Layout.fillWidth: true
                spacing: 4
                visible: dlg.query.trim() === ""
                Repeater {
                    model: dlg.groups
                    delegate: SqButton {
                        centered: true
                        required property string modelData
                        text: modelData
                        checkable: true
                        checked: dlg.group === modelData
                        font.pixelSize: pal.fb(11)
                        implicitHeight: pal.gb(30)
                        onClicked: dlg.group = modelData
                    }
                }
            }
            ListView {
                id: appList
                Layout.fillWidth: true
                Layout.fillHeight: true
                clip: true
                model: dlg.shown
                currentIndex: -1
                boundsBehavior: Flickable.StopAtBounds
                Controls.ScrollBar.vertical: Controls.ScrollBar {
                    id: pillBar
                    background: null
                    contentItem: Rectangle {
                        implicitWidth: pal.gb(6)
                        radius: 3
                        color: shell.accent
                        opacity: pillBar.active ? 0.85 : 0
                    }
                }
                Keys.onReturnPressed: if (currentIndex >= 0) dlg.launch(dlg.shown[currentIndex])
                Keys.onEscapePressed: dlg.visible = false
                delegate: Controls.ItemDelegate {
                    background: Rectangle {
                        radius: 0
                        color: (parent.highlighted || parent.hovered) ? Qt.rgba(shell.accent.r, shell.accent.g, shell.accent.b, 0.22) : "transparent"
                        border.width: parent.highlighted ? 1 : 0
                        border.color: shell.accent
                    }
                    required property var modelData
                    required property int index
                    width: appList.width - 10
                    height: pal.gb(dlg.showDescriptions ? 48 : 36)
                    topPadding: 8
                    bottomPadding: 8
                    leftPadding: 12
                    rightPadding: 12
                    highlighted: ListView.isCurrentItem
                    contentItem: RowLayout {
                        spacing: 10
                        Kirigami.Icon { source: modelData.icon; Layout.preferredWidth: pal.gb(26); Layout.preferredHeight: pal.gb(26) }
                        ColumnLayout {
                            spacing: 0
                            Layout.fillWidth: true
                            Controls.Label { text: modelData.name; font.pixelSize: pal.fb(11); elide: Text.ElideRight; Layout.fillWidth: true }
                            Controls.Label {
                                text: modelData.comment
                                visible: text !== "" && dlg.showDescriptions
                                elide: Text.ElideRight
                                Layout.fillWidth: true
                                opacity: 0.6
                                font.pixelSize: pal.fb(10)
                            }
                        }
                    }
                    onClicked: dlg.launch(modelData)
                    TapHandler {
                        acceptedButtons: Qt.RightButton
                        onTapped: pinMenu.popup()
                    }
                    Controls.Menu {
                        id: pinMenu
                        readonly property bool isPinned: dlg.pinnedUrls.indexOf(Pins.urlFromPath(modelData.path)) >= 0
                        Controls.MenuItem {
                            text: pinMenu.isPinned ? "Unpin from taskbar" : "Pin to taskbar"
                            onTriggered: dlg.pinToggled(modelData.path)
                        }
                    }
                }
                Controls.Label {
                    anchors.centerIn: parent
                    visible: dlg.shown.length === 0
                    text: dlg.apps.length === 0 ? "Loading…" : "Nothing found"
                    opacity: 0.6
                }
            }
        }

        // ---- right: how this menu looks
        ColumnLayout {
            Layout.fillWidth: true
            Layout.fillHeight: true
            visible: dlg.showSettings
            spacing: 10

            Controls.Label { text: "Style"; font.bold: true; font.pixelSize: pal.fb(14) }

            Controls.Label { text: "Transparency  " + dlg.transparency + "%" + (dlg.transparency === 0 ? "  (solid)" : ""); opacity: 0.8 }
            Controls.Slider {
                Layout.fillWidth: true
                from: 0; to: 40; stepSize: 5
                value: dlg.transparency
                onMoved: { dlg.transparency = value; dlg.saveState() }
            }

            Controls.Label { text: "Accent colour"; opacity: 0.8 }
            Row {
                spacing: 8
                Repeater {
                    model: ["samurai", "orange", "blue", "green", "purple", "pink"]
                    delegate: Rectangle {
                        required property string modelData
                        width: pal.gb(26); height: pal.gb(26); radius: pal.r(13)
                        color: ({ samurai: pal.accent, orange: "#ff8a3d", blue: "#4c9aff", green: "#3ecf8e",
                                  purple: "#a77bff", pink: "#ff6fae" })[modelData]
                        border.width: dlg.accentName === modelData ? 3 : 1
                        border.color: dlg.accentName === modelData ? pal.text : pal.line
                        MouseArea {
                            anchors.fill: parent
                            onClicked: { dlg.accentName = parent.modelData; dlg.saveState() }
                        }
                    }
                }
            }

            Controls.Label { text: "Size"; opacity: 0.8 }
            Row {
                spacing: 6
                Repeater {
                    model: ["compact", "normal", "large"]
                    delegate: SqButton {
                        centered: true
                        required property string modelData
                        text: modelData.charAt(0).toUpperCase() + modelData.slice(1)
                        checkable: true
                        checked: dlg.size === modelData
                        onClicked: { dlg.size = modelData; dlg.saveState() }
                    }
                }
            }

            Controls.CheckBox {
                text: "Show app descriptions"
                checked: dlg.showDescriptions
                onToggled: { dlg.showDescriptions = checked; dlg.saveState() }
            }
            Controls.CheckBox {
                text: "Show names on closed pinned apps"
                checked: dlg.pinNames
                onToggled: dlg.pinNamesToggled(checked)
            }
            Controls.Button {
                background: Rectangle { radius: 0; color: parent.hovered ? pal.surfaceHi : pal.sunken; border.width: 1; border.color: pal.line }
                text: "Back to the defaults"
                onClicked: {
                    dlg.transparency = 0; dlg.accentName = "samurai"
                    dlg.size = "normal"; dlg.showDescriptions = true; dlg.saveState(); dlg.pinNamesToggled(false)
                }
            }
            Item { Layout.fillHeight: true }
        }
    }
    }
}
