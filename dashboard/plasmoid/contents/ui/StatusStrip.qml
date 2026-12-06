/*
SPDX-FileCopyrightText: 2026 Samurai OS contributors
SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

The status strip that runs across the top of the Samurai desktop.

It carries what a panel carries -- launcher, sound, battery, clock, session -- and
deliberately does *not* repeat the machine figures: those live in the Monitor widget,
where there is room to show them properly.

Two blocks, one at each end, with empty space between them. Everything visible is drawn
here; no Plasma widget is used.
*/
import QtQuick
import QtQuick.Controls
import QtQuick.Controls as Controls
import QtQuick.Layouts
import org.kde.kirigami as Kirigami
import org.kde.plasma.plasma5support as P5Support
import org.kde.plasma.extras as PlasmaExtras

Rectangle {
    id: root

    DesktopPalette { id: pal }

    property string hostName: "samurai"
    property int vol: -1
    property int cpuPct: -1
    property int memPct: -1
    property bool muted: false
    property int battery: -1
    property string batteryState: ""
    property bool editMode: false
    property bool canHibernate: false

    signal editToggled()
    signal addRequested(string paneType)
    signal disableRequested()
    signal clockRequested()

    readonly property color cSurfaceHi: pal.surfaceHi
    readonly property color cLine: pal.line
    readonly property color cText: pal.text
    readonly property color cDim: pal.dim
    readonly property color cAccent: pal.accent

    color: pal.surface

    // A panel sizes an applet to its content unless the applet claims the bar. Claiming
    // the screen width is what makes the strip run edge to edge with its blocks at the
    // two ends and empty space between them.
    implicitHeight: 46

    Rectangle {
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        height: 1
        color: pal.dark ? Qt.rgba(1, 1, 1, 0.06) : Qt.rgba(0, 0, 0, 0.05)
    }
    Rectangle {
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        height: 1
        color: pal.line
    }

    readonly property string actionsPath: Qt.resolvedUrl("../code/actions.sh").toString().replace(/^file:\/\//, "")
    readonly property string statusPath: Qt.resolvedUrl("../code/status.sh").toString().replace(/^file:\/\//, "")

    P5Support.DataSource {
        id: runner
        engine: "executable"
        onNewData: (source, data) => disconnectSource(source)  // one-shot: a source left connected never runs the same command again
    }

    DesktopState {
        id: daemon
        interval: 2000
        onSnapshotChanged: {
            const m = daemon.metrics
            if (!m || !daemon.live)
                return
            root.cpuPct = m.cpu
            root.memPct = m.mem_total_mib > 0 ? Math.round(100 * m.mem_used_mib / m.mem_total_mib) : 0
            root.vol = m.volume === null ? -1 : m.volume
            root.muted = m.muted
            root.battery = m.battery === null ? -1 : m.battery
            root.batteryState = m.battery_status || ""
        }
    }

    P5Support.DataSource {
        id: sampler
        engine: "executable"
        interval: 3000
        // only when samurai-desktopd is not publishing (see DesktopState.qml)
        connectedSources: daemon.settled && !daemon.live ? ["sh " + JSON.stringify(root.statusPath)] : []
        onNewData: (source, data) => {
            const lines = (data["stdout"] || "").split("\n")
            for (let i = 0; i < lines.length; i++) {
                const line = lines[i].trim()
                const sp = line.indexOf(" ")
                if (sp < 0)
                    continue
                const key = line.slice(0, sp)
                const value = line.slice(sp + 1).trim()
                const parts = value.split(/\s+/)
                if (key === "cpu") {
                    root.cpuPct = parseInt(parts[0]) || 0
                } else if (key === "mem_pct") {
                    root.memPct = parseInt(parts[0]) || 0
                } else if (key === "vol") {
                    if (parts[0] === "muted") {
                        root.muted = true
                        root.vol = parseInt(parts[1]) || 0
                    } else if (parts[0] === "na" || parts[0] === "") {
                        root.vol = -1
                        root.muted = false
                    } else {
                        root.muted = false
                        root.vol = parseInt(parts[0]) || 0
                    }
                } else if (key === "battery") {
                    root.battery = parts[0] === "na" ? -1 : (parseInt(parts[0]) || -1)
                    root.batteryState = parts[1] || ""
                }
            }
        }
    }

    P5Support.DataSource {
        id: hibernateProbe
        engine: "executable"
        connectedSources: ["sh " + JSON.stringify(root.actionsPath) + " can-hibernate"]
        onNewData: (source, data) => {
            root.canHibernate = (data["stdout"] || "").trim() === "yes"
            disconnectSource(source)
        }
    }

    function act(args) {
        runner.connectSource("sh " + JSON.stringify(root.actionsPath) + " " + args)
    }
    function actDetached(args) {
        runner.connectSource("sh -c " + JSON.stringify(
            "setsid sh " + root.actionsPath + " " + args + " </dev/null >/dev/null 2>&1 &"))
    }

    // ------------------------------------------------------------------- left
    Rectangle {
        id: identity
        anchors.left: parent.left
        anchors.leftMargin: Kirigami.Units.largeSpacing
        anchors.verticalCenter: parent.verticalCenter
        width: identityRow.implicitWidth + 20
        height: 34
        radius: 9
        color: identityMouse.containsMouse ? root.cSurfaceHi : "transparent"
        border.width: 1
        border.color: identityMouse.containsMouse ? root.cLine : pal.line

        RowLayout {
            id: identityRow
            anchors.centerIn: parent
            spacing: 9

            Rectangle {
                width: 22
                height: 22
                radius: 6
                color: root.cAccent
                Controls.Label {
                    anchors.centerIn: parent
                    text: "S"
                    color: pal.textOnAccent
                    font.pixelSize: 13
                    font.bold: true
                }
            }
            ColumnLayout {
                spacing: 0
                Controls.Label {
                    text: "SAMURAI"
                    color: root.cText
                    font.pixelSize: 11
                    font.weight: Font.DemiBold
                    font.letterSpacing: 1.6
                }
                Controls.Label {
                    text: root.hostName
                    color: root.cDim
                    font.pixelSize: 8
                }
            }

            // The loads belong to the identity, not beside it: one widget that says who
            // this machine is and what it is doing, which is the whole point of the mark.
            Rectangle {
                implicitWidth: 1
                implicitHeight: 20
                color: pal.line
            }

            RowLayout {
                spacing: 10
                ColumnLayout {
                    spacing: -1
                    Controls.Label {
                        text: "CPU"
                        color: root.cDim
                        font.pixelSize: 7
                        font.letterSpacing: 0.8
                    }
                    Controls.Label {
                        text: root.cpuPct < 0 ? "—" : root.cpuPct + "%"
                        color: root.cpuPct >= 85 ? root.cAccent : root.cText
                        font.pixelSize: 11
                        font.bold: true
                    }
                }
                ColumnLayout {
                    spacing: -1
                    Controls.Label {
                        text: "MEM"
                        color: root.cDim
                        font.pixelSize: 7
                        font.letterSpacing: 0.8
                    }
                    Controls.Label {
                        text: root.memPct < 0 ? "—" : root.memPct + "%"
                        color: root.memPct >= 90 ? root.cAccent : root.cText
                        font.pixelSize: 11
                        font.bold: true
                    }
                }
            }
        }

        MouseArea {
            id: identityMouse
            anchors.fill: parent
            hoverEnabled: true
            Controls.ToolTip.visible: containsMouse
            Controls.ToolTip.text: "Search and launch — KRunner"
            onClicked: root.actDetached("launcher")
        }
    }

    // ------------------------------------------------------------------ right
    RowLayout {
        id: rightCluster
        anchors.right: parent.right
        anchors.rightMargin: Kirigami.Units.largeSpacing
        anchors.verticalCenter: parent.verticalCenter
        spacing: 6

        // sound: click mutes, wheel adjusts, right click opens the mixer
        Rectangle {
            implicitWidth: soundRow.implicitWidth + 20
            implicitHeight: 34
            radius: 9
            color: soundMouse.containsMouse ? root.cSurfaceHi : "transparent"
            border.width: 1
            border.color: pal.line

            RowLayout {
                id: soundRow
                anchors.centerIn: parent
                spacing: 6
                Kirigami.Icon {
                    implicitWidth: 14
                    implicitHeight: 14
                    source: root.muted || root.vol === 0 ? "audio-volume-muted"
                          : root.vol < 45 ? "audio-volume-low" : "audio-volume-high"
                    color: root.muted ? root.cDim : root.cText
                }
                Controls.Label {
                    text: root.vol < 0 ? "—" : (root.muted ? "muted" : root.vol + "%")
                    color: root.muted ? root.cDim : root.cText
                    font.pixelSize: 12
                    font.bold: true
                }
            }
            MouseArea {
                id: soundMouse
                anchors.fill: parent
                hoverEnabled: true
                acceptedButtons: Qt.LeftButton | Qt.RightButton
                onClicked: (mouse) => {
                    if (mouse.button === Qt.RightButton)
                        root.actDetached("kcm kcm_pulseaudio")
                    else
                        root.act("volume mute")
                }
                onWheel: (wheel) => root.act("volume " + (wheel.angleDelta.y > 0 ? "up" : "down"))
            }
        }

        Rectangle {
            visible: root.battery >= 0
            implicitWidth: batteryRow.implicitWidth + 20
            implicitHeight: 34
            radius: 9
            color: root.battery <= 15 && root.batteryState !== "Charging"
                   ? pal.alpha(pal.negative, 0.18) : "transparent"
            border.width: 1
            border.color: root.battery <= 15 && root.batteryState !== "Charging"
                          ? pal.alpha(pal.negative, 0.5) : pal.line

            RowLayout {
                id: batteryRow
                anchors.centerIn: parent
                spacing: 6
                Controls.Label {
                    text: root.batteryState === "Charging" ? "CHG"
                        : root.batteryState === "Full" ? "FULL" : "BAT"
                    color: root.cDim
                    font.pixelSize: 8
                    font.letterSpacing: 0.6
                }
                Controls.Label {
                    text: root.battery + "%"
                    color: root.battery <= 15 && root.batteryState !== "Charging" ? root.cAccent : root.cText
                    font.pixelSize: 12
                    font.bold: true
                }
            }
        }

        // clock: opens the calendar widget
        Rectangle {
            implicitWidth: clockCol.implicitWidth + 20
            implicitHeight: 34
            radius: 9
            color: clockMouse.containsMouse ? root.cSurfaceHi : "transparent"
            border.width: 1
            border.color: pal.line

            ColumnLayout {
                id: clockCol
                anchors.centerIn: parent
                spacing: -3
                Controls.Label {
                    text: Qt.formatTime(clockTimer.now, "HH:mm")
                    color: root.cText
                    font.pixelSize: 13
                    font.bold: true
                }
                Controls.Label {
                    text: Qt.formatDate(clockTimer.now, "ddd d MMM")
                    color: root.cDim
                    font.pixelSize: 9
                }
            }
            MouseArea {
                id: clockMouse
                anchors.fill: parent
                hoverEnabled: true
                onClicked: root.clockRequested()
            }
            Timer {
                id: clockTimer
                property var now: new Date()
                interval: 1000
                running: true
                repeat: true
                onTriggered: now = new Date()
            }
        }

        // The three action buttons are drawn here, not as ToolButtons: inside a panel
        // the Qt palette resolves to black, so stock buttons were black glyphs on the dark
        // bar -- present, clickable, and invisible.
        StripButton {
            id: addButton
            glyph: "list-add"
            tip: "Add a widget"
            onActivated: addMenu.openRelative()
        }
        StripButton {
            id: arrangeButton
            glyph: "configure"
            tip: "Arrange widgets"
            onActivated: root.editToggled()
        }
        StripButton {
            id: settingsButton
            glyph: "application-menu"
            tip: "Settings and system"
            onActivated: systemMenu.openRelative()
        }
        StripButton {
            id: powerButton
            glyph: "system-shutdown"
            tip: "Lock, sleep, log out, restart, shut down"
            accentHover: true
            onActivated: powerMenu.openRelative()
        }
    }

    component StripButton: Rectangle {
        id: sb
        property string glyph
        property string tip
        property bool accentHover: false
        signal activated()
        implicitWidth: 34
        implicitHeight: 34
        radius: 9
        color: sbMouse.pressed ? pal.alpha(pal.accent, 0.30)
             : sbMouse.containsMouse ? (sb.accentHover ? pal.alpha(pal.accent, 0.20) : root.cSurfaceHi)
             : "transparent"
        border.width: 1
        border.color: sbMouse.containsMouse ? (sb.accentHover ? root.cAccent : root.cLine) : pal.line
        Kirigami.Icon {
            anchors.centerIn: parent
            implicitWidth: 16
            implicitHeight: 16
            source: sb.glyph
            isMask: true
            color: sbMouse.containsMouse && sb.accentHover ? root.cAccent : root.cText
        }
        MouseArea {
            id: sbMouse
            anchors.fill: parent
            hoverEnabled: true
            onClicked: sb.activated()
        }
        Controls.ToolTip.visible: sbMouse.containsMouse
        Controls.ToolTip.text: sb.tip
    }

    // Menus are native Plasma menus (QMenu windows). A QtQuick Menu inside a 46px panel
    // is clipped to the panel's own window and never shows.
    PlasmaExtras.Menu {
        id: addMenu
        visualParent: addButton
        placement: PlasmaExtras.Menu.BottomPosedLeftAlignedPopup
        PlasmaExtras.MenuItem { text: "Search";    icon: "edit-find";                onClicked: root.addRequested("search") }
        PlasmaExtras.MenuItem { text: "Monitor";   icon: "utilities-system-monitor"; onClicked: root.addRequested("monitor") }
        PlasmaExtras.MenuItem { text: "Console";   icon: "utilities-terminal";       onClicked: root.addRequested("console") }
        PlasmaExtras.MenuItem { text: "Services";  icon: "system-run";               onClicked: root.addRequested("services") }
        PlasmaExtras.MenuItem { text: "Logs";      icon: "text-x-generic";           onClicked: root.addRequested("logs") }
        PlasmaExtras.MenuItem { text: "SSH hosts"; icon: "network-server";           onClicked: root.addRequested("ssh") }
        PlasmaExtras.MenuItem { text: "Media";     icon: "multimedia-player";        onClicked: root.addRequested("media") }
        PlasmaExtras.MenuItem { text: "Clock";     icon: "clock";                    onClicked: root.addRequested("clock") }
        PlasmaExtras.MenuItem { text: "Shortcuts"; icon: "view-grid";                onClicked: root.addRequested("shortcuts") }
        PlasmaExtras.MenuItem { text: "Gaming";    icon: "input-gaming";             onClicked: root.addRequested("gaming") }
        PlasmaExtras.MenuItem { text: "Sandbox";   icon: "security-high";            onClicked: root.addRequested("sandbox") }
        PlasmaExtras.MenuItem { text: "Messaging"; icon: "dialog-messages";          onClicked: root.addRequested("messaging") }
        PlasmaExtras.MenuItem { separator: true }
        PlasmaExtras.MenuItem { text: "All widgets…"; icon: "list-add";              onClicked: root.addRequested("*") }
    }

    PlasmaExtras.Menu {
        id: systemMenu
        visualParent: settingsButton
        placement: PlasmaExtras.Menu.BottomPosedLeftAlignedPopup
        PlasmaExtras.MenuItem { text: "Network";   icon: "network-wireless";   onClicked: root.actDetached("kcm kcm_networkmanagement") }
        PlasmaExtras.MenuItem { text: "Bluetooth"; icon: "preferences-system-bluetooth"; onClicked: root.actDetached("kcm kcm_bluetooth") }
        PlasmaExtras.MenuItem { text: "Sound";     icon: "audio-volume-high";  onClicked: root.actDetached("kcm kcm_pulseaudio") }
        PlasmaExtras.MenuItem { text: "Displays";  icon: "video-display";      onClicked: root.actDetached("kcm kcm_kscreen") }
        PlasmaExtras.MenuItem { separator: true }
        PlasmaExtras.MenuItem { text: "Samurai update"; icon: "system-software-update"; onClicked: root.actDetached("update") }
        PlasmaExtras.MenuItem { text: "Samurai Toolbox"; icon: "applications-system"; onClicked: root.actDetached("toolbox") }
        PlasmaExtras.MenuItem { text: "System settings"; icon: "preferences-system"; onClicked: root.actDetached("kcm kcm_landingpage") }
        PlasmaExtras.MenuItem { separator: true }
        PlasmaExtras.MenuItem { text: "Leave the Samurai desktop"; icon: "go-home"; onClicked: root.disableRequested() }
    }

    PlasmaExtras.Menu {
        id: powerMenu
        visualParent: powerButton
        placement: PlasmaExtras.Menu.BottomPosedLeftAlignedPopup
        PlasmaExtras.MenuItem { text: "Lock screen"; icon: "system-lock-screen"; onClicked: root.actDetached("lock") }
        PlasmaExtras.MenuItem { text: "Sleep";       icon: "system-suspend";     onClicked: root.actDetached("suspend") }
        PlasmaExtras.MenuItem { text: "Hibernate";   icon: "system-suspend-hibernate"; visible: root.canHibernate; onClicked: root.actDetached("hibernate") }
        PlasmaExtras.MenuItem { text: "Switch user"; icon: "system-switch-user"; onClicked: root.actDetached("switchuser") }
        PlasmaExtras.MenuItem { separator: true }
        PlasmaExtras.MenuItem { text: "Log out…";    icon: "system-log-out";     onClicked: root.actDetached("logout") }
        PlasmaExtras.MenuItem { text: "Restart…";    icon: "system-reboot";      onClicked: root.actDetached("reboot") }
        PlasmaExtras.MenuItem { text: "Shut down…";  icon: "system-shutdown";    onClicked: root.actDetached("shutdown") }
    }
}
