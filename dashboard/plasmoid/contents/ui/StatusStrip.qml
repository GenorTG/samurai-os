/*
SPDX-FileCopyrightText: 2026 Samurai OS contributors
SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

The strip along the top of the Samurai desktop. It carries what the panel used to:
launcher, host identity, live machine metrics, sound, battery, clock and the session
menu. Every item is its own block with a gap around it, so nothing is a run-on band.

Metrics drop out as the strip gets narrower, in the order net / temperature / gpu, so
the clock and the session menu never get squeezed off a small screen.
*/
import QtQuick
import QtQuick.Controls
import QtQuick.Controls as Controls
import QtQuick.Layouts
import org.kde.kirigami as Kirigami
import org.kde.plasma.plasma5support as P5Support

Rectangle {
    id: root

    property string hostName: "samurai"
    property int cpu: 0
    property int memPct: 0
    property int memUsed: 0
    property int memTotal: 0
    property int cpuTemp: -1
    property string gpuName: ""
    property int gpuUtil: -1
    property int gpuTemp: -1
    property real netRate: 0
    property int vol: -1
    property bool muted: false
    property int battery: -1
    property string batteryState: ""
    property bool editMode: false

    readonly property string helperPath: Qt.resolvedUrl("../code/status.sh").toString().replace(/^file:\/\//, "")

    P5Support.DataSource {
        id: sampler
        engine: "executable"
        interval: 2000
        connectedSources: ["sh " + JSON.stringify(root.helperPath)]
        onNewData: (source, data) => root.absorb(data["stdout"] || "")
    }

    property real lastRx: -1
    property real lastTx: -1
    property real lastNetAt: 0

    function absorb(out) {
        if (out === "")
            return
        const lines = out.split("\n")
        let rx = root.lastRx
        let tx = root.lastTx
        let gotNet = false
        for (let i = 0; i < lines.length; i++) {
            const line = lines[i].trim()
            if (line === "")
                continue
            const sp = line.indexOf(" ")
            const key = sp < 0 ? line : line.slice(0, sp)
            const val = sp < 0 ? "" : line.slice(sp + 1).trim()
            const parts = val.split(/\s+/)
            switch (key) {
            case "cpu":      root.cpu = parseInt(parts[0]) || 0; break
            case "mem":      root.memUsed = parseInt(parts[0]) || 0
                             root.memTotal = parseInt(parts[1]) || 0; break
            case "mem_pct":  root.memPct = parseInt(parts[0]) || 0; break
            case "cpu_temp": root.cpuTemp = parseInt(parts[0]) || -1; break
            case "gpu": {
                const bits = val.split("|")
                if (bits.length >= 3) {
                    root.gpuUtil = parseInt(bits[0]) || 0
                    root.gpuTemp = parseInt(bits[1]) || -1
                    root.gpuName = bits[2].trim().replace(/^NVIDIA\s+(GeForce\s+)?/, "").replace(/^AMD\s+/, "")
                }
                break
            }
            case "net":      rx = parseFloat(parts[0]) || 0; tx = parseFloat(parts[1]) || 0; gotNet = true; break
            case "vol":
                if (parts[0] === "na" || parts[0] === "") {
                    root.vol = -1
                } else if (parts[0] === "muted") {
                    root.muted = true; root.vol = parseInt(parts[1]) || 0
                } else {
                    root.muted = false; root.vol = parseInt(parts[0]) || 0
                }
                break
            case "battery":
                if (parts[0] === "na" || parts[0] === "") {
                    root.battery = -1
                } else {
                    root.battery = parseInt(parts[0]) || -1
                    root.batteryState = parts[1] || ""
                }
                break
            }
        }
        if (gotNet) {
            if (root.lastRx >= 0 && rx >= root.lastRx) {
                const dt = Math.max(1, (Date.now() - root.lastNetAt) / 1000)
                root.netRate = ((rx - root.lastRx) + (tx - root.lastTx)) / dt
            }
            root.lastRx = rx
            root.lastTx = tx
            root.lastNetAt = Date.now()
        }
    }

    signal editToggled()
    signal addRequested(string paneType)
    signal disableRequested()
    signal clockRequested()

    readonly property color cSurfaceHi: "#1d2030"
    readonly property color cLine: "#343a4d"
    readonly property color cText: "#e9eaf0"
    readonly property color cDim: "#b3bacd"
    readonly property color cAccent: "#d9453c"
    readonly property color cAccentWarm: "#f0b429"

    // how much of the optional detail fits
    readonly property bool showNet: Screen.width > 1280
    readonly property bool showTemp: Screen.width > 1100
    readonly property bool showGpu: Screen.width > 900

    color: "#12141b"

    // a hairline of light on top and a shadow line below: the bar reads as a layer
    Rectangle {
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        height: 1
        color: Qt.rgba(1, 1, 1, 0.05)
    }
    Rectangle {
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        height: 1
        color: "#05060a"
    }

    readonly property string actionsPath: Qt.resolvedUrl("../code/actions.sh").toString().replace(/^file:\/\//, "")

    P5Support.DataSource {
        id: runner
        engine: "executable"
        onNewData: (source, data) => { }
    }

    function act(args) {
        runner.connectSource("sh " + JSON.stringify(root.actionsPath) + " " + args)
    }
    function actDetached(args) {
        runner.connectSource("sh -c " + JSON.stringify("setsid sh " + root.actionsPath + " " + args + " >/dev/null 2>&1 &"))
    }

    // ------------------------------------------------------------------ chips
    component Chip: Rectangle {
        id: chip
        property string label: ""
        property string value: ""
        property color tint: root.cText
        property bool warn: false

        implicitWidth: chipRow.implicitWidth + Kirigami.Units.largeSpacing * 2
        implicitHeight: 34
        radius: 9
        color: chip.warn ? Qt.rgba(0.85, 0.27, 0.24, 0.18) : Qt.rgba(1, 1, 1, 0.045)
        border.width: 1
        border.color: chip.warn ? Qt.rgba(0.85, 0.27, 0.24, 0.5) : root.cLine

        RowLayout {
            id: chipRow
            anchors.centerIn: parent
            spacing: Kirigami.Units.smallSpacing
            Controls.Label {
                text: chip.label
                color: root.cDim
                font.pixelSize: 9
                font.letterSpacing: 0.6
                font.capitalization: Font.AllUppercase
            }
            Controls.Label {
                text: chip.value
                color: chip.tint
                font.pixelSize: 12
                font.bold: true
            }
        }
    }

    component Metric: RowLayout {
            id: metric
            property string label: ""
            property string value: ""
            property color tint: root.cText
            spacing: 4
            Controls.Label {
                text: metric.label
                color: root.cDim
                font.pixelSize: 8
                font.letterSpacing: 0.5
            }
            Controls.Label {
                text: metric.value
                color: metric.tint
                font.pixelSize: 11
                font.bold: true
            }
        }

    // ------------------------------------------------- identity + loads, one widget
    // These belong together: the mark says whose machine it is, the figures say how it is
    // doing. One block, one border, real gaps -- not several little cards overlapping.
    Rectangle {
        id: statusWidget
        anchors.left: parent.left
        anchors.leftMargin: Kirigami.Units.largeSpacing
        anchors.verticalCenter: parent.verticalCenter
        height: 36
        width: statusRow.implicitWidth + 26
        radius: 9
        color: Qt.rgba(1, 1, 1, 0.05)
        border.width: 1
        border.color: root.cLine

        RowLayout {
            id: statusRow
            anchors.centerIn: parent
            spacing: 10

            // the mark, and the launcher behind it
            Item {
                implicitWidth: 24
                implicitHeight: 24
                Rectangle {
                    anchors.fill: parent
                    radius: 7
                    color: root.cAccent
                    Controls.Label {
                        anchors.centerIn: parent
                        text: "S"
                        color: "#ffffff"
                        font.pixelSize: 14
                        font.bold: true
                    }
                }
                MouseArea {
                    id: markMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    Controls.ToolTip.visible: containsMouse
                    Controls.ToolTip.text: "Search and launch — KRunner"
                    onClicked: root.actDetached("launcher")
                }
            }

            ColumnLayout {
                spacing: 0
                Controls.Label {
                    text: "SAMURAI"
                    color: root.cText
                    font.pixelSize: 11
                    font.weight: Font.DemiBold
                    font.letterSpacing: 1.8
                }
                Controls.Label {
                    text: root.hostName
                    color: root.cDim
                    font.pixelSize: 8
                }
            }

            Rectangle {
                implicitWidth: 1
                implicitHeight: 20
                color: root.cLine
            }

            Metric {
                label: "CPU"
                value: root.cpu + "%"
                tint: root.cpu > 85 ? root.cAccent : root.cText
            }
            Metric {
                label: "MEM"
                value: root.memPct + "%"
                tint: root.memPct > 88 ? root.cAccent : root.cText
            }
            Metric {
                visible: root.showGpu && root.gpuName !== ""
                label: root.gpuName
                value: root.gpuUtil + "%"
                tint: root.gpuUtil > 90 ? root.cAccent : root.cText
            }
            Metric {
                visible: root.showTemp && root.cpuTemp > 0
                label: "TEMP"
                value: root.cpuTemp + "°"
                tint: root.cpuTemp > 85 ? root.cAccent : root.cText
            }
            Metric {
                visible: root.showNet
                label: "NET"
                value: root.netRate < 1024 ? "idle"
                     : root.netRate < 1048576 ? (root.netRate / 1024).toFixed(0) + "K"
                     : (root.netRate / 1048576).toFixed(1) + "M"
            }
        }
    }

    // ---------------------------------------------------------------- right side
    RowLayout {
        id: rightCluster
        anchors.right: parent.right
        anchors.rightMargin: Kirigami.Units.largeSpacing
        anchors.verticalCenter: parent.verticalCenter
        spacing: Kirigami.Units.smallSpacing

        // sound: click mutes, wheel adjusts, right click opens the mixer
        Rectangle {
            implicitWidth: soundRow.implicitWidth + Kirigami.Units.largeSpacing * 2
            implicitHeight: 32
            radius: 8
            color: soundMouse.containsMouse ? root.cSurfaceHi : Qt.rgba(1, 1, 1, 0.045)
            border.width: 1
            border.color: root.cLine

            RowLayout {
                id: soundRow
                anchors.centerIn: parent
                spacing: 5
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

        Chip {
            visible: root.battery >= 0
            label: root.batteryState === "Charging" ? "CHG"
                 : root.batteryState === "Full" ? "FULL" : "BAT"
            value: root.battery + "%"
            tint: root.battery <= 15 && root.batteryState !== "Charging" ? root.cAccent : root.cText
            warn: root.battery <= 15 && root.batteryState !== "Charging"
        }

        // clock
        Rectangle {
            implicitWidth: clockCol.implicitWidth + Kirigami.Units.largeSpacing * 2
            implicitHeight: 32
            radius: 8
            color: clockMouse.containsMouse ? root.cSurfaceHi : Qt.rgba(1, 1, 1, 0.045)
            border.width: 1
            border.color: root.cLine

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
            id: addBtn
            Layout.preferredWidth: 34
            Layout.preferredHeight: 32
            text: "+"
            font.pixelSize: 18
            ToolTip.visible: hovered
            ToolTip.text: "Add a pane"
            onClicked: addMenu.popup()
            background: Rectangle {
                radius: 8
                color: addBtn.hovered ? root.cSurfaceHi : "transparent"
                border.width: 1
                border.color: addBtn.hovered ? root.cLine : "transparent"
            }
        }

        Controls.ToolButton {
            id: editBtn
            Layout.preferredWidth: 34
            Layout.preferredHeight: 34
            icon.name: "configure"
            icon.width: 16
            icon.height: 16
            display: Controls.AbstractButton.IconOnly
            checkable: true
            checked: root.editMode
            ToolTip.visible: hovered
            ToolTip.text: root.editMode ? "Done arranging" : "Arrange panes"
            onClicked: root.editToggled()
            background: Rectangle {
                radius: 8
                color: editBtn.checked ? Qt.rgba(0.85, 0.27, 0.24, 0.22)
                     : editBtn.hovered ? root.cSurfaceHi : "transparent"
                border.width: 1
                border.color: editBtn.checked ? root.cAccent : (editBtn.hovered ? root.cLine : "transparent")
            }
        }

        Controls.ToolButton {
            id: menuBtn
            Layout.preferredWidth: 34
            Layout.preferredHeight: 34
            text: "\u22EF"
            font.pixelSize: 18
            ToolTip.visible: hovered
            ToolTip.text: "Session and system"
            onClicked: systemMenu.popup()
            background: Rectangle {
                radius: 8
                color: menuBtn.hovered ? root.cSurfaceHi : "transparent"
                border.width: 1
                border.color: menuBtn.hovered ? root.cLine : "transparent"
            }
        }
    }

    Controls.Menu {
        id: addMenu
        Controls.MenuItem { text: "Monitor";   icon.name: "utilities-system-monitor"; onTriggered: root.addRequested("monitor") }
        Controls.MenuItem { text: "Console";   icon.name: "utilities-terminal";       onTriggered: root.addRequested("console") }
        Controls.MenuItem { text: "Logs";      icon.name: "text-x-generic";           onTriggered: root.addRequested("logs") }
        Controls.MenuItem { text: "SSH hosts"; icon.name: "network-server";           onTriggered: root.addRequested("ssh") }
        Controls.MenuItem { text: "Media";     icon.name: "multimedia-player";         onTriggered: root.addRequested("media") }
        Controls.MenuItem { text: "Clock";     icon.name: "clock";                    onTriggered: root.addRequested("clock") }
        Controls.MenuItem { text: "Shortcuts"; icon.name: "view-grid";                onTriggered: root.addRequested("shortcuts") }
        Controls.MenuSeparator { }
        Controls.MenuItem { text: "More widgets…"; icon.name: "list-add";            onTriggered: root.addRequested("*") }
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
