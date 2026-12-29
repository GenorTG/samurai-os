/*
SPDX-FileCopyrightText: 2026 Samurai OS contributors
SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

The Samurai taskbar: the windows that are open, drawn in the desktop's own style.

It is a Plasma panel applet on purpose. The desktop surface sits *behind* normal windows,
so a taskbar drawn there would be covered by whatever you maximise; a panel is a layer
above them, which is what a taskbar has to be. Everything visible is ours: no Plasma task
manager widget, no Plasma theme background.

Left click focuses a window (or minimises it when it is already focused), middle click
closes it, right click offers the window's own actions.
*/
import QtQuick
import QtQuick.Layouts
import QtQuick.Controls as Controls
import org.kde.plasma.plasmoid
import org.kde.kirigami as Kirigami

import org.kde.taskmanager as TaskManager
import org.kde.plasma.extras as PlasmaExtras
import org.kde.plasma.plasma5support as P5Support
import org.kde.kwindowsystem

import "shown.js" as Shown
import "pins.js" as Pins
import "../code/tag.js" as Tag

PlasmoidItem {
    id: root

    DesktopPalette { id: pal }

    Layout.fillWidth: true
    Layout.preferredWidth: 0
    Layout.minimumWidth: 0

    preferredRepresentation: fullRepresentation

    readonly property color cSurfaceHi: pal.surfaceHi
    readonly property color cLine: pal.line
    readonly property color cText: pal.text
    readonly property color cDim: pal.dim
    readonly property color cAccent: pal.accent

    // This Plasma's TasksModel has per-attribute filters rather than a single `filter`
    // flag, so ask for every window on every desktop and screen and let the panel decide
    // what fits.
    readonly property string actionsPath: Qt.resolvedUrl("../code/actions.sh").toString().replace(/^file:\/\//, "")

    P5Support.DataSource {
        id: runner
        engine: "executable"
        onNewData: (source, data) => disconnectSource(source)
    }
    function actDetached(args) {
        runner.connectSource("sh -c " + JSON.stringify(
            "setsid sh " + root.actionsPath + " " + args + " </dev/null >/dev/null 2>&1 &"))
    }

    // The start menu: a dialog docked to the bar's edge (StartMenu.qml)
    StartMenu {
        id: startMenu
        onTriggered: (action) => root.actDetached(action)
        onLaunchRequested: (path) => root.actDetached("launch " + JSON.stringify(path))
        pinnedUrls: tasks.launcherList
        onPinToggled: (path) => root.togglePin(Pins.urlFromPath(path))
        pinNames: root.pinNames
        onPinNamesToggled: (on) => { root.pinNames = on; if (root.pinsLoaded) root.saveConfig() }
    }

    // The Super key: Plasma calls activated() on the applet that provides the launcher menu
    // (X-Plasma-Provides in metadata.json), exactly as it does for Kickoff.
    property Item startAnchor: null
    Connections {
        target: Plasmoid
        function onActivated() {
            startMenu.anchorItem = root.startAnchor
            startMenu.toggle()
        }
    }

    TaskManager.TasksModel {
        id: tasks
        filterByVirtualDesktop: false
        filterByScreen: false
        filterByActivity: false
        // one button per window: grouped, two Firefox windows became one button whose
        // click went to the group index and did nothing
        groupMode: TaskManager.TasksModel.GroupDisabled
        // custom order (new windows join on the right, nothing jumps) or by recent activity
        sortMode: root.order === "activity" ? TaskManager.TasksModel.SortLastActivated
                                            : TaskManager.TasksModel.SortManual
        filterNotMinimized: false
        onLauncherListChanged: if (root.pinsLoaded) root.saveConfig()
    }

    // the same windows by recent activity (newest first): what Show Desktop remembers
    TaskManager.TasksModel {
        id: recency
        filterByVirtualDesktop: false
        filterByScreen: false
        filterByActivity: false
        groupMode: TaskManager.TasksModel.GroupDisabled
        sortMode: TaskManager.TasksModel.SortLastActivated
        filterNotMinimized: false
    }

    // ---- what is on screen: exactly one of the Desktop button / a widget tab is lit, or none
    TaskManager.VirtualDesktopInfo { id: desktops }
    TaskManager.TasksModel {
        id: here   // windows on the current virtual desktop
        virtualDesktop: desktops.currentDesktop
        filterByVirtualDesktop: true
        filterByScreen: false
        filterByActivity: false
        groupMode: TaskManager.TasksModel.GroupDisabled
        onDataChanged: Qt.callLater(root.checkWindows)
        onRowsInserted: Qt.callLater(root.checkWindows)
        onRowsRemoved: Qt.callLater(root.checkWindows)
        onModelReset: Qt.callLater(root.checkWindows)
        onLayoutChanged: Qt.callLater(root.checkWindows)
    }
    property bool windowsUp: false
    function checkWindows() {
        const list = []
        for (let i = 0; i < here.count; ++i) {
            const idx = here.index(i, 0)
            list.push({ title: here.data(idx, Qt.DisplayRole),
                        min: here.data(idx, TaskManager.AbstractTasksModel.IsMinimized) === true })
        }
        root.windowsUp = Shown.anyUp(list)
    }
    property string openType: ""   // widget shown full-size, from the desktop's title file
    readonly property string shown: Shown.shown(root.windowsUp, KWindowSystem.showingDesktop, root.openType)
    function readOpen() {
        const xhr = new XMLHttpRequest()
        try {
            xhr.open("GET", "file:///tmp/samurai-desktop-title.json", false)
            xhr.send()
            root.openType = JSON.parse(xhr.responseText).open || ""
        } catch (e) { }
    }
    // event-driven like reqWatch below; the one late read covers a write made while it was arming
    P5Support.DataSource {
        id: openWatch
        engine: "executable"
        function arm() {
            connectSource("sh -c '[ -e /tmp/samurai-desktop-title.json ] || touch /tmp/samurai-desktop-title.json; inotifywait -qq -e close_write -e delete_self -e move_self /tmp/samurai-desktop-title.json' #" + Tag.next())
            openSettle.restart()
        }
        onNewData: (source, data) => {
            disconnectSource(source)
            if (data["exit code"] !== undefined && data["exit code"] !== 0) { openRetry.start(); return }
            arm()
            root.readOpen()
        }
        Component.onCompleted: { arm(); root.readOpen() }
    }
    Timer { id: openSettle; interval: 500; onTriggered: root.readOpen() }
    Timer { id: openRetry; interval: 3000; onTriggered: openWatch.arm() }

    // ---- order setting, kept in ~/.config/samurai/taskbar.json
    property string order: "manual"
    readonly property string stateSh: "sh " + JSON.stringify(decodeURIComponent(
        Qt.resolvedUrl("../code/state.sh").toString().replace(/^file:\/\//, "")))
    readonly property string confPath: "~/.config/samurai/taskbar.json"
    P5Support.DataSource {
        id: orderStore
        engine: "executable"
        onNewData: (source, data) => {
            disconnectSource(source)
            if (source.indexOf(" read ") > 0) {
                try {
                    const c = JSON.parse(data.stdout)
                    if (c.order === "activity" || c.order === "manual") root.order = c.order
                    root.pinNames = c.pinNames === true
                    tasks.launcherList = Pins.normalize(c.pins)
                } catch (e) { /* default: custom order */ }
                root.pinsLoaded = true   // saving before this would wipe the saved pins
            }
        }
    }
    // pinned programs: TasksModel keeps a launcher row for each, so a pin stays when its window
    // closes and the app's windows group onto it; the list is saved next to the order
    property bool pinsLoaded: false
    property bool pinNames: false   // closed pins: icon only (default) or icon and app name
    function saveConfig() {
        orderStore.connectSource(root.stateSh + " write " + root.confPath + " "
            + JSON.stringify(Pins.body("{}", { order: root.order, pins: tasks.launcherList, pinNames: root.pinNames })))
    }
    function isPinned(url) { return Pins.has(tasks.launcherList, url) }
    function pin(url) { url = Pins.clean(url); if (url !== "") tasks.requestAddLauncher(url) }
    function unpin(url) { tasks.requestRemoveLauncher(Pins.clean(url)) }
    function togglePin(url) { if (root.isPinned(url)) root.unpin(url); else root.pin(url) }
    Component.onCompleted: { orderStore.connectSource(root.stateSh + " read " + root.confPath); root.syncProxies(); root.checkWindows() }
    function setOrder(value) {
        root.order = value
        root.saveConfig()
    }
    // ---- desktop widgets that asked for a taskbar entry (widget settings: "Show in the taskbar")
    property var widgetTabs: []
    property var messagingOff: ["telegram"]   // apps switched off in the Messaging widget
    // unread messages over all messengers, for the pinned Messaging button
    DesktopState { id: messagingState; interval: 2000; awake: root.widgetTabs.some(w => w.type === "messaging") }
    readonly property var messengers: messagingState.live && messagingState.messaging ? messagingState.messaging.apps.filter(a => root.messagingOff.indexOf(a.id) < 0) : []
    readonly property int unread: root.messengers.reduce((n, a) => n + (a.unread || 0), 0)
    readonly property bool wantsAttention: root.messengers.some(a => a.attention === true)
    P5Support.DataSource {
        id: widgetStore
        engine: "executable"
        onNewData: (source, data) => {
            disconnectSource(source)
            if (source.indexOf(" read ") < 0) return   // proxy start/stop commands
            try {
                const c = JSON.parse(data.stdout)
                const m = (c.panes || []).find(p => p.type === "messaging")
                root.messagingOff = m && m.settings && m.settings.off !== undefined ? m.settings.off : ["telegram"]
                root.widgetTabs = (c.panes || []).filter(p => p.settings && p.settings.taskbar === true)
                    .map(p => ({ type: p.type, title: p.title || p.type }))
            } catch (e) { root.widgetTabs = [] }
        }
    }
    // dashboard.json (which widgets want a taskbar entry): read on start and whenever it is rewritten
    // (inotifywait sleeps in the kernel); it was re-read every 2.5 s.
    function readWidgets() { widgetStore.connectSource(root.stateSh + " read ~/.config/samurai/dashboard.json #" + Tag.next()) }
    P5Support.DataSource {
        id: dashWatch
        engine: "executable"
        function arm() {
            connectSource("sh -c 'c=${XDG_CONFIG_HOME:-$HOME/.config}; mkdir -p \"$c/samurai\"; inotifywait -qq -e close_write -e moved_to --include \".*/dashboard\\.json$\" \"$c/samurai\"' #" + Tag.next())
        }
        onNewData: (source, data) => {
            disconnectSource(source)
            if (data["exit code"] !== undefined && data["exit code"] !== 0) { dashRetry.start(); return }
            arm()
            root.readWidgets()
        }
        Component.onCompleted: { arm(); root.readWidgets() }
    }
    Timer { id: dashRetry; interval: 5000; onTriggered: dashWatch.arm() }
    ThemeWatch { }
    // ---- proxy windows: one tiny window per flagged widget, so Alt+Tab can reach it
    readonly property string proxyQml: decodeURIComponent(
        Qt.resolvedUrl("../code/widget-proxy.qml").toString().replace(/^file:\/\//, ""))
    property var proxyTypes: []
    function syncProxies() {
        const want = ["desktop"]   // one Alt+Tab entry for the whole desktop
        want.forEach(t => {
            if (root.proxyTypes.indexOf(t) >= 0) return
            const title = t === "desktop" ? "Samurai Desktop" : root.widgetTabs.find(w => w.type === t).title
            // pgrep first: a proxy that is already running (shell restart) is kept
            runner.connectSource("sh -c " + JSON.stringify("pgrep -f '^qml6 .*widget-proxy.qml.*--pane " + t + "' >/dev/null || QML_XHR_ALLOW_FILE_READ=1 setsid qml6 "
                + JSON.stringify(root.proxyQml) + " -- --pane " + t + " --title " + JSON.stringify(title) + " >/dev/null 2>&1 &") + " #p" + Tag.next())
        })
        root.proxyTypes.filter(t => want.indexOf(t) < 0).forEach(t =>
            runner.connectSource("sh -c " + JSON.stringify("pkill -f 'widget-proxy.qml.*--pane " + t + "'") + " #k" + Tag.next()))
        root.proxyTypes = want
    }
    onWidgetTabsChanged: root.syncProxies()
    property string lastProxyRequest: ""
    function checkProxyRequest() {
        const xhr = new XMLHttpRequest()
            try { xhr.open("GET", "file:///tmp/samurai-taskbar-request.json", false); xhr.send() } catch (e) { return }
            const body = (xhr.responseText || "").trim()
            if (body === "" || body === root.lastProxyRequest) return
            root.lastProxyRequest = body
            try {
                const r = JSON.parse(body)
                if (Math.abs(Date.now() - r.at) < 4000) {
                    if (r.pane === "desktop") { if (windowRows().some(w => !w.min)) root.toggleDesktop() }
                    else if (root.widgetTabs.some(t => t.type === r.pane)) root.openWidget(r.pane)
                }
            } catch (e) { }
    }
    // Event-driven: one inotifywait sleeps in the kernel until the file is written, so nothing
    // polls. If inotifywait is missing or fails at once, retry slowly instead of spinning.
    P5Support.DataSource {
        id: reqWatch
        engine: "executable"
        property double armedAt: 0
        function arm() {
            armedAt = Date.now()
            connectSource("sh -c '[ -e /tmp/samurai-taskbar-request.json ] || touch /tmp/samurai-taskbar-request.json; inotifywait -qq -e close_write -e delete_self -e move_self /tmp/samurai-taskbar-request.json' #" + Tag.next())
        }
        onNewData: (source, data) => {
            disconnectSource(source)
            root.checkProxyRequest()
            // inotifywait exits 0 on an event; anything else means it could not run: retry slowly
            if (data["exit code"] !== undefined && data["exit code"] !== 0) { reqRetry.start(); return }
            arm()
            root.checkProxyRequest()
        }
        Component.onCompleted: arm()
    }
    Timer { id: reqRetry; interval: 3000; onTriggered: reqWatch.arm() }
    // Open a widget expanded: show the desktop first (windows out of the way), then ask the desktop.
    function openWidget(type) {
        if (windowRows().some(r => !r.min)) root.toggleDesktop()
        orderStore.connectSource(root.stateSh + " append /tmp/samurai-desktop-request.json "
            + JSON.stringify(JSON.stringify({ action: "show", pane: type, at: "@now@" })))
    }
    // the Desktop button: every window minimised and no widget left full-size. Only when you are
    // already there does it bring the windows back.
    function goHome() {
        const windowsUp = windowRows().some(r => !r.min)
        root.readOpen()
        const enlarged = root.openType !== ""
        if (windowsUp || !enlarged) root.toggleDesktop()
        if (enlarged)
            orderStore.connectSource(root.stateSh + " append /tmp/samurai-desktop-request.json "
                + JSON.stringify(JSON.stringify({ action: "home", at: "@now@" })))
    }
    property int menuRow: -1
    property string menuUrl: ""        // launcher URL of the button the menu is open on
    property bool menuRunning: false
    PlasmaExtras.Menu {
        id: taskMenu
        PlasmaExtras.MenuItem { text: "Move left";  icon: "go-previous"; enabled: root.order === "manual" && root.menuRow > 0
                                onClicked: tasks.move(root.menuRow, root.menuRow - 1) }
        PlasmaExtras.MenuItem { text: "Move right"; icon: "go-next";     enabled: root.order === "manual" && root.menuRow >= 0 && root.menuRow < tasks.count - 1
                                onClicked: tasks.move(root.menuRow, root.menuRow + 1) }
        PlasmaExtras.MenuItem { separator: true }
        PlasmaExtras.MenuItem { text: root.isPinned(root.menuUrl) ? "Unpin from taskbar" : "Pin to taskbar"
                                icon: root.isPinned(root.menuUrl) ? "window-unpin" : "window-pin"
                                visible: root.menuUrl !== ""
                                onClicked: root.togglePin(root.menuUrl) }
        PlasmaExtras.MenuItem { separator: true; visible: root.menuUrl !== "" }
        PlasmaExtras.MenuItem { text: (root.order === "manual" ? "\u2713 " : "   ") + "Keep my order (new windows on the right)"
                                onClicked: root.setOrder("manual") }
        PlasmaExtras.MenuItem { text: (root.order === "activity" ? "\u2713 " : "   ") + "Order by recent activity"
                                onClicked: root.setOrder("activity") }
        PlasmaExtras.MenuItem { separator: true }
        PlasmaExtras.MenuItem { text: "Close"; icon: "window-close"; visible: root.menuRunning
                                onClicked: if (root.menuRow >= 0) tasks.requestClose(tasks.index(root.menuRow, 0)) }
    }

    // Show/restore the desktop ourselves instead of KWin's toggle: that one brings every
    // window back in whatever order it likes. Here the windows that were up are remembered
    // in activation order (newest first) and brought back oldest first, so the stacking and
    // the focused window come out as they were.
    property var stashedWins: []
    function windowRows() {
        const rows = []
        for (let i = 0; i < recency.count; ++i) {
            const idx = recency.index(i, 0)
            if (Shown.isProxy(recency.data(idx, Qt.DisplayRole))) continue
            rows.push({ i: i, id: recency.data(idx, TaskManager.AbstractTasksModel.WinIdList),
                        min: recency.data(idx, TaskManager.AbstractTasksModel.IsMinimized) === true })
        }
        return rows
    }
    function toggleDesktop() {
        const rows = windowRows()
        const up = rows.filter(r => !r.min)
        if (up.length > 0) {
            // model order is most recently active first
            stashedWins = up.map(r => String(r.id))
            up.forEach(r => recency.requestToggleMinimized(recency.index(r.i, 0)))
            return
        }
        const want = stashedWins.slice().reverse()   // oldest first, the focused one last
        stashedWins = []
        want.forEach(id => {
            const cur = windowRows().find(r => String(r.id) === id)
            if (cur) {
                recency.requestActivate(recency.index(cur.i, 0))
            }
        })
    }

    fullRepresentation: Item {
        id: bar

        RowLayout {
            anchors.fill: parent
            anchors.leftMargin: Kirigami.Units.smallSpacing
            anchors.rightMargin: Kirigami.Units.smallSpacing
            spacing: Kirigami.Units.smallSpacing

            // ---- start: the Samurai mark opens the start menu
            Rectangle {
                id: startButton
                Component.onCompleted: root.startAnchor = startButton
                Layout.preferredWidth: pal.gb(40)
                Layout.preferredHeight: pal.gb(34)
                Layout.alignment: Qt.AlignVCenter
                radius: pal.r(8)
                color: startMouse.containsMouse ? root.cSurfaceHi : pal.surface
                border.width: 1
                border.color: startMouse.containsMouse ? root.cAccent : pal.line

                // the Samurai mark: a hexagon with an S; on hover the S fills from the middle
                // outwards with the accent orange, like water filling a river bed
                StartMark {
                    anchors.centerIn: parent
                    width: pal.gb(30)
                    height: pal.gb(30)
                    accent: root.cAccent
                    ink: pal.text
                    fill: startMouse.containsMouse ? 1 : 0
                    Behavior on fill { NumberAnimation { duration: 600; easing.type: Easing.OutCubic } }
                }
                MouseArea {
                    id: startMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    // It used to say "Show the desktop" and activate the first window.
                    onClicked: { startMenu.anchorItem = startButton; startMenu.toggle() }
                }
            }

            // ---- the open windows
            ListView {
                id: list
                Layout.fillWidth: true
                Layout.fillHeight: true
                orientation: ListView.Horizontal
                spacing: 4
                clip: true
                model: tasks
                // a ListView is a Flickable: a drag on a button used to pan the whole row ("grabbing
                // one grabs them all"). Dragging is for reordering; the wheel scrolls an overflowing row.
                interactive: false
                boundsBehavior: Flickable.StopAtBounds
                WheelHandler {
                    acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
                    onWheel: (event) => {
                        const d = event.angleDelta.y !== 0 ? event.angleDelta.y : event.angleDelta.x
                        list.contentX = Math.max(0, Math.min(Math.max(0, list.contentWidth - list.width), list.contentX - d))
                    }
                }
                move: Transition { NumberAnimation { properties: "x"; duration: 160; easing.type: Easing.OutCubic } }
                moveDisplaced: Transition { NumberAnimation { properties: "x"; duration: 160; easing.type: Easing.OutCubic } }

                delegate: Rectangle {
                    id: button

                    readonly property bool hot: hover.containsMouse
                    // one highlight on the whole bar: an app entry only while app windows are what is in front
                    readonly property bool activeWindow: Shown.windowLit(model.IsActive === true,
                                                                         model.IsMinimized === true, root.shown)
                    readonly property bool minimized: model.IsMinimized === true
                    // a pinned program with no window open: a launcher row (click starts it)
                    readonly property bool running: model.IsWindow === true
                    readonly property string launcherUrl: Pins.appUrl(model.LauncherUrlWithoutIcon, model.AppId)
                    readonly property bool named: button.running || root.pinNames
                    readonly property bool pinned: root.isPinned(button.launcherUrl)

                    readonly property bool proxyWin: String(model.display).indexOf("\u2063") >= 0
                    visible: !proxyWin
                    width: proxyWin ? 0 : button.running ? 180
                           : root.pinNames ? Math.min(180, pal.gb(16) + 22 + label.implicitWidth) : pal.gb(44)   // fixed: a title that changes (a chat flashing a new message) must not resize the row
                    height: pal.gb(34)
                    anchors.verticalCenter: parent ? parent.verticalCenter : undefined
                    radius: pal.r(8)
                    color: button.activeWindow ? pal.alpha(pal.accent, 0.20)
                         : button.hot ? root.cSurfaceHi : pal.surface
                    border.width: 1
                    border.color: button.activeWindow ? root.cAccent : (button.hot ? root.cLine : pal.line)
                    // a pin with nothing open is drawn dashed-dim: icon only, no title, faded
                    opacity: hover.dragging ? 0.9 : (button.running ? 1 : 0.75)
                    z: hover.dragging ? 10 : 0
                    // The held button is glued to the pointer: its shift is whatever is left between where
                    // the pointer says it is and where the list laid it out, so reordering underneath it
                    // (and the animations that move it) never makes it lag or jump.
                    readonly property real dragShift: hover.pointerX - hover.grabX - button.x
                    transform: Translate {
                        x: hover.dragging ? button.dragShift : 0
                        Behavior on x { enabled: !hover.dragging; NumberAnimation { duration: 160; easing.type: Easing.OutCubic } }
                    }

                    RowLayout {
                        anchors.fill: parent
                        anchors.leftMargin: 8
                        anchors.rightMargin: 8
                        spacing: 6
                        Kirigami.Icon {
                            implicitWidth: pal.gb(16)
                            implicitHeight: pal.gb(16)
                            source: model.decoration || "application-x-executable"
                            Layout.alignment: button.named ? 0 : Qt.AlignHCenter
                            opacity: button.minimized && !button.activeWindow ? 0.55 : 1
                        }
                        Controls.Label {
                            id: label
                            visible: button.named
                            Layout.fillWidth: true
                            // closed: the program's name, not the last window's title
                            text: button.running ? model.display : (model.AppName || model.display)
                            color: button.activeWindow ? root.cText : root.cDim
                            font.pixelSize: pal.fb(11)
                            font.bold: button.activeWindow
                            elide: Text.ElideRight
                        }
                        Controls.Label {
                            visible: button.hot && button.running
                            text: "\u2715"
                            color: root.cDim
                            font.pixelSize: pal.fb(9)
                            MouseArea {
                                anchors.fill: parent
                                anchors.margins: -5
                                onClicked: tasks.requestClose(tasks.index(index, 0))
                            }
                        }
                    }

                    Rectangle {
                        // focus underline, the only decoration an active window gets
                        anchors.horizontalCenter: parent.horizontalCenter
                        anchors.bottom: parent.bottom
                        anchors.bottomMargin: 2
                        width: button.activeWindow ? parent.width - 20 : 0
                        height: 2
                        radius: 1
                        color: root.cAccent
                        visible: width > 0
                    }

                    MouseArea {
                        id: hover
                        anchors.fill: parent
                        hoverEnabled: true
                        acceptedButtons: Qt.LeftButton | Qt.MiddleButton | Qt.RightButton
                        property real pressX: 0
                        property real grabX: 0
                        property real pointerX: 0      // pointer in the list's content coordinates
                        property bool dragging: false
                        preventStealing: true
                        onPressed: (mouse) => { pressX = mouse.x; grabX = mouse.x; dragging = false }
                        // drag a button along the bar to reorder (custom order only). It follows the pointer
                        // every frame; a neighbour gives way as soon as the held button's centre passes
                        // the neighbour's centre.
                        onPositionChanged: (mouse) => {
                            if (!pressed || root.order !== "manual") return
                            if (!dragging && Math.abs(mouse.x - pressX) < 6) return
                            dragging = true
                            pointerX = hover.mapToItem(list.contentItem, mouse.x, 0).x
                            for (let guard = 0; guard < 3; guard++) {
                                const centre = pointerX - grabX + button.width / 2
                                const right = index < tasks.count - 1 ? list.itemAtIndex(index + 1) : null
                                const left = index > 0 ? list.itemAtIndex(index - 1) : null
                                if (right && centre > right.x + right.width / 2) tasks.move(index, index + 1)
                                else if (left && centre < left.x + left.width / 2) tasks.move(index, index - 1)
                                else break
                            }
                        }
                        onReleased: Qt.callLater(() => { hover.dragging = false })
                        // TasksModel takes QModelIndex, not a row number: passing the
                        // row silently did nothing, which is why clicking a window button
                        // never minimised or closed anything.
                        onClicked: (mouse) => {
                            if (dragging) return
                            if (mouse.button === Qt.RightButton) {
                                root.menuRow = index
                                root.menuUrl = button.launcherUrl
                                root.menuRunning = button.running
                                taskMenu.visualParent = button
                                taskMenu.openRelative()
                            } else if (!button.running) {
                                tasks.requestNewInstance(tasks.index(index, 0))   // pinned, not open: start it
                            } else if (mouse.button === Qt.MiddleButton) {
                                tasks.requestClose(tasks.index(index, 0))
                            } else if (button.activeWindow && !button.minimized) {
                                tasks.requestToggleMinimized(tasks.index(index, 0))
                            } else {
                                tasks.requestActivate(tasks.index(index, 0))
                            }
                        }
                    }
                }
            }

            Controls.Label {
                visible: list.count === 0
                Layout.fillWidth: true
                text: "no windows open"
                color: pal.faint
                font.pixelSize: pal.fb(10)
                horizontalAlignment: Text.AlignHCenter
            }

            // ---- widgets pinned to the taskbar: open the widget expanded
            Repeater {
                model: root.widgetTabs
                delegate: Rectangle {
                    id: wtab
                    required property var modelData
                    readonly property bool lit: root.shown === wtab.modelData.type
                    // sized to its label: padding + marker + gap + text + padding. Only Messaging
                    // reserves the badge slot at its right end (empty at zero: no width jump).
                    readonly property bool hasBadge: wtab.modelData.type === "messaging"
                    readonly property real badgeSlot: wtab.hasBadge ? pal.gb(30) : 0
                    Layout.preferredWidth: pal.gb(10) + pal.gb(6) + 6 + wtabLabel.implicitWidth + pal.gb(10) + wtab.badgeSlot
                    Layout.preferredHeight: pal.gb(34)
                    Layout.alignment: Qt.AlignVCenter
                    radius: pal.r(8)
                    color: wtab.lit ? pal.alpha(pal.accent, wm.containsMouse ? 0.28 : 0.20)
                         : wm.containsMouse ? root.cSurfaceHi : pal.surface
                    border.width: 1
                    border.color: wtab.lit || wm.containsMouse ? root.cAccent : pal.line
                    RowLayout {
                        anchors.left: parent.left
                        anchors.leftMargin: pal.gb(10)
                        anchors.verticalCenter: parent.verticalCenter
                        spacing: 6
                        Rectangle { width: pal.gb(6); height: pal.gb(6); radius: pal.r(3); color: root.cAccent }
                        Controls.Label {
                            id: wtabLabel
                            text: wtab.modelData.title
                            color: root.cText
                            font.pixelSize: pal.fb(11)
                            font.bold: wtab.lit
                        }
                    }
                    // unread badge: a filled cutout at the right end, button height less a small
                    // inset; square corners in square mode, rounded in rounded mode
                    Rectangle {
                        id: unreadBadge
                        visible: wtab.hasBadge && (root.unread > 0 || root.wantsAttention)
                        anchors.right: parent.right
                        anchors.top: parent.top
                        anchors.bottom: parent.bottom
                        anchors.margins: pal.gb(3)
                        width: wtab.badgeSlot - pal.gb(3)
                        radius: pal.r(5)
                        color: root.cAccent
                        Controls.Label {
                            id: unreadText
                            anchors.centerIn: parent
                            text: root.unread > 99 ? "99+" : root.unread > 0 ? String(root.unread) : "\u2022"
                            color: pal.textOnAccent
                            font.pixelSize: pal.fb(11)
                            font.bold: true
                        }
                    }
                    MouseArea {
                        id: wm
                        anchors.fill: parent
                        hoverEnabled: true
                        onClicked: root.openWidget(wtab.modelData.type)
                    }
                }
            }

            // ---- back to the desktop: same toggle as Meta+D, labelled and with an icon
            Rectangle {
                readonly property bool lit: root.shown === "desktop"
                id: homeButton
                Layout.preferredWidth: sdRow.implicitWidth + pal.gb(22)
                Layout.preferredHeight: pal.gb(34)
                Layout.alignment: Qt.AlignVCenter
                radius: pal.r(8)
                color: showDesktopMouse.pressed ? pal.alpha(pal.accent, 0.40)
                     : homeButton.lit ? pal.alpha(pal.accent, showDesktopMouse.containsMouse ? 0.28 : 0.20)
                     : showDesktopMouse.containsMouse ? root.cSurfaceHi : pal.surface
                border.width: 1
                border.color: homeButton.lit || showDesktopMouse.containsMouse ? root.cAccent : pal.line
                RowLayout {
                    id: sdRow
                    anchors.centerIn: parent
                    spacing: 7
                    Kirigami.Icon {
                        implicitWidth: pal.gb(16)
                        implicitHeight: pal.gb(16)
                        source: "user-desktop"
                        isMask: true
                        color: root.cText
                    }
                    Controls.Label {
                        text: "Desktop"
                        color: root.cText
                        font.pixelSize: pal.fb(12)
                        font.bold: true
                    }
                }
                MouseArea {
                    id: showDesktopMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    onClicked: root.goHome()
                }
            }
        }
    }
}
