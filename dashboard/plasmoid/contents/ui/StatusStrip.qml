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
        onNewData: (source, data) => { }
    }

    P5Support.DataSource {
        id: sampler
        engine: "executable"
        interval: 3000
        connectedSources: ["sh " + JSON.stringify(root.statusPath)]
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

        Controls.ToolButton {
            id: addButton
            Layout.preferredWidth: 34
            Layout.preferredHeight: 34
            text: "+"
            font.pixelSize: 17
            ToolTip.visible: hovered
            ToolTip.text: "Add a widget"
            onClicked: addMenu.popup()
            background: Rectangle {
                radius: 9
                color: addButton.hovered ? root.cSurfaceHi : "transparent"
                border.width: 1
                border.color: addButton.hovered ? root.cLine : "transparent"
            }
        }

        Controls.ToolButton {
            id: arrangeButton
            Layout.preferredWidth: 34
            Layout.preferredHeight: 34
            icon.name: "configure"
            icon.width: 15
            icon.height: 15
            display: Controls.AbstractButton.IconOnly
            checkable: true
            checked: root.editMode
            ToolTip.visible: hovered
            ToolTip.text: root.editMode ? "Done arranging" : "Arrange widgets"
            onClicked: root.editToggled()
            background: Rectangle {
                radius: 9
                color: arrangeButton.checked ? pal.alpha(pal.accent, 0.22)
                     : arrangeButton.hovered ? root.cSurfaceHi : "transparent"
                border.width: 1
                border.color: arrangeButton.checked ? root.cAccent
                              : (arrangeButton.hovered ? root.cLine : "transparent")
            }
        }

        Controls.ToolButton {
            id: menuButton
            Layout.preferredWidth: 34
            Layout.preferredHeight: 34
            text: "\u22EF"
            font.pixelSize: 18
            ToolTip.visible: hovered
            ToolTip.text: "Session and system"
            onClicked: systemMenu.popup()
            background: Rectangle {
                radius: 9
                color: menuButton.hovered ? root.cSurfaceHi : "transparent"
                border.width: 1
                border.color: menuButton.hovered ? root.cLine : "transparent"
            }
        }
    }

    Controls.Menu {
        id: addMenu
        Controls.MenuItem { text: "Search";    icon.name: "edit-find";                onTriggered: root.addRequested("search") }
        Controls.MenuItem { text: "Monitor";   icon.name: "utilities-system-monitor"; onTriggered: root.addRequested("monitor") }
        Controls.MenuItem { text: "Console";   icon.name: "utilities-terminal";       onTriggered: root.addRequested("console") }
        Controls.MenuItem { text: "Services";  icon.name: "system-run";               onTriggered: root.addRequested("services") }
        Controls.MenuItem { text: "Logs";      icon.name: "text-x-generic";           onTriggered: root.addRequested("logs") }
        Controls.MenuItem { text: "SSH hosts"; icon.name: "network-server";           onTriggered: root.addRequested("ssh") }
        Controls.MenuItem { text: "Media";     icon.name: "multimedia-player";        onTriggered: root.addRequested("media") }
        Controls.MenuItem { text: "Clock";     icon.name: "clock";                    onTriggered: root.addRequested("clock") }
        Controls.MenuItem { text: "Shortcuts"; icon.name: "view-grid";                onTriggered: root.addRequested("shortcuts") }
        Controls.MenuSeparator { }
        Controls.MenuItem { text: "More widgets…"; icon.name: "list-add";             onTriggered: root.addRequested("*") }
    }

    Controls.Menu {
        id: systemMenu
        Controls.MenuItem { text: "Network";   icon.name: "network-wireless";   onTriggered: root.actDetached("kcm kcm_networkmanagement") }
        Controls.MenuItem { text: "Bluetooth"; icon.name: "preferences-system-bluetooth"; onTriggered: root.actDetached("kcm kcm_bluetooth") }
        Controls.MenuItem { text: "Sound";     icon.name: "audio-volume-high";  onTriggered: root.actDetached("kcm kcm_pulseaudio") }
        Controls.MenuItem { text: "Displays";  icon.name: "video-display";      onTriggered: root.actDetached("kcm kcm_kscreen") }
        Controls.MenuSeparator { }
        Controls.MenuItem { text: "Samurai update"; icon.name: "system-software-update"; onTriggered: root.actDetached("update") }
        Controls.MenuItem { text: "Toolbox";   icon.name: "applications-system"; onTriggered: root.actDetached("toolbox") }
        Controls.MenuItem { text: "System settings"; icon.name: "preferences-system"; onTriggered: root.actDetached("kcm kcm_landingpage") }
        Controls.MenuSeparator { }
        Controls.MenuItem { text: "Lock";      icon.name: "system-lock-screen"; onTriggered: root.actDetached("lock") }
        Controls.MenuItem { text: "Switch user"; icon.name: "system-switch-user"; onTriggered: root.actDetached("switchuser") }
        Controls.MenuItem { text: "Leave the Samurai desktop"; icon.name: "go-home"; onTriggered: root.disableRequested() }
    }
}
