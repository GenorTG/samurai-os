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

PlasmaCore.Dialog {
    id: dlg

    property Item anchorItem: null
    property string look: "text"          // "text" | "icons"
    signal triggered(string action)
    signal launchRequested(string path)
    property var apps: []                 // [{path, name, icon, comment, group, keywords}]
    property string query: ""
    property string group: "All"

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
    function setLook(value) {
        look = value
        runner.connectSource(stateSh + " write " + dlg.confPath + " "
            + JSON.stringify(JSON.stringify({ look: value })))
    }


    Component.onCompleted: runner.connectSource(stateSh + " read " + confPath)

    mainItem: RowLayout {
        id: body
        spacing: Kirigami.Units.largeSpacing
        implicitWidth: (dlg.look === "icons" ? 56 : 188) + 12 + 380
        implicitHeight: 480

        P5Support.DataSource {
            id: runner
            engine: "executable"
            onNewData: (source, data) => {
                disconnectSource(source)
                if (source.indexOf(" read ") > 0) {
                    try {
                        const c = JSON.parse(data.stdout)
                        if (c.look === "icons" || c.look === "text") dlg.look = c.look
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
            Layout.preferredWidth: dlg.look === "icons" ? 56 : 188
            Layout.fillHeight: true
            spacing: Kirigami.Units.smallSpacing

            RowLayout {
                Layout.fillWidth: true
                spacing: Kirigami.Units.smallSpacing
                Controls.ToolButton {
                    icon.name: "view-list-details"
                    checkable: true
                    checked: dlg.look === "text"
                    display: Controls.AbstractButton.IconOnly
                    Controls.ToolTip.visible: hovered
                    Controls.ToolTip.text: "Icons and text"
                    onClicked: dlg.setLook("text")
                }
                Controls.ToolButton {
                    icon.name: "view-list-icons"
                    checkable: true
                    checked: dlg.look === "icons"
                    display: Controls.AbstractButton.IconOnly
                    Controls.ToolTip.visible: hovered
                    Controls.ToolTip.text: "Icons only"
                    onClicked: dlg.setLook("icons")
                }
                Item { Layout.fillWidth: true }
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
                    Controls.ToolButton {
                        Layout.fillWidth: true
                        icon.name: row.modelData.icon
                        icon.width: 22
                        icon.height: 22
                        text: row.modelData.label
                        display: dlg.look === "icons" ? Controls.AbstractButton.IconOnly
                                                      : Controls.AbstractButton.TextBesideIcon
                        Controls.ToolTip.visible: dlg.look === "icons" && hovered
                        Controls.ToolTip.text: row.modelData.label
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
            spacing: Kirigami.Units.smallSpacing

            Controls.TextField {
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
                    delegate: Controls.ToolButton {
                        required property string modelData
                        text: modelData
                        checkable: true
                        checked: dlg.group === modelData
                        font.pixelSize: 11
                        implicitHeight: 24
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
                Controls.ScrollBar.vertical: Controls.ScrollBar { }
                Keys.onReturnPressed: if (currentIndex >= 0) dlg.launch(dlg.shown[currentIndex])
                Keys.onEscapePressed: dlg.visible = false
                delegate: Controls.ItemDelegate {
                    required property var modelData
                    required property int index
                    width: appList.width - 10
                    height: 40
                    highlighted: ListView.isCurrentItem
                    contentItem: RowLayout {
                        spacing: 10
                        Kirigami.Icon { source: modelData.icon; Layout.preferredWidth: 26; Layout.preferredHeight: 26 }
                        ColumnLayout {
                            spacing: 0
                            Layout.fillWidth: true
                            Controls.Label { text: modelData.name; elide: Text.ElideRight; Layout.fillWidth: true }
                            Controls.Label {
                                text: modelData.comment
                                visible: text !== ""
                                elide: Text.ElideRight
                                Layout.fillWidth: true
                                opacity: 0.6
                                font.pixelSize: 10
                            }
                        }
                    }
                    onClicked: dlg.launch(modelData)
                }
                Controls.Label {
                    anchors.centerIn: parent
                    visible: dlg.shown.length === 0
                    text: dlg.apps.length === 0 ? "Loading…" : "Nothing found"
                    opacity: 0.6
                }
            }
        }
    }
}
