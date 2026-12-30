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
import org.kde.plasma.core as PlasmaCore

Rectangle {
    id: root

    DesktopPalette { id: pal }

    PlasmaCore.Dialog {
        id: calendar
        visualParent: clockBox
        location: PlasmaCore.Types.TopEdge
        type: PlasmaCore.Dialog.PopupMenu
        hideOnWindowDeactivate: true
        mainItem: ClockPane {
            width: pal.gw(300)
            height: pal.gw(340)
        }
    }

    property string hostName: "samurai"
    property int vol: -1
    property int cpuPct: -1
    property int memPct: -1
    property int cpuFreq: -1   // MHz, -1 when the daemon does not report it
    property int cpuTemp: -1
    property int gpuPct: -1
    property int gpuTemp: -1
    property bool muted: false
    property int battery: -1
    property string batteryState: ""
    property bool editMode: false
    property bool canHibernate: false

    signal editToggled()
    signal addRequested(string paneType)
    signal disableRequested()

    readonly property color cSurfaceHi: pal.surfaceHi
    readonly property color cLine: pal.line
    readonly property color cText: pal.text
    readonly property color cDim: pal.dim
    readonly property color cAccent: pal.accent

    // no fill of its own: the panel's background shows through the whole bar (our part, the tray
    // and the gaps are then one colour, and the same as the bottom bar's)
    color: "transparent"

    // A panel sizes an applet to its content unless the applet claims the bar. Claiming
    // the screen width is what makes the strip run edge to edge with its blocks at the
    // two ends and empty space between them.
    implicitHeight: pal.gb(46)

    // The panel's thickness is Plasma's, not ours: keep both bars in step with the bar slider.
    readonly property int barHeight: pal.gb(46)
    onBarHeightChanged: barFit.restart()
    Timer { id: barFit; interval: 1500; running: true; onTriggered: root.act("bar-height " + root.barHeight) }

    readonly property string actionsPath: Qt.resolvedUrl("../code/actions.sh").toString().replace(/^file:\/\//, "")
    readonly property string statusPath: Qt.resolvedUrl("../code/status.sh").toString().replace(/^file:\/\//, "")

    P5Support.DataSource {
        id: runner
        engine: "executable"
        onNewData: (source, data) => disconnectSource(source)  // one-shot: a source left connected never runs the same command again
    }

    ThemeWatch { }
    DesktopState {
        id: daemon
        interval: 2000
        onSnapshotChanged: {
            const m = daemon.metrics
            if (!m || !daemon.live)
                return
            root.cpuPct = m.cpu
            root.cpuFreq = m.cpu_freq_mhz === undefined || m.cpu_freq_mhz === null ? -1 : m.cpu_freq_mhz
            root.cpuTemp = m.cpu_temp === undefined || m.cpu_temp === null ? -1 : m.cpu_temp
            root.gpuPct = m.gpu && m.gpu.util !== null && m.gpu.util !== undefined ? m.gpu.util : -1
            root.gpuTemp = m.gpu && m.gpu.temp !== null && m.gpu.temp !== undefined ? m.gpu.temp : -1
            root.memPct = m.mem_total_mib > 0 ? Math.round(100 * m.mem_used_mib / m.mem_total_mib) : 0
            // volume and mute are NOT taken from the daemon's snapshot: it is up to two intervals
            // old and overwrote what a click had just done (see the volume watcher below)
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
                } else if (key === "battery") {
                    root.battery = parts[0] === "na" ? -1 : (parseInt(parts[0]) || -1)
                    root.batteryState = parts[1] || ""
                }
            }
        }
    }

    // Volume and mute are read from the audio server itself, the moment it changes: `pactl subscribe`
    // (PipeWire's pulse layer) prints an event line for every sink change, whoever caused it (this
    // bar, a media key, another app). One blocking command waits for the next event and then prints
    // the real state; it is re-armed right away and read once more to close the gap between the two.
    // No timer runs while the volume does not change; a retry timer only backs off when pactl fails.
    function applyVolume(text) {
        const m = /Volume:\s*([0-9.]+)/.exec(text || "")
        if (!m) return false
        root.vol = Math.round(parseFloat(m[1]) * 100)
        root.muted = (text || "").indexOf("[MUTED]") >= 0
        return true
    }
    readonly property string volScript: "bash " + JSON.stringify(Qt.resolvedUrl("../code/volume-wait.sh").toString().replace(/^file:\/\//, ""))
    property int volSeq: 0
    function volCmd(mode) { return root.volScript + " " + mode + " " + (root.volSeq = (root.volSeq + 1) % 64) }
    function volArm() { volSource.connectSource(root.volCmd("now")); volSource.connectSource(root.volCmd("wait")) }
    P5Support.DataSource {
        id: volSource
        engine: "executable"
        onNewData: (source, data) => {
            disconnectSource(source)
            const ok = root.applyVolume(data["stdout"])
            if (source.indexOf(" wait ") > 0) {
                if (ok && data["exit code"] === 0) {
                    root.volArm()    // re-arm, and read once more to close the gap while it was not armed
                } else {
                    volRetry.start()
                }
            }
        }
    }
    Timer { id: volRetry; interval: 5000; onTriggered: root.volArm() }
    Component.onCompleted: root.volArm()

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
    // Machine figures only: no brand block, no launcher (the start button in the taskbar
    // opens search and launch).
    Rectangle {
        id: identity
        anchors.left: parent.left
        anchors.leftMargin: Kirigami.Units.largeSpacing
        anchors.verticalCenter: parent.verticalCenter
        width: statsRow.implicitWidth + pal.gb(24)
        height: pal.gb(34)
        radius: pal.r(9)
        color: "transparent"
        border.width: 1
        border.color: pal.line

        RowLayout {
            id: statsRow
            anchors.centerIn: parent
            spacing: 14

            component Stat: ColumnLayout {
                property string label
                property string value
                property bool hot: false
                spacing: -1
                Controls.Label {
                    text: parent.label
                    color: root.cDim
                    font.pixelSize: pal.fb(7)
                    font.letterSpacing: 0.8
                }
                Controls.Label {
                    text: parent.value
                    color: parent.hot ? root.cAccent : root.cText
                    font.pixelSize: pal.fb(11)
                    font.bold: true
                }
            }

            Stat { label: "CPU";      value: root.cpuPct < 0 ? "\u2014" : root.cpuPct + "%"; hot: root.cpuPct >= 85 }
            Stat { label: "CPU FREQ"; value: root.cpuFreq < 0 ? "\u2014" : (root.cpuFreq / 1000).toFixed(1) + " GHz"; visible: root.cpuFreq >= 0 }
            Stat { label: "CPU TEMP"; value: root.cpuTemp < 0 ? "\u2014" : root.cpuTemp + "\u00b0C"; hot: root.cpuTemp >= 90 }
            Stat { label: "GPU";      value: root.gpuPct < 0 ? "\u2014" : root.gpuPct + "%"; hot: root.gpuPct >= 95 }
            Stat { label: "GPU TEMP"; value: root.gpuTemp < 0 ? "\u2014" : root.gpuTemp + "\u00b0C"; hot: root.gpuTemp >= 85 }
        }
    }

    // ------------------------------------------------------------------ right
    RowLayout {
        id: rightCluster
        anchors.right: parent.right
        anchors.rightMargin: Kirigami.Units.largeSpacing
        anchors.verticalCenter: parent.verticalCenter
        spacing: 6

        CpuCapButton { }

        // sound: click mutes, wheel adjusts, right click opens the mixer
        Rectangle {
            implicitWidth: soundRow.implicitWidth + pal.gb(20)
            implicitHeight: pal.gb(34)
            radius: pal.r(9)
            color: soundMouse.containsMouse ? root.cSurfaceHi : "transparent"
            border.width: 1
            border.color: pal.line

            RowLayout {
                id: soundRow
                anchors.centerIn: parent
                spacing: 6
                Kirigami.Icon {
                    implicitWidth: pal.gb(14)
                    implicitHeight: pal.gb(14)
                    source: root.muted || root.vol === 0 ? "audio-volume-muted"
                          : root.vol < 45 ? "audio-volume-low" : "audio-volume-high"
                    color: root.muted ? root.cDim : root.cText
                }
                Controls.Label {
                    text: root.vol < 0 ? "—" : (root.muted ? "muted" : root.vol + "%")
                    color: root.muted ? root.cDim : root.cText
                    font.pixelSize: pal.fb(12)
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
                    {
                        root.muted = !root.muted      // shown at once; the next status read confirms it
                        root.act("volume mute")
                    }
                }
                onWheel: (wheel) => {
                    root.muted = false
                    root.vol = Math.max(0, Math.min(100, (root.vol < 0 ? 0 : root.vol) + (wheel.angleDelta.y > 0 ? 5 : -5)))
                    root.act("volume " + (wheel.angleDelta.y > 0 ? "up" : "down"))
                }
            }
        }

        Rectangle {
            visible: root.battery >= 0
            implicitWidth: batteryRow.implicitWidth + pal.gb(20)
            implicitHeight: pal.gb(34)
            radius: pal.r(9)
            color: root.battery <= 15 && root.batteryState !== "Charging"
                   ? pal.alpha(pal.negative, 0.18) : batteryMouse.containsMouse ? root.cSurfaceHi : "transparent"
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
                    font.pixelSize: pal.fb(8)
                    font.letterSpacing: 0.6
                }
                Controls.Label {
                    text: root.battery + "%"
                    color: root.battery <= 15 && root.batteryState !== "Charging" ? root.cAccent : root.cText
                    font.pixelSize: pal.fb(12)
                    font.bold: true
                }
            }
            MouseArea {
                id: batteryMouse
                anchors.fill: parent
                hoverEnabled: true
                onClicked: root.actDetached("kcm kcm_energyinfo")
            }
        }

        // clock: a calendar popup, so it shows over whatever window is in front
        Rectangle {
            id: clockBox
            implicitWidth: clockCol.implicitWidth + pal.gb(20)
            implicitHeight: pal.gb(34)
            radius: pal.r(9)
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
                    font.pixelSize: pal.fb(13)
                    font.bold: true
                }
                Controls.Label {
                    text: Qt.formatDate(clockTimer.now, "ddd d MMM")
                    color: root.cDim
                    font.pixelSize: pal.fb(9)
                }
            }
            MouseArea {
                id: clockMouse
                anchors.fill: parent
                hoverEnabled: true
                onClicked: calendar.visible = !calendar.visible
            }
            Timer {
                id: clockTimer
                property var now: new Date()
                // the strip shows HH:mm: wake once a minute, on the minute (it woke every second)
                interval: 1000
                running: true
                repeat: true
                onTriggered: {
                    now = new Date()
                    interval = 60000 - (now.getSeconds() * 1000 + now.getMilliseconds()) + 40
                }
            }
        }

        // The three action buttons are drawn here, not as ToolButtons: inside a panel
        // the Qt palette resolves to black, so stock buttons were black glyphs on the dark
        // bar -- present, clickable, and invisible.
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
        implicitWidth: pal.gb(34)
        implicitHeight: pal.gb(34)
        radius: pal.r(9)
        color: sbMouse.pressed ? pal.alpha(pal.accent, 0.30)
             : sbMouse.containsMouse ? (sb.accentHover ? pal.alpha(pal.accent, 0.20) : root.cSurfaceHi)
             : "transparent"
        border.width: 1
        border.color: sbMouse.containsMouse ? (sb.accentHover ? root.cAccent : root.cLine) : pal.line
        Kirigami.Icon {
            anchors.centerIn: parent
            implicitWidth: pal.gb(16)
            implicitHeight: pal.gb(16)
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
        PlasmaCore.ToolTipArea {
            anchors.fill: parent
            mainText: sb.tip      // native tooltip: placed by the shell, never under the pointer, never clipped by the panel
        }
    }

    // Menus are native Plasma menus (QMenu windows). A QtQuick Menu inside a 46px panel
    // is clipped to the panel's own window and never shows.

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
        PlasmaExtras.MenuItem { text: "System settings"; icon: "preferences-system"; onClicked: root.actDetached("systemsettings") }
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
