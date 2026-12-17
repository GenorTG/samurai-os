/*
SPDX-FileCopyrightText: 2026 Samurai OS contributors
SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

The start menu: a Plasma dialog docked to the bottom bar's edge (like Kickoff), not a floating
popup. Two looks, chosen at the top and remembered: icons and text, or icons only.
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

    function toggle() {
        visible = !visible
    }
    function setLook(value) {
        look = value
        runner.connectSource(stateSh + " write " + dlg.confPath + " "
            + JSON.stringify(JSON.stringify({ look: value })))
    }

    Component.onCompleted: runner.connectSource(stateSh + " read " + confPath)

    mainItem: ColumnLayout {
        id: body
        spacing: Kirigami.Units.smallSpacing
        implicitWidth: dlg.look === "icons" ? 56 : 240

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
}
