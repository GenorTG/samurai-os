/*
SPDX-FileCopyrightText: 2026 Samurai OS contributors
SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

One widget on the Samurai desktop.

The card is a layered surface: a slightly raised panel over the desktop, a hairline
border, a soft top highlight, and an accent rail that lights up when the widget is the
one being worked in. Arrange controls only exist in arrange mode; a gear opens the
widget's own settings.
*/
import QtQuick
import QtQuick.Controls
import QtQuick.Controls as Controls
import QtQuick.Layouts
import org.kde.kirigami as Kirigami

Rectangle {
    id: root

    property string paneType: ""
    property string title: ""
    property bool expanded: false
    property bool editMode: false
    property var settings: ({})
    property var dock: ({ ev: "", pid: 0, x: 0, y: 0, seq: 0 })   // Konsole window drag events

    // sessions are owned by the desktop and shared with every terminal widget
    property var sessions: []
    property string activeSessionId: ""
    signal sessionSelected(string id)

    signal settingsRequested()
    signal sessionOpened(string label, string command, string kind)
    signal settingChanged(string key, var value)
    signal sessionClosed(string id)
    signal sessionPopped(string id, bool out)
    signal sessionPinned(string id, bool on)
    signal newLocalSessionRequested()
    signal sessionAdopted(string id, string label)

    property var compositor: null   // the desktop's app display server, made on first use
    signal compositorWanted()

    signal expandRequested()
    signal closeRequested()

    // ---- focus (WidgetFocus.qml): hovering fills the ring, a full ring asks for the focus
    property bool focused: false
    property int hoverFocusMs: 0        // 0 = hovering does not focus (now)
    signal focusRequested()
    property bool spent: false          // unfocused under the pointer: leave before it fills again
    onFocusedChanged: {
        ring.progress = focused ? 1 : 0
        if (focused) fill.stop()
        else if (hoverArea.hovered) root.spent = true
    }
    readonly property bool arming: root.hoverFocusMs > 0 && hoverArea.hovered && !root.focused && !root.spent
    onArmingChanged: {
        if (arming) fill.restart()
        else { fill.stop(); ring.progress = root.focused ? 1 : 0 }
    }

    // palette, shared with the rest of the desktop and taken from the colour scheme
    DesktopPalette { id: pal }

    readonly property color cSurface: pal.surface
    readonly property color cSurfaceTop: pal.surfaceHi
    readonly property color cLine: pal.line
    readonly property color cLineHot: pal.lineHot
    readonly property color cText: pal.text
    readonly property color cDim: pal.dim
    readonly property color cAccent: pal.accent
    readonly property color cAccentWarm: pal.neutral

    readonly property bool active: hoverArea.hovered || root.editMode
    readonly property bool scrollInside: root.settings.scroll === true && !root.expanded
    // what "full size" means when scrolling: the widget's own height if it reports one,
    // otherwise the height it gets on a full-screen zoom
    // The smallest body each widget can be drawn at without losing controls. A cell
    // smaller than this lays the widget out at this height and scrolls it, instead of
    // clipping it (a 1-row Monitor hid its CPU and memory bars, QA 2026-12-06).
    property int minBody: 150
    readonly property bool autoScroll: !root.expanded && !root.scrollInside && scroller.height > 0
                                       && root.paneType !== "monitor"   // the Monitor fits itself, never scrolls
                                       && scroller.height < root.minBody
    readonly property real fullBodyHeight: Math.max(body.item && body.item.implicitHeight > 0 ? body.item.implicitHeight : 0, pal.gw(460))

    radius: pal.r(14)
    color: root.cSurface
    border.width: pal.borderWidth
    border.color: root.expanded || root.editMode ? root.cAccent : pal.edge

    Behavior on border.color { ColorAnimation { duration: 120 } }

    // A full-screen card keeps its clicks: one that no control took (a disabled button,
    // empty space) fell through to the dim backdrop, which closes the zoom; Save in SSH
    // hosts did that (QA 2026-12-06).
    MouseArea {
        anchors.fill: parent
        z: -1
        enabled: root.expanded
        acceptedButtons: Qt.AllButtons
        onWheel: (wheel) => wheel.accepted = false
    }

    // a hairline of light along the top edge: what makes a flat rectangle read as a panel
    Rectangle {
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        anchors.leftMargin: 14
        anchors.rightMargin: 14
        anchors.topMargin: 1
        height: 1
        color: Qt.rgba(1, 1, 1, 0.05)
    }

    HoverHandler {
        id: hoverArea
        onHoveredChanged: if (!hovered) root.spent = false
    }

    // above the content, takes no input
    FocusRing {
        id: ring
        anchors.fill: parent
        z: 5
        visible: !root.expanded && !root.editMode && (hoverArea.hovered || root.focused)
        radius: root.radius
        thickness: pal.borderWidth + 2
        base: pal.text
        accent: root.cAccent
    }
    NumberAnimation {
        id: fill
        target: ring
        property: "progress"
        from: 0; to: 1
        duration: root.hoverFocusMs > 0 ? root.hoverFocusMs : 1
        onFinished: root.focusRequested()
    }

    // right-click on a widget's title strip opens the desktop menu (edit mode, add a widget)
    signal contextRequested()
    MouseArea {
        z: -1
        x: 0
        y: 0
        width: parent.width
        height: pal.gw(46)
        acceptedButtons: Qt.RightButton
        onClicked: root.contextRequested()
    }

    ColumnLayout {
        anchors.fill: parent
        anchors.margins: 14
        spacing: 10

        // ------------------------------------------------------------- header
        RowLayout {
            Layout.fillWidth: true
            spacing: 6
            Layout.preferredHeight: pal.gw(22)

            Rectangle {
                width: 3
                height: pal.gw(13)
                radius: pal.r(2)
                color: root.expanded || root.active ? root.cAccent : root.cLineHot
                Behavior on color { ColorAnimation { duration: 120 } }
            }
            Controls.Label {
                text: root.title
                color: root.cText
                font.pixelSize: pal.fw(13)
                font.weight: Font.DemiBold
                font.letterSpacing: 0.2
                elide: Text.ElideRight
                Layout.fillWidth: true
                Layout.leftMargin: 2
            }

            Controls.ToolButton {
                visible: root.editMode && !root.expanded   // changing a widget is editing
                implicitWidth: pal.gw(22)
                implicitHeight: pal.gw(22)
                icon.name: "configure"
                icon.width: pal.gw(12)
                icon.height: pal.gw(12)
                display: Controls.AbstractButton.IconOnly
                Tip { shown: parent.hovered; text: "This widget's settings" }
                onClicked: root.settingsRequested()
            }
            Controls.ToolButton {
                visible: root.active || root.expanded
                implicitWidth: pal.gw(22)
                implicitHeight: pal.gw(22)
                text: root.expanded ? "\u2921" : "\u2922"
                font.pixelSize: pal.fw(11)
                Tip { shown: parent.hovered; text: root.expanded ? "Back to the grid" : "Enlarge" }
                onClicked: root.expandRequested()
            }
            Controls.ToolButton {
                visible: root.editMode && !root.expanded   // removing a widget is editing
                implicitWidth: pal.gw(22)
                implicitHeight: pal.gw(22)
                text: "\u2715"
                font.pixelSize: pal.fw(11)
                Tip { shown: parent.hovered; text: "Remove this widget" }
                onClicked: root.closeRequested()
            }
        }

        // --------------------------------------------------------------- body
        // Scroll inside (per-widget setting): the body is laid out at a comfortable
        // full size and the card scrolls over it, instead of squeezing it into the cell.
        Flickable {
            id: scroller
            Layout.fillWidth: true
            // 2px of air inside the clip: at 125% a clip edge falls between pixels and eats a 1px border
            Layout.leftMargin: -2
            Layout.rightMargin: -2
            Layout.fillHeight: true
            clip: true
            interactive: (root.scrollInside || root.autoScroll) && contentHeight > height
            boundsBehavior: Flickable.StopAtBounds
            contentWidth: width
            contentHeight: root.scrollInside ? Math.max(height, root.fullBodyHeight)
                         : root.autoScroll ? root.minBody : height
            Controls.ScrollBar.vertical: SlimScrollBar {
                policy: scroller.interactive ? Controls.ScrollBar.AsNeeded : Controls.ScrollBar.AlwaysOff
            }

        Loader {
            id: body
            x: 2
            width: scroller.width - 4 - (scroller.interactive ? 16 : 0)
            height: scroller.contentHeight
            sourceComponent: {
                switch (root.paneType) {
                case "search":    return searchPane
                case "console":   return consolePane
                case "monitor":   return monitorPane
                case "logs":      return logsPane
                case "services":  return servicesPane
                case "gaming":    return gamingPane
                case "sandbox":   return sandboxPane
                case "messaging": return messagingPane
                case "ssh":       return sshPane
                case "shortcuts": return shortcutsPane
                case "media":     return mediaPane
                case "clock":     return clockPane
                case "ai":        return aiPane
                case "chess":     return chessPane
                default:          return null
                }
            }
        }
        }
    }

    Component {
        id: consolePane
        TerminalPane {
            sessions: root.sessions
            activeId: root.activeSessionId
            dock: root.dock
            fontPx: root.settings.fontPx !== undefined ? root.settings.fontPx : 12
            scheme: root.settings.scheme || (pal.dark ? "BreezeModified" : "SamuraiLight")
            onLaunchRequested: (label, command, kind) => root.sessionOpened(label, command, kind)
            onSelectRequested: (id) => root.sessionSelected(id)
            onSettingRequested: (key, value) => root.settingChanged(key, value)
            onCloseRequested: (id) => root.sessionClosed(id)
            onPopRequested: (id, out) => root.sessionPopped(id, out)
            onPinRequested: (id, on) => root.sessionPinned(id, on)
            onNewLocalRequested: root.newLocalSessionRequested()
            onAdopted: (id, label) => root.sessionAdopted(id, label)
            onNewShellRequested: (label, shell) => root.sessionOpened(label, shell, "local")
            onOpenRequested: (label, command) => root.sessionOpened(label, command, "sandbox")
        }
    }
    Component {
        id: sshPane
        SshPane {
            onConnectRequested: (command, label) => root.sessionOpened(label, command, "ssh")
        }
    }
    Component { id: monitorPane;   MonitorPane { interval: root.settings.interval !== undefined ? root.settings.interval : 2000 } }
    Component {
        id: logsPane
        LogsPane {
            windowMinutes: root.settings.windowMinutes !== undefined ? root.settings.windowMinutes : 10
            category: root.settings.category !== undefined ? root.settings.category : "system"
        }
    }
    Component { id: clockPane;     ClockPane { clock24: root.settings.clock24 !== false } }
    Component { id: mediaPane;     MediaPane { } }
    Component { id: shortcutsPane; ShortcutsPane { } }
    Component { id: searchPane;    SearchPane { } }
    Component {
        id: servicesPane
        ServicesPane {
            scope: root.settings.scope !== undefined ? root.settings.scope : "user"
        }
    }
    Component { id: gamingPane; GamingPane { } }
    Component { id: chessPane; ChessPane { } }
    Component {
        id: messagingPane
        MessagingPane {
            embed: root.expanded && root.visible
            current: root.settings.app || ""
            onChosen: (id) => root.settingChanged("app", id)
            onEnlargeRequested: root.expandRequested()
            compositor: root.compositor
            off: root.settings.off !== undefined ? root.settings.off : ["telegram"]
            onOffEdited: (ids) => root.settingChanged("off", ids)
            onCompositorWanted: root.compositorWanted()
        }
    }
    Component {
        id: sandboxPane
        SandboxPane {
            onRunRequested: (command, label) => root.sessionOpened(label, command, "sandbox")
        }
    }
    Component {
        id: aiPane
        AiPane {
            tool: root.settings.tool !== undefined ? root.settings.tool : ""
            binary: root.settings.binary !== undefined ? root.settings.binary : ""
            onRunRequested: (command, label) => root.sessionOpened(label, command, "ai")
        }
    }
}
